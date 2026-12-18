#!/usr/bin/env bash
# tmux-claude-coord · 内部共用函数；由 init/spawn/succeed/upgrade source，不单独执行。
# 兼容 bash 3.2：不用关联数组、mapfile、|&。

# bash 5.2 的 patsub_replacement 会把替换文本里的 & 当成「整个匹配」，渲染前关掉。
shopt -u patsub_replacement 2>/dev/null || true

aiw_safe_name() {
  case "$1" in ''|*[!a-z0-9-]*|-*) return 1 ;; esac
  [ "${#1}" -le 32 ]
}

# 模板渲染。调用前设置全局 PROJECT/SESSION/COORD_NAME/COORD_GEN/SKILL_DIR/DATE/WORKER/BRIEF/TASK_ID/ATTEMPT_ID。
aiw_render_file() {
  local tpl="$1" out="$2" c k v
  c="$(cat "$tpl")"
  for k in PROJECT SESSION COORD_NAME COORD_GEN SKILL_DIR DATE WORKER BRIEF TASK_ID ATTEMPT_ID; do
    eval "v=\"\${$k-}\""
    c="${c//"{{$k}}"/$v}"
  done
  printf '%s\n' "$c" > "$out"
}

# 读 workspace.md 的「- <键>：<值>」。
aiw_meta_value() {
  [ -f "$2" ] || return 0
  sed -n "s/^- $1：//p" "$2" 2>/dev/null | head -n 1 || true
}

# 当前 coord 窗口/会话名/代数；老工作区缺字段时回退到初代约定。
aiw_load_coord_identity() { # 参数：workspace.md；设置 COORD_WINDOW/COORD_NAME/COORD_GEN
  local meta="$1"
  COORD_WINDOW="$(aiw_meta_value 'coord 窗口' "$meta")"
  COORD_NAME="$(aiw_meta_value 'coord 会话名' "$meta")"
  COORD_GEN="$(aiw_meta_value 'coord 代数' "$meta")"
  [ -n "$COORD_WINDOW" ] || COORD_WINDOW='coord'
  [ -n "$COORD_NAME" ] || COORD_NAME="$SESSION-coord"
  case "$COORD_GEN" in ''|*[!0-9]*) COORD_GEN=1 ;; esac
}

# 精确窗口名 → 窗口 ID。display-message 对不存在的目标可能静默成功，身份判断一律走 ID。
aiw_window_id() { # <session> <window-name>
  tmux list-windows -t "=$1" -F '#{window_id} #{window_name}' 2>/dev/null |
    while read -r id name; do
      if [ "$name" = "$2" ]; then printf '%s\n' "$id"; break; fi
    done || true
}

aiw_pane_field() { # <window-id> <format>
  tmux display-message -p -t "$1" "$2" 2>/dev/null
}

aiw_start_command() { # <window-id>；去掉 tmux 返回的外层引号
  local s
  s="$(aiw_pane_field "$1" '#{pane_start_command}')"
  s="${s#\"}"
  s="${s%\"}"
  printf '%s\n' "$s"
}

aiw_show_pane() { # <window-id> <标题>
  printf '%s\n' "--- $2 窗格末尾（仅用于诊断） ---" >&2
  tmux capture-pane -p -t "$1" 2>/dev/null | tail -n 30 >&2 || true
  printf '%s\n' '--- 保留现场，不自动清理 ---' >&2
}

# 新版通过 env 注入角色/代际，再 exec claude；复用时也接受旧版 exec claude。
aiw_start_is_claude() {
  case "$1" in
    exec\ claude\ *|exec\ env\ *claude\ *) return 0 ;;
    *) return 1 ;;
  esac
}

# 有进程身份时执行 fencing；入口会话没有 AIW_* 环境，仍可直接运维。
aiw_guard_coord_caller() { # <当前 coord 代数>
  if [ "${AIW_ROLE:-}" = 'worker' ]; then
    printf 'tmux-claude-coord: worker 不得调用 coord 协调入口。\n' >&2
    return 1
  fi
  if [ -n "${AIW_COORD_GENERATION:-}" ] && [ "$AIW_COORD_GENERATION" != "$1" ]; then
    printf 'tmux-claude-coord: 旧代 coord（第 %s 代）不得操作当前第 %s 代工作区。\n' \
      "$AIW_COORD_GENERATION" "$1" >&2
    return 1
  fi
}

# prompt / BOOT 落文件，tmux 命令只传文件路径，避免长中文经 %q 膨胀。
aiw_prepare_launch() { # <state> <安全文件前缀> <system-prompt> <boot>
  local dir="$1/launch" stem="$2"
  mkdir -p "$dir"
  AIW_SYSTEM_FILE="$dir/$stem-system.md"
  AIW_BOOT_FILE="$dir/$stem-boot.md"
  printf '%s\n' "$3" > "$AIW_SYSTEM_FILE"
  printf '%s\n' "$4" > "$AIW_BOOT_FILE"
}

# 读取唯一的机读当前下一步。旧格式只在下一步标题无歧义时兼容。
aiw_handoff_next() { # <handoff>；stdout 为下一步，错误返回 1
  local file="$1" begins ends headings
  begins="$(grep -c '^AIW_NEXT_BEGIN[[:space:]]*$' "$file" || true)"
  ends="$(grep -c '^AIW_NEXT_END[[:space:]]*$' "$file" || true)"
  if [ "$begins" != '0' ] || [ "$ends" != '0' ]; then
    if [ "$begins" != '1' ] || [ "$ends" != '1' ]; then
      printf 'tmux-claude-coord: handoff 必须且只能有一对 AIW_NEXT_BEGIN / AIW_NEXT_END；请先修正当前下一步，不猜测。\n' >&2
      return 1
    fi
    if ! awk '
      /^AIW_NEXT_BEGIN[[:space:]]*$/ { if (seen || ended || active) bad=1; seen++; active=1; next }
      /^AIW_NEXT_END[[:space:]]*$/ { if (!active || ended) bad=1; active=0; ended++; next }
      active { print }
      END { if (bad || seen != 1 || ended != 1 || active) exit 1 }
    ' "$file"; then
      printf 'tmux-claude-coord: AIW_NEXT_BEGIN / AIW_NEXT_END 顺序或嵌套无效；请先修正。\n' >&2
      return 1
    fi
    return 0
  fi

  headings="$(grep -c '^#\{2,6\}[[:space:]]*下一步' "$file" || true)"
  if [ "$headings" -gt 1 ]; then
    printf 'tmux-claude-coord: 旧 handoff 含多个「下一步」，无法判断当前任务；请用一对 AIW_NEXT_BEGIN / AIW_NEXT_END 包住唯一下一步后重试。\n' >&2
    return 1
  fi
  if [ "$headings" = '1' ]; then
    printf 'tmux-claude-coord: 使用旧格式唯一「下一步」；下次更新请迁移到 AIW_NEXT_BEGIN / AIW_NEXT_END。\n' >&2
    awk '
      /^#{2,6}[[:space:]]*下一步/ { active=1; next }
      active && /^#{2,6}[[:space:]]/ { exit }
      active { print }
    ' "$file"
  fi
}

# 组装 system prompt：合同 + 可选项目私有条款（local 永不随升级覆盖）。
aiw_load_prompt() { # <base.md> <local.md>；设置 AIW_PROMPT
  AIW_PROMPT="$(cat "$1")"
  if [ -f "$2" ]; then
    AIW_PROMPT="$AIW_PROMPT

## 项目私有条款（$2；升级不覆盖）

$(cat "$2")"
  fi
}

# bash 3.2 的 printf %q 在非 UTF-8 locale 会把中文转成转义字节，且可能超出 tmux 命令长度上限。
aiw_require_utf8() {
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  case "$loc" in
    *UTF-8*|*utf-8*|*UTF8*|*utf8*) ;;
    *) printf 'tmux-claude-coord: 当前 locale（%s）不是 UTF-8，无法安全传递中文启动提示；请设置 LANG=en_US.UTF-8 后重试。\n' "$loc" >&2; exit 1 ;;
  esac
}

# 等待握手。nonce=any 接受任意非 none 标记；status=any 接受 booting 之外的状态。
# 返回 0 就绪 / 1 超时 / 2 窗格已死或消失。
aiw_wait_ready() { # <window-id> <handoff> <nonce|any> <status|any> <timeout-sec>
  local wid="$1" handoff="$2" nonce="$3" status="$4" timeout="$5"
  local elapsed=0 dead ready cur_status
  while [ "$elapsed" -lt "$timeout" ]; do
    dead="$(aiw_pane_field "$wid" '#{pane_dead}')"
    [ "$dead" = '0' ] || return 2
    if [ -f "$handoff" ]; then
      ready="$(sed -n 's/^AIW_READY: //p' "$handoff" | head -n 1)"
      cur_status="$(sed -n 's/^AIW_STATUS: //p' "$handoff" | head -n 1)"
      if { [ "$nonce" = 'any' ] && [ -n "$ready" ] && [ "$ready" != 'none' ]; } ||
         [ "$ready" = "$nonce" ]; then
        if { [ "$status" = 'any' ] && [ -n "$cur_status" ] && [ "$cur_status" != 'booting' ]; } ||
           [ "$cur_status" = "$status" ]; then
          return 0
        fi
      fi
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
  return 1
}
