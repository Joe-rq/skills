#!/usr/bin/env bash
# tmux-claude-coord · 全机重资源锁；原子占用，按任务身份释放，不自动清陈旧锁。
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
用法：
  heavy.sh status
  heavy.sh acquire --session NAME --worker NAME --task ID --attempt ID --generation N
  heavy.sh release --session NAME --worker NAME --task ID --attempt ID --generation N

默认锁：$HOME/.claude/aiw/locks/heavy。重复释放空闲锁视为成功；他人或旧代不得释放。
EOF
  exit 2
}

fail() {
  printf 'tmux-claude-coord heavy: %s\n' "$1" >&2
  exit 1
}

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=lib.sh
. "$SKILL_DIR/scripts/lib.sh"

[ "$#" -ge 1 ] || usage
COMMAND="$1"
shift
case "$COMMAND" in acquire|status|release) ;; *) usage ;; esac

SESSION=''
WORKER=''
TASK_ID=''
ATTEMPT_ID=''
GENERATION=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --session) [ "$#" -ge 2 ] || usage; SESSION="$2"; shift 2 ;;
    --worker) [ "$#" -ge 2 ] || usage; WORKER="$2"; shift 2 ;;
    --task) [ "$#" -ge 2 ] || usage; TASK_ID="$2"; shift 2 ;;
    --attempt) [ "$#" -ge 2 ] || usage; ATTEMPT_ID="$2"; shift 2 ;;
    --generation) [ "$#" -ge 2 ] || usage; GENERATION="$2"; shift 2 ;;
    *) usage ;;
  esac
done

if [ "$COMMAND" = 'status' ]; then
  [ -z "$SESSION$WORKER$TASK_ID$ATTEMPT_ID$GENERATION" ] || usage
else
  aiw_safe_name "$SESSION" || fail 'session 名不合法。'
  aiw_safe_name "$WORKER" || fail 'worker 名不合法。'
  [ -n "$TASK_ID" ] && [ -n "$ATTEMPT_ID" ] || fail 'task 与 attempt 不能为空。'
  case "$TASK_ID$ATTEMPT_ID" in *$'\n'*|*$'\r'*) fail 'task 与 attempt 不能含换行。' ;; esac
  case "$GENERATION" in ''|*[!0-9]*) fail 'generation 必须是正整数。' ;; esac
  [ "$GENERATION" -gt 0 ] || fail 'generation 必须是正整数。'
fi

LOCK="${AIW_HEAVY_LOCK:-$HOME/.claude/aiw/locks/heavy}"
[ ! -L "$LOCK" ] || fail "锁路径不能是符号链接：$LOCK"
if [ -e "$LOCK" ] && [ ! -d "$LOCK" ]; then
  fail "锁路径存在但不是目录：$LOCK；拒绝操作。"
fi
OWNER="$LOCK/owner"

show_status() {
  if [ ! -d "$LOCK" ]; then
    printf 'AIW_HEAVY_STATUS: free\n'
    return 0
  fi
  printf 'AIW_HEAVY_STATUS: held\nAIW_LOCK_PATH: %s\n' "$LOCK"
  if [ -f "$OWNER" ]; then
    cat "$OWNER"
  else
    printf 'AIW_OWNER_ERROR: owner 缺失，需人工核查\n'
  fi
}

case "$COMMAND" in
  status)
    show_status
    ;;
  acquire)
    mkdir -p "$(dirname "$LOCK")"
    if ! mkdir "$LOCK" 2>/dev/null; then
      show_status >&2
      printf 'tmux-claude-coord heavy: 锁已被占用；不等待、不抢锁。\n' >&2
      exit 3
    fi
    tmp="$LOCK/.owner.$$"
    if ! printf '%s\n' \
        'AIW_LOCK_SCHEMA: 1' \
        "AIW_SESSION: $SESSION" \
        "AIW_WORKER: $WORKER" \
        "AIW_TASK_ID: $TASK_ID" \
        "AIW_ATTEMPT_ID: $ATTEMPT_ID" \
        "AIW_COORD_GENERATION: $GENERATION" \
        "AIW_ACQUIRED_AT: $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$tmp" ||
      ! mv "$tmp" "$OWNER"; then
      rm -f "$tmp"
      rmdir "$LOCK" 2>/dev/null || true
      fail 'owner 写入失败；已尝试清理本次新建的空锁。'
    fi
    show_status
    ;;
  release)
    if [ ! -d "$LOCK" ]; then
      printf 'AIW_HEAVY_STATUS: free\nAIW_RELEASE: already-free\n'
      exit 0
    fi
    [ -f "$OWNER" ] || fail '锁存在但 owner 缺失；拒绝释放，请人工核查。'
    grep -Fqx -- "AIW_SESSION: $SESSION" "$OWNER" &&
      grep -Fqx -- "AIW_WORKER: $WORKER" "$OWNER" &&
      grep -Fqx -- "AIW_TASK_ID: $TASK_ID" "$OWNER" &&
      grep -Fqx -- "AIW_ATTEMPT_ID: $ATTEMPT_ID" "$OWNER" &&
      grep -Fqx -- "AIW_COORD_GENERATION: $GENERATION" "$OWNER" || {
        cat "$OWNER" >&2
        fail '调用者身份与 owner 不一致；拒绝释放。'
      }
    extra="$(find "$LOCK" -mindepth 1 -maxdepth 1 ! -name owner -print -quit)"
    [ -z "$extra" ] || fail "锁目录含额外文件：$extra；保留 owner 与锁，请人工核查。"
    rm "$OWNER"
    if ! rmdir "$LOCK"; then
      fail 'owner 已删除，但锁目录未能移除；请核查是否出现并发写入。'
    fi
    printf 'AIW_HEAVY_STATUS: free\nAIW_RELEASE: released\n'
    ;;
esac
