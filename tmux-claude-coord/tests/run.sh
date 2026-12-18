#!/usr/bin/env bash
# tmux-claude-coord · 隔离夹具回归测试。
# 私有 tmux socket + 假 claude，不碰真实工作区与真实会话。
# 用法：bash tests/run.sh            测当前技能目录
#       AIW_SKILL_DIR=/path bash tests/run.sh   测指定技能副本（如旧版快照，复现红）
#       AIW_TEST_BASH=/bin/bash bash tests/run.sh   用 bash 3.2 跑
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SKILL="${AIW_SKILL_DIR:-$(cd "$HERE/.." && pwd -P)}"
TEST_BASH="${AIW_TEST_BASH:-bash}"
REAL_TMUX="$(command -v tmux)"
PASS=0
FAIL=0
CURRENT=''

say() { printf '%s\n' "$*"; }
ok() { PASS=$((PASS + 1)); say "  ✓ $1"; }
bad() { FAIL=$((FAIL + 1)); say "  ✗ $1"; }
check() { # check <描述> <命令...>
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}
assert_contains() { # assert_contains <文件> <固定字符串> <描述>
  if grep -Fq -- "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3（在 $1 中找不到：$2）"; fi
}
assert_not_contains() {
  if grep -Fq -- "$2" "$1" 2>/dev/null; then bad "$3（$1 不应包含：$2）"; else ok "$3"; fi
}
assert_eq() {
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望 [$3]，实际 [$2]）"; fi
}

# 每个用例一个沙盒：fake-bin/claude、fake-bin/tmux、mode 文件、argv.log、prompts/
setup_sandbox() {
  SB="$(mktemp -d /tmp/aiw-fixture.XXXXXX)"
  mkdir -p "$SB/fake-bin" "$SB/prompts"
  printf 'aiwtest-%s-%s\n' "$$" "$CURRENT" > "$SB/socket-name"
  printf 'normal\n' > "$SB/mode"
  cat > "$SB/fake-bin/tmux" <<TMUX_EOF
#!/usr/bin/env bash
ROOT="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")/.." && pwd -P)"
exec "$REAL_TMUX" -L "\$(cat "\$ROOT/socket-name")" -f /dev/null "\$@"
TMUX_EOF
  # 用文件而非环境变量传配置：tmux server 不继承调用者的自定义 env。
  cat > "$SB/fake-bin/claude" <<'CLAUDE_EOF'
#!/usr/bin/env bash
# 假 claude：记录 argv 与 system prompt，按 mode 文件模拟握手行为。
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
name=''; prompt=''; boot=''
{ printf 'CALL'; printf ' %s' "$@"; printf '\n'; } >> "$ROOT/argv.log"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --name) name="$2"; shift 2 ;;
    --append-system-prompt) prompt="$2"; shift 2 ;;
    --add-dir|--model) shift 2 ;;
    --worktree) shift; if [ "$#" -gt 0 ]; then case "$1" in -*) ;; *) shift ;; esac; fi ;;
    *) boot="$1"; shift ;;
  esac
done
printf 'ENV %s ROLE=%s GEN=%s TASK=%s ATTEMPT=%s\n' \
  "$name" "${AIW_ROLE:-}" "${AIW_COORD_GENERATION:-}" \
  "${AIW_TASK_ID:-}" "${AIW_ATTEMPT_ID:-}" >> "$ROOT/argv.log"
printf '%s\n' "$prompt" > "$ROOT/prompts/$name.md"
printf '%s\n' "$boot" > "$ROOT/prompts/$name.boot"
mode="$(cat "$ROOT/mode" 2>/dev/null || printf normal)"
[ -f "$ROOT/mode.$name" ] && mode="$(cat "$ROOT/mode.$name")"
[ "$mode" = 'exit' ] && exit 1
handshake() {
  local handoff nonce status generation
  handoff="$(printf '%s' "$boot" | sed -n 's/^HANDOFF_PATH: //p' | head -n 1)"
  if [ -z "$handoff" ]; then
    handoff="$(printf '%s' "$boot" | grep -oE '/[^ ，。、]*handoffs/[^ ，。、]*\.md' | head -n 1)"
  fi
  nonce="$(printf '%s' "$boot" | sed -n 's/.*AIW_READY 改为 \([0-9A-Za-z-]*\).*/\1/p')"
  status="$(printf '%s' "$boot" | sed -n 's/.*AIW_STATUS 改为 \([a-z]*\).*/\1/p')"
  generation="$(printf '%s' "$boot" | sed -n 's/.*AIW_COORD_GENERATION 改为 \([0-9]*\).*/\1/p')"
  [ -n "$handoff" ] && [ -n "$nonce" ] && [ -n "$status" ] || return 0
  sed -i '' -e "s/^AIW_READY:.*/AIW_READY: $nonce/" -e "s/^AIW_STATUS:.*/AIW_STATUS: $status/" \
    -e "s/^AIW_ATTEMPT_ID:.*/AIW_ATTEMPT_ID: $nonce/" "$handoff"
  if [ -n "$generation" ]; then
    sed -i '' -e "s/^AIW_COORD_GENERATION:.*/AIW_COORD_GENERATION: $generation/" "$handoff"
  fi
}
case "$mode" in
  normal) handshake ;;
  slow) ( sleep "$(cat "$ROOT/delay" 2>/dev/null || printf 3)"; handshake ) & ;;
  silent) : ;;
esac
exec sleep 300
CLAUDE_EOF
  chmod +x "$SB/fake-bin/tmux" "$SB/fake-bin/claude"
  PATH="$SB/fake-bin:$PATH"
  export PATH
}
teardown_sandbox() {
  tmux kill-server 2>/dev/null
  if [ "$KEEP_FAILED" = '1' ]; then
    say "  现场保留：$SB"
  else
    rm -rf "$SB"
  fi
}
run_case() { # run_case <编号> <函数名>
  CURRENT="$1"
  KEEP_FAILED=0
  local fail_before="$FAIL"
  say "▸ 用例 $1"
  setup_sandbox
  "$2"
  [ "$FAIL" -gt "$fail_before" ] && KEEP_FAILED=1
  teardown_sandbox
}
new_project() { # new_project <名字> → 全局 PROJECT（物理路径，/tmp 在 macOS 是符号链接）
  PROJECT="$SB/$1"
  mkdir -p "$PROJECT"
  PROJECT="$(cd "$PROJECT" && pwd -P)"
}
init_skill() { # init_skill [额外参数...]
  "$TEST_BASH" "$SKILL/scripts/project-init.sh" "$PROJECT" aiw "$@" > "$SB/init.out" 2>&1
}

# ── 用例 1：& 渲染安全 + local 附加 ─────────────────────────────
case_amp() {
  new_project 'a&b'
  mkdir -p "$PROJECT/.aiw"
  printf 'R&D 私有条款\n' > "$PROJECT/.aiw/coord.local.md"
  if ! init_skill; then bad 'init 成功'; return; fi
  ok 'init 成功'
  assert_contains "$PROJECT/.aiw/workspace.md" "- 项目根目录：$PROJECT" '项目路径含 & 时原样写入 workspace.md'
  assert_contains "$PROJECT/.aiw/coord.md" "$PROJECT" 'coord.md 含真实项目路径'
  assert_not_contains "$PROJECT/.aiw/coord.md" '{{PROJECT}}' 'coord.md 无占位符残留'
  assert_contains "$SB/prompts/aiw-coord.md" 'R&D 私有条款' 'coord.local.md 附加进 system prompt'
  assert_contains "$PROJECT/.aiw/handoffs/coord.md" 'AIW_COORD_GENERATION: 1' 'handoff 记录机读 coord 代际'
  assert_contains "$PROJECT/.aiw/handoffs/coord.md" 'AIW_NEXT_BEGIN' 'handoff 有唯一当前下一步标记'
  assert_contains "$SB/prompts/aiw-coord.boot" '仅本次开场握手阶段' '初始禁派 worker 只约束开场握手'
  assert_not_contains "$SB/prompts/aiw-coord.boot" '不要创建 worker，不要开始其他任务' '初始 BOOT 不留下永久禁派边界'
  assert_contains "$SB/argv.log" 'ENV aiw-coord ROLE=coord GEN=1' 'coord 进程持有启动代际身份'
}

# ── 用例 2：session 名前缀不得误匹配 ────────────────────────────
case_exact_session() {
  new_project proj-b
  if ! "$TEST_BASH" "$SKILL/scripts/project-init.sh" "$PROJECT" aiw-fixture > /dev/null 2>&1; then
    bad '夹具：项目 B 的 aiw-fixture 初始化'
  fi
  new_project proj-a
  if init_skill; then ok '短名 aiw 不被已有 aiw-fixture 劫持，init 成功'; else
    bad '短名 aiw 不被已有 aiw-fixture 劫持，init 成功'; return
  fi
  check '存在精确的 aiw session' tmux has-session -t '=aiw'
  assert_eq 'proj-a 的 coord cwd 正确' \
    "$(tmux display-message -p -t '=aiw:=coord' '#{pane_current_path}' 2>/dev/null)" "$PROJECT"
}

# ── 用例 3：复用只看窗口存活与身份，handoff 状态作参考 ──────────
case_reuse_reference() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  # 模拟 g4a 现场：自定义 nonce + 非 ready 状态
  sed -i '' -e 's/^AIW_READY:.*/AIW_READY: 20261105170500-gseq/' \
    -e 's/^AIW_STATUS:.*/AIW_STATUS: waiting/' "$PROJECT/.aiw/handoffs/coord.md"
  if init_skill; then ok 'waiting + 自定义 nonce 的存活 coord 可复用'; else bad 'waiting + 自定义 nonce 的存活 coord 可复用'; fi
  assert_eq '复用不新建窗口' "$(tmux list-windows -t '=aiw' -F '#W' | wc -l | tr -d ' ')" '1'
}

# ── 用例 4：spawn --timeout 与 --recheck ────────────────────────
case_spawn_timeout() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  printf '# brief\n' > "$PROJECT/.aiw/briefs/w1.md"
  printf 'slow\n' > "$SB/mode.aiw-w1"
  printf '3\n' > "$SB/delay"
  if "$TEST_BASH" "$SKILL/scripts/spawn.sh" --project "$PROJECT" --session aiw \
      --worker w1 --brief "$PROJECT/.aiw/briefs/w1.md" --timeout 1 > "$SB/spawn1.out" 2>&1; then
    bad '慢握手 + --timeout 1 应超时失败'
  else
    ok '慢握手 + --timeout 1 超时失败（保留现场）'
  fi
  sleep 4
  if "$TEST_BASH" "$SKILL/scripts/spawn.sh" --project "$PROJECT" --session aiw \
      --worker w1 --brief "$PROJECT/.aiw/briefs/w1.md" --recheck > "$SB/spawn2.out" 2>&1; then
    ok '--recheck 补验成功'
  else
    bad '--recheck 补验成功'
  fi
  assert_eq '--recheck 不新建窗口' "$(tmux list-windows -t '=aiw' -F '#W' | wc -l | tr -d ' ')" '2'
  if grep -Fq 'AIW_READY: none' "$PROJECT/.aiw/handoffs/w1.md"; then
    bad '--recheck 未覆盖既有 handoff'
  else
    ok '--recheck 未覆盖既有 handoff'
  fi
}

# ── 用例 5：succeed 接班 ────────────────────────────────────────
case_succeed() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  awk '
    /^AIW_NEXT_BEGIN[[:space:]]*$/ { print; print "1. 继续处理 issue-42 的验收。"; skip=1; next }
    /^AIW_NEXT_END[[:space:]]*$/ { skip=0 }
    !skip { print }
  ' "$PROJECT/.aiw/handoffs/coord.md" > "$PROJECT/.aiw/handoffs/coord.md.tmp"
  mv "$PROJECT/.aiw/handoffs/coord.md.tmp" "$PROJECT/.aiw/handoffs/coord.md"
  if "$TEST_BASH" "$SKILL/scripts/succeed.sh" --project "$PROJECT" --session aiw \
      --model test-model > "$SB/succeed.out" 2>&1; then
    ok 'succeed 成功'
  else
    bad 'succeed 成功'; return
  fi
  assert_eq '旧窗口 coord 保留未改名' \
    "$(tmux list-windows -t '=aiw' -F '#W' | grep -cx coord)" '1'
  assert_eq '新窗口 coord2 存在' \
    "$(tmux list-windows -t '=aiw' -F '#W' | grep -cx coord2)" '1'
  assert_contains "$PROJECT/.aiw/workspace.md" '- coord 窗口：coord2' 'workspace.md 指向新 coord 窗口'
  assert_contains "$PROJECT/.aiw/workspace.md" '- coord 会话名：aiw-coord2' 'workspace.md 记录新会话名'
  assert_contains "$SB/argv.log" '--model test-model' 'succeed 传递 --model'
  assert_contains "$SB/argv.log" 'ENV aiw-coord2 ROLE=coord GEN=2' '新 coord 持有第二代身份'
  assert_contains "$PROJECT/.aiw/handoffs/coord.md" 'AIW_COORD_GENERATION: 2' '握手写回新代际'
  assert_contains "$SB/prompts/aiw-coord2.boot" '等待指针切换' '新 coord 在指针切换前不执行下一步'
  assert_contains "$SB/succeed.out" 'workspace.md 指针已切换到第 2 代' '接班输出包含新 coord 激活通知'
  assert_contains "$SB/prompts/aiw-coord2.boot" 'issue-42' '接班 BOOT 含 handoff 的下一步'
  assert_contains "$SB/prompts/aiw-coord.md" '广播后旧 coord 立即进入 retired' '换班合同规定旧 coord 退役'
  assert_contains "$SB/succeed.out" '最后执行一次改报广播' '接班输出要求旧 coord 最后广播改报'
  assert_contains "$SB/succeed.out" '后续进度、完成、阻塞和资源申请改报 aiw-coord2' '改报广播指向新 coord'
  # 旧窗口被人工清理/改名后，spawn 不得再要求名为 coord 的窗口
  tmux rename-window -t '=aiw:=coord' coord-retired
  printf '# brief\n' > "$PROJECT/.aiw/briefs/w1.md"
  if "$TEST_BASH" "$SKILL/scripts/spawn.sh" --project "$PROJECT" --session aiw \
      --worker w1 --brief "$PROJECT/.aiw/briefs/w1.md" > "$SB/spawn.out" 2>&1; then
    ok 'coord 窗口不叫 coord 时 spawn 仍工作'
  else
    bad 'coord 窗口不叫 coord 时 spawn 仍工作'
  fi
  assert_contains "$SB/prompts/aiw-w1.boot" 'aiw-coord2' 'worker 向当前代 coord 报到'
  assert_contains "$SB/prompts/aiw-w1.md" '收到改报通知时先核对' 'worker 合同包含换班后的指针核验与改报规则'
}

# ── 用例 6：upgrade diff/apply/local 保护 ───────────────────────
case_upgrade() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  rm "$PROJECT/.aiw/policy.md"
  # 模拟 g4a：worker.md 是旧渲染（去掉无人值守 8 行），coord.md 有本地改写
  "$TEST_BASH" -c '
    f="$1"; n=$(wc -l < "$f" | tr -d " ")
    head -n $((n - 8)) "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  ' _ "$PROJECT/.aiw/worker.md"
  printf '\n本地改写：完工即清理。\n' >> "$PROJECT/.aiw/coord.md"
  printf '私有条款：禁止弹窗之外另加规则\n' > "$PROJECT/.aiw/coord.local.md"
  if "$TEST_BASH" "$SKILL/scripts/upgrade.sh" --project "$PROJECT" > "$SB/up1.out" 2>&1; then
    ok 'upgrade 默认 diff-only 退出 0'
  else
    bad 'upgrade 默认 diff-only 退出 0'
  fi
  assert_contains "$SB/up1.out" '无人值守' 'diff 显示 worker.md 缺失内容'
  if [ -f "$PROJECT/.aiw/coord.md.new" ]; then bad 'diff-only 不写 coord.md.new'; else ok 'diff-only 不写 coord.md.new'; fi
  if [ -f "$PROJECT/.aiw/policy.md" ]; then bad 'diff-only 不创建 policy.md'; else ok 'diff-only 不创建 policy.md'; fi
  if "$TEST_BASH" "$SKILL/scripts/upgrade.sh" --project "$PROJECT" --apply > "$SB/up2.out" 2>&1; then
    ok 'upgrade --apply 成功'
  else
    bad 'upgrade --apply 成功'
  fi
  assert_contains "$PROJECT/.aiw/worker.md" '无人值守纪律' 'apply 后 worker.md 补齐'
  check 'apply 创建缺失 policy.md' test -f "$PROJECT/.aiw/policy.md"
  assert_contains "$PROJECT/.aiw/coord.md" '本地改写：完工即清理。' 'apply 不覆盖 coord.md'
  if [ -f "$PROJECT/.aiw/coord.md.new" ]; then ok 'coord.md 落到 coord.md.new'; else bad 'coord.md 落到 coord.md.new'; fi
  assert_contains "$PROJECT/.aiw/coord.local.md" '私有条款' 'coord.local.md 不被覆盖'
  # 接班时 coord.md.new 生效，且 local 仍附加
  if "$TEST_BASH" "$SKILL/scripts/succeed.sh" --project "$PROJECT" --session aiw > "$SB/succeed.out" 2>&1; then
    ok 'upgrade 后 succeed 成功'
  else
    bad 'upgrade 后 succeed 成功'; return
  fi
  assert_contains "$PROJECT/.aiw/coord.md.gen1.prev" '本地改写：完工即清理。' '旧 coord.md 本地改写留在接班备份'
  assert_contains "$PROJECT/.aiw/coord.md" '无人值守纪律' '接班后 coord.md.new 生效'
  assert_contains "$SB/prompts/aiw-coord2.md" '私有条款' '接班 prompt 附加 coord.local.md'
}

# ── 用例 7：死窗格保留现场 ──────────────────────────────────────
case_dead_pane() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  pid="$(tmux display-message -p -t '=aiw:=coord' '#{pane_pid}')"
  kill -9 "$pid" 2>/dev/null
  sleep 1
  if init_skill; then bad '死窗格应拒绝复用'; else ok '死窗格拒绝复用并保留现场'; fi
  assert_contains "$SB/init.out" '死窗格' '报错指出死窗格'
}

# ── 用例 8：长中文合同经文件加载，不挤爆 tmux 命令 ──────────────
case_long_launch() {
  new_project 'a&b space'
  mkdir -p "$PROJECT/.aiw"
  : > "$PROJECT/.aiw/coord.local.md"
  for _ in $(seq 1 500); do
    printf '长合同回归：接班后必须核对唯一当前状态，不得从历史标题猜测任务。\n' >> "$PROJECT/.aiw/coord.local.md"
  done
  if init_skill; then ok '长中文合同 init 成功'; else bad '长中文合同 init 成功'; return; fi
  start_cmd="$(tmux display-message -p -t '=aiw:=coord' '#{pane_start_command}')"
  if [ "${#start_cmd}" -lt 4000 ]; then ok 'tmux 启动命令保持短'; else bad "tmux 启动命令保持短（实际 ${#start_cmd} 字符）"; fi
  assert_contains "$SB/prompts/aiw-coord.md" '长合同回归' '假 claude 收到完整长合同'
  assert_contains "$PROJECT/.aiw/workspace.md" "$PROJECT" '带空格与 & 的项目路径可启动'
}

# ── 用例 9：旧代 coord 与 worker 不得使用协调入口 ───────────────
case_generation_fence() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  printf '# brief\n' > "$PROJECT/.aiw/briefs/w1.md"
  if AIW_ROLE=coord AIW_COORD_GENERATION=0 "$TEST_BASH" "$SKILL/scripts/spawn.sh" \
      --project "$PROJECT" --session aiw --worker w1 --brief "$PROJECT/.aiw/briefs/w1.md" \
      > "$SB/old-gen.out" 2>&1; then
    bad '旧代 coord 派工应被拒绝'; return
  else
    ok '旧代 coord 派工被拒绝'
  fi
  assert_contains "$SB/old-gen.out" '旧代 coord' '代际错误给出明确原因'
  assert_eq '旧代派工不创建窗口' "$(tmux list-windows -t '=aiw' -F '#W' | grep -cx w1)" '0'
  if AIW_ROLE=worker AIW_COORD_GENERATION=1 "$TEST_BASH" "$SKILL/scripts/spawn.sh" \
      --project "$PROJECT" --session aiw --worker w1 --brief "$PROJECT/.aiw/briefs/w1.md" \
      > "$SB/worker-role.out" 2>&1; then
    bad 'worker 调用 spawn 应被拒绝'; return
  else
    ok 'worker 调用 spawn 被拒绝'
  fi
  if "$TEST_BASH" "$SKILL/scripts/spawn.sh" --project "$PROJECT" --session aiw \
      --worker w1 --brief "$PROJECT/.aiw/briefs/w1.md" > "$SB/spawn.out" 2>&1; then
    ok '入口会话无代际环境时仍可运维派工'
  else
    bad '入口会话无代际环境时仍可运维派工'; return
  fi
  assert_contains "$SB/argv.log" 'ENV aiw-w1 ROLE=worker GEN= TASK=w1' 'worker 身份不继承 coord 代际权限'
  if AIW_ROLE=coord AIW_COORD_GENERATION=0 "$TEST_BASH" "$SKILL/scripts/succeed.sh" \
      --project "$PROJECT" --session aiw > "$SB/old-succeed.out" 2>&1; then
    bad '旧代 coord 接班入口应被拒绝'
  else
    ok '旧代 coord 接班入口被拒绝'
  fi
  assert_eq '旧代接班不创建窗口' "$(tmux list-windows -t '=aiw' -F '#W' | grep -cx coord2)" '0'
}

# ── 用例 10：多段历史「下一步」拒绝猜测 ─────────────────────────
case_ambiguous_legacy_next() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  cat > "$PROJECT/.aiw/handoffs/coord.md" <<'EOF'
AIW_STATUS: ready
AIW_READY: legacy
# 会话记录

## 下一步（11-02 已完成旧任务）

重启已经完成的旧实验。

## 本轮记录

### 下一步

等待用户验收当前交付，不重跑旧实验。
EOF
  if "$TEST_BASH" "$SKILL/scripts/succeed.sh" --project "$PROJECT" --session aiw \
      > "$SB/succeed.out" 2>&1; then
    bad '多段历史下一步应拒绝接班'
  else
    ok '多段历史下一步拒绝接班'
  fi
  assert_contains "$SB/succeed.out" '多个「下一步」' '报错指出当前下一步不唯一'
  assert_eq '有歧义时不创建新 coord' "$(tmux list-windows -t '=aiw' -F '#W' | grep -cx coord2)" '0'
  cat > "$PROJECT/.aiw/handoffs/coord.md" <<'EOF'
AIW_STATUS: ready
AIW_READY: legacy
AIW_NEXT_BEGIN
旧候选任务。
AIW_NEXT_END
AIW_NEXT_BEGIN
新候选任务。
AIW_NEXT_END
EOF
  if "$TEST_BASH" "$SKILL/scripts/succeed.sh" --project "$PROJECT" --session aiw \
      > "$SB/duplicate.out" 2>&1; then
    bad '两对机读下一步应拒绝接班'
  else
    ok '两对机读下一步拒绝接班'
  fi
  assert_contains "$SB/duplicate.out" '必须且只能有一对' '重复机读块给出明确错误'
  assert_eq '重复机读块也不创建新 coord' "$(tmux list-windows -t '=aiw' -F '#W' | grep -cx coord2)" '0'
}

# ── 用例 11：单一旧格式下一步仍可接班 ───────────────────────────
case_single_legacy_next() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  cat > "$PROJECT/.aiw/handoffs/coord.md" <<'EOF'
AIW_STATUS: ready
AIW_READY: legacy
# 会话记录

## 下一步

1. 继续处理旧格式唯一任务 legacy-42。
EOF
  if "$TEST_BASH" "$SKILL/scripts/succeed.sh" --project "$PROJECT" --session aiw \
      > "$SB/succeed.out" 2>&1; then
    ok '单一旧格式下一步兼容接班'
  else
    bad '单一旧格式下一步兼容接班'; return
  fi
  assert_contains "$SB/prompts/aiw-coord2.boot" 'legacy-42' '旧格式唯一任务进入接班 BOOT'
  assert_contains "$SB/succeed.out" '旧格式' '兼容路径提示迁移到机读标记'
}

# ── 用例 12：重资源锁的身份与幂等释放 ───────────────────────────
case_heavy_lock() {
  new_project proj
  LOCK="$SB/heavy-lock"
  if ! AIW_HEAVY_LOCK="$LOCK" "$TEST_BASH" "$SKILL/scripts/heavy.sh" acquire \
      --session aiw --worker w1 --task issue-1 --attempt attempt-1 --generation 1 \
      > "$SB/acquire.out" 2>&1; then
    bad '首次 heavy acquire 成功'; return
  fi
  ok '首次 heavy acquire 成功'
  assert_contains "$LOCK/owner" 'AIW_TASK_ID: issue-1' '锁记录 task_id'
  assert_contains "$LOCK/owner" 'AIW_ATTEMPT_ID: attempt-1' '锁记录 attempt_id'
  if AIW_HEAVY_LOCK="$LOCK" "$TEST_BASH" "$SKILL/scripts/heavy.sh" acquire \
      --session aiw --worker w2 --task issue-2 --attempt attempt-2 --generation 1 \
      > "$SB/busy.out" 2>&1; then
    bad '第二个 heavy acquire 应失败'
  else
    ok '第二个 heavy acquire 失败'
  fi
  assert_contains "$SB/busy.out" 'AIW_WORKER: w1' '忙锁报告当前持有者'
  if AIW_HEAVY_LOCK="$LOCK" "$TEST_BASH" "$SKILL/scripts/heavy.sh" release \
      --session aiw --worker w1 --task issue-1 --attempt attempt-1 --generation 0 \
      > "$SB/wrong-release.out" 2>&1; then
    bad '旧代不能释放 heavy 锁'
  else
    ok '旧代不能释放 heavy 锁'
  fi
  check '错误身份释放后锁仍在' test -d "$LOCK"
  if AIW_HEAVY_LOCK="$LOCK" "$TEST_BASH" "$SKILL/scripts/heavy.sh" release \
      --session aiw --worker w1 --task issue-1 --attempt attempt-1 --generation 1 \
      > "$SB/release.out" 2>&1; then
    ok '同一身份释放成功'
  else
    bad '同一身份释放成功'
  fi
  check '释放后锁目录消失' test ! -e "$LOCK"
  if AIW_HEAVY_LOCK="$LOCK" "$TEST_BASH" "$SKILL/scripts/heavy.sh" release \
      --session aiw --worker w1 --task issue-1 --attempt attempt-1 --generation 1 \
      > "$SB/re-release.out" 2>&1; then
    ok '重复释放幂等成功'
  else
    bad '重复释放幂等成功'
  fi
  if AIW_HEAVY_LOCK="$LOCK" "$TEST_BASH" "$SKILL/scripts/heavy.sh" status > "$SB/status.out" 2>&1; then
    ok '空锁 status 成功'
  else
    bad '空锁 status 成功'
  fi
  assert_contains "$SB/status.out" 'AIW_HEAVY_STATUS: free' '空锁状态机读可查'
}

# ── 用例 13：doctor 对账且不改写状态 ────────────────────────────
case_doctor() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  printf '# brief\n' > "$PROJECT/.aiw/briefs/w1.md"
  if ! "$TEST_BASH" "$SKILL/scripts/spawn.sh" --project "$PROJECT" --session aiw \
      --worker w1 --brief "$PROJECT/.aiw/briefs/w1.md" > "$SB/spawn.out" 2>&1; then
    bad '夹具 worker 启动'; return
  fi
  awk '
    /^## 重资源名额/ && !added {
      print "| w1 | aiw:w1 | 共享 | .aiw/briefs/w1.md | .aiw/handoffs/w1.md | working |"; added=1
    }
    { print }
  ' "$PROJECT/.aiw/board.md" > "$PROJECT/.aiw/board.md.tmp"
  mv "$PROJECT/.aiw/board.md.tmp" "$PROJECT/.aiw/board.md"
  before="$(shasum -a 256 "$PROJECT/.aiw/board.md" "$PROJECT/.aiw/handoffs/w1.md")"
  if AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/doctor.sh" --project "$PROJECT" > "$SB/healthy.out" 2>&1; then
    ok '健康 worker 对账通过'
  else
    bad '健康 worker 对账通过'; return
  fi
  after="$(shasum -a 256 "$PROJECT/.aiw/board.md" "$PROJECT/.aiw/handoffs/w1.md")"
  assert_eq 'doctor 不改 board 与 handoff' "$after" "$before"
  pid="$(tmux display-message -p -t '=aiw:=w1' '#{pane_pid}')"
  kill -9 "$pid" 2>/dev/null
  sleep 1
  if AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/doctor.sh" --project "$PROJECT" > "$SB/dead.out" 2>&1; then
    bad 'working + 死窗口应报告异常'
  else
    ok 'working + 死窗口报告异常'
  fi
  assert_contains "$SB/dead.out" 'worker=w1' '异常包含 worker 名'
  assert_contains "$SB/dead.out" 'window=dead' '异常包含死窗口状态'
  sed -i '' -e 's/^AIW_STATUS:.*/AIW_STATUS: ready/' "$PROJECT/.aiw/handoffs/w1.md"
  sed -i '' -e 's/| working |$/| 已完成，已验收 |/' "$PROJECT/.aiw/board.md"
  AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/doctor.sh" --project "$PROJECT" > "$SB/cleanup.out" 2>&1 || true
  assert_contains "$SB/cleanup.out" 'CLEANUP_CANDIDATE worker=w1' '已验收残留窗口只列为清理候选'
  assert_not_contains "$SB/cleanup.out" 'kill-window' 'doctor 不给出自动清理动作'
  if AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/heavy.sh" acquire \
      --session other --worker w1 --task other-task --attempt other-attempt --generation 1 > /dev/null 2>&1; then
    ok '夹具：其他项目持锁'
  else
    bad '夹具：其他项目持锁'; return
  fi
  AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/doctor.sh" --project "$PROJECT" > "$SB/other-lock.out" 2>&1 || true
  assert_not_contains "$SB/other-lock.out" 'STALE_LOCK_CANDIDATE' '其他项目的锁不按当前 session 误判陈旧'
  if AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/heavy.sh" release \
      --session other --worker w1 --task other-task --attempt other-attempt --generation 1 > /dev/null 2>&1 &&
    AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/heavy.sh" acquire \
      --session aiw --worker w1 --task issue-1 --attempt attempt-1 --generation 1 > /dev/null 2>&1; then
    ok '夹具：当前项目死 worker 持锁'
  else
    bad '夹具：当前项目死 worker 持锁'; return
  fi
  AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/doctor.sh" --project "$PROJECT" > "$SB/stale-lock.out" 2>&1 || true
  assert_contains "$SB/stale-lock.out" 'STALE_LOCK_CANDIDATE worker=w1' '当前项目死 worker 的锁只列为核查候选'
  printf 'AIW_INBOX: pending\n# 工单\n' > "$PROJECT/.aiw/inbox/old-ticket.md"
  touch -t 202001010000 "$PROJECT/.aiw/inbox/old-ticket.md"
  printf 'AIW_INBOX: pending\n# 工单\n' > "$PROJECT/.aiw/inbox/fresh-ticket.md"
  AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/doctor.sh" --project "$PROJECT" > "$SB/inbox.out" 2>&1 || true
  assert_contains "$SB/inbox.out" 'FINDING inbox=old-ticket.md reason=inbox-stale' '超时未读工单报 stale'
  assert_not_contains "$SB/inbox.out" 'inbox=fresh-ticket.md' '新鲜工单不误报'
  sed -i '' -e 's/^AIW_INBOX: pending/AIW_INBOX: read/' "$PROJECT/.aiw/inbox/old-ticket.md"
  AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$SKILL/scripts/doctor.sh" --project "$PROJECT" > "$SB/inbox-read.out" 2>&1 || true
  assert_not_contains "$SB/inbox-read.out" 'inbox=old-ticket.md' '已读工单不再报 stale'
}

# ── 用例 14：handoff 迁移预览、备份与整批拒绝 ────────────────────
case_migrate_handoff() {
  new_project proj
  mkdir -p "$PROJECT/.aiw/handoffs"
  cat > "$PROJECT/.aiw/workspace.md" <<EOF
- 项目根目录：$PROJECT
- tmux 工作区：aiw
- coord 会话名：aiw-coord3
- coord 代数：3
EOF
  cat > "$PROJECT/.aiw/handoffs/coord.md" <<'EOF'
AIW_STATUS: ready
AIW_READY: legacy-ready
# Handoff

## 下一步

继续唯一旧任务 migrate-42。
EOF
  if "$TEST_BASH" "$SKILL/scripts/migrate.sh" --project "$PROJECT" > "$SB/preview.out" 2>&1; then
    ok 'migrate 默认预览成功'
  else
    bad 'migrate 默认预览成功'; return
  fi
  assert_not_contains "$PROJECT/.aiw/handoffs/coord.md" 'AIW_NEXT_BEGIN' '预览不写 handoff'
  if "$TEST_BASH" "$SKILL/scripts/migrate.sh" --project "$PROJECT" --apply > "$SB/apply.out" 2>&1; then
    ok 'migrate --apply 成功'
  else
    bad 'migrate --apply 成功'; return
  fi
  assert_contains "$PROJECT/.aiw/handoffs/coord.md" 'AIW_COORD_GENERATION: 3' 'coord 迁移记录当前代际'
  assert_contains "$PROJECT/.aiw/handoffs/coord.md" 'AIW_ATTEMPT_ID: legacy-ready' '迁移复用已有 ready 作为 attempt'
  assert_contains "$PROJECT/.aiw/handoffs/coord.md" 'AIW_NEXT_BEGIN' '迁移生成唯一机读下一步'
  assert_contains "$PROJECT/.aiw/handoffs/coord.md" 'migrate-42' '迁移保留原任务'
  check '迁移保留原文件备份' test -f "$PROJECT/.aiw/handoffs/coord.md.pre-schema1.bak"
  cat > "$PROJECT/.aiw/handoffs/w1.md" <<'EOF'
AIW_STATUS: ready
AIW_READY: old-worker
## 下一步（旧）
旧任务。
### 下一步
新任务。
EOF
  if "$TEST_BASH" "$SKILL/scripts/migrate.sh" --project "$PROJECT" --apply > "$SB/ambiguous.out" 2>&1; then
    bad '含歧义 handoff 的整批迁移应失败'
  else
    ok '含歧义 handoff 的整批迁移失败'
  fi
  assert_not_contains "$PROJECT/.aiw/handoffs/w1.md" 'AIW_NEXT_BEGIN' '歧义文件没有被部分迁移'
  check '歧义文件没有生成备份' test ! -e "$PROJECT/.aiw/handoffs/w1.md.pre-schema1.bak"
}

# ── 用例 15：策略文件持久化且重跑不覆盖 ─────────────────────────
case_policy() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  assert_contains "$PROJECT/.aiw/policy.md" 'AIW_POLICY_SCHEMA: 1' 'init 生成机读策略版本'
  assert_contains "$PROJECT/.aiw/policy.md" 'fallback_model: none' '默认不预授权自动换模型'
  assert_contains "$PROJECT/.aiw/policy.md" '429 / 配额' '策略包含 429 意外处置'
  assert_contains "$SB/prompts/aiw-coord.boot" 'policy.md' 'coord 开场读取策略文件'
  printf '\n用户补充：fallback_model 仍由用户逐次确认。\n' >> "$PROJECT/.aiw/policy.md"
  if init_skill; then ok '重跑 init 成功'; else bad '重跑 init 成功'; return; fi
  assert_contains "$PROJECT/.aiw/policy.md" '用户补充：fallback_model' '重跑 init 不覆盖用户策略'
}

# ── 用例 17：spawn 强围栏 ────────────────────────────────────────
case_fence() {
  new_project proj
  if ! init_skill; then bad '首次 init'; return; fi
  printf '# brief\n' > "$PROJECT/.aiw/briefs/fw1.md"
  if "$TEST_BASH" "$SKILL/scripts/spawn.sh" --project "$PROJECT" --session aiw \
      --worker fw1 --brief "$PROJECT/.aiw/briefs/fw1.md" \
      --allow-test tests.test_cli --allow-test tests.test_jobs \
      --allow-cmd "python3 -m py_compile" --timeout 6 > "$SB/fence.out" 2>&1; then
    ok '围栏 worker 启动'
  else
    cat "$SB/fence.out"; bad '围栏 worker 启动'; return
  fi
  assert_contains "$SB/argv.log" '--tools Read,Edit,Write,Glob,Grep,Bash' '工具集收敛到围栏清单'
  assert_contains "$SB/argv.log" 'Bash(python3 -m unittest tests.test_cli:*)' '放行声明的定向测试'
  assert_contains "$SB/argv.log" 'Bash(python3 -m unittest tests.test_jobs:*)' '放行第二个定向测试'
  assert_contains "$SB/argv.log" 'Bash(python3 -m py_compile:*)' '放行声明的命令前缀'
  assert_contains "$SB/fence.out" '工具围栏：启用' '启动报告声明围栏启用'
  printf '# brief\n' > "$PROJECT/.aiw/briefs/fw2.md"
  if "$TEST_BASH" "$SKILL/scripts/spawn.sh" --project "$PROJECT" --session aiw \
      --worker fw2 --brief "$PROJECT/.aiw/briefs/fw2.md" --allow-test 'bad-module!' > "$SB/fence-bad.out" 2>&1; then
    bad '非法模块名应拒绝'
  else
    ok '非法模块名应拒绝'
  fi
  check '非法模块不建窗口' test -z "$(aiw_window_id aiw fw2)"
}

# ── 用例 18：deliver.py 摘要绑定两阶段交付 ───────────────────────
case_deliver() {
  if ! command -v python3 >/dev/null 2>&1; then bad 'deliver 夹具需要 python3'; return; fi
  local src="$SB/deliver-src" bare="$SB/deliver-remote.git" ev="$SB/deliver-ev"
  local base_sha tree_sha msg_sha head_sha
  mkdir -p "$src" "$ev"
  git init -q --bare "$bare"
  git -C "$src" init -q
  git -C "$src" config user.name fixture
  git -C "$src" config user.email fixture@users.noreply.github.com
  git -C "$src" config commit.gpgsign false
  printf 'base\n' > "$src/base.txt"
  git -C "$src" add base.txt
  git -C "$src" -c commit.gpgsign=false commit -qm base
  git -C "$src" remote add origin "$bare"
  git -C "$src" push -q origin HEAD:main
  base_sha="$(git -C "$src" rev-parse HEAD)"
  git -C "$src" checkout -qb feat-x
  printf 'print(1)\n' > "$src/app.py"
  git -C "$src" add app.py
  printf 'feat: 测试提交\n\n正文\n' > "$ev/commit.txt"
  printf 'app.py\n' > "$ev/candidate.txt"
  tree_sha="$(git -C "$src" write-tree)"
  msg_sha="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$ev/commit.txt")"
  printf '{"msg": "%s", "tree": "%s"}\n' "$msg_sha" "$tree_sha" > "$ev/approved.json"
  printf 'tamper\n' >> "$src/app.py"
  if (cd "$src" && python3 "$SKILL/scripts/deliver.py" --repo "$src" --branch feat-x \
      --base "$base_sha" --remote "$bare" --evidence "$ev" commit > "$SB/deliver-tamper.out" 2>&1); then
    bad '篡改后 deliver 应拒绝'
  else
    ok '篡改后 deliver 拒绝提交'
  fi
  git -C "$src" checkout -- app.py
  if (cd "$src" && python3 "$SKILL/scripts/deliver.py" --repo "$src" --branch feat-x \
      --base "$base_sha" --remote "$bare" --evidence "$ev" commit > "$SB/deliver-commit.out" 2>&1); then
    ok 'deliver commit 成功'
  else
    cat "$SB/deliver-commit.out"; bad 'deliver commit 成功'; return
  fi
  head_sha="$(git -C "$src" rev-parse HEAD)"
  printf '%s\n' "$head_sha" > "$ev/validated-sha"
  if (cd "$src" && python3 "$SKILL/scripts/deliver.py" --repo "$src" --branch feat-x \
      --base "$base_sha" --remote "$bare" --evidence "$ev" push > "$SB/deliver-push.out" 2>&1); then
    ok 'deliver push 成功'
  else
    cat "$SB/deliver-push.out"; bad 'deliver push 成功'; return
  fi
  assert_eq '远端分支指向新提交' "$(git -C "$bare" rev-parse refs/heads/feat-x)" "$head_sha"
}

run_case 1 case_amp
run_case 2 case_exact_session
run_case 3 case_reuse_reference
run_case 4 case_spawn_timeout
run_case 5 case_succeed
run_case 6 case_upgrade
run_case 7 case_dead_pane
run_case 8 case_long_launch
run_case 9 case_generation_fence
run_case 10 case_ambiguous_legacy_next
run_case 11 case_single_legacy_next
run_case 12 case_heavy_lock
run_case 13 case_doctor
run_case 14 case_migrate_handoff
run_case 15 case_policy
run_case 17 case_fence
run_case 18 case_deliver
. "$HERE/global.sh"

say ''
say "══ 结果：${PASS} 通过 / ${FAIL} 失败（技能：${SKILL}；bash：${TEST_BASH}）"
[ "$FAIL" -eq 0 ]
