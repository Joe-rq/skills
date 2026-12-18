#!/usr/bin/env bash
# coord-ops 隔离回归：不调用真实 Claude，不触碰真实项目或全局锁。
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
OPS="$(cd "$HERE/.." && pwd -P)"
CORE="${AIW_COORD_HOME:-$(cd "$OPS/../tmux-claude-coord" && pwd -P)}"
TEST_BASH="${AIW_TEST_BASH:-bash}"
SB="$(mktemp -d /tmp/coord-ops-test.XXXXXX)"
PROJECT="$SB/project"
PASS=0
FAIL=0
trap 'rm -rf "$SB"' EXIT
ok() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; }
assert_contains() { if grep -Fq -- "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
assert_not_contains() { if grep -Fq -- "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }

mkdir -p "$PROJECT/.aiw/handoffs" "$PROJECT/.aiw/briefs"
cat > "$PROJECT/.aiw/workspace.md" <<EOF
- 项目根目录：$PROJECT
- tmux 工作区：opstest
- coord 窗口：coord
- coord 会话名：opstest-coord
- coord 代数：1
EOF
cp "$CORE/templates/policy.md" "$PROJECT/.aiw/policy.md"
cat > "$PROJECT/.aiw/board.md" <<'EOF'
# 看板
## Worker 登记
| worker | tmux 窗口 | 模式 | brief | handoff | 状态 |
|---|---|---|---|---|---|
| w1 | opstest:w1 | 共享 | .aiw/briefs/w1.md | .aiw/handoffs/w1.md | working |
## 重资源名额
EOF
cat > "$PROJECT/.aiw/handoffs/w1.md" <<'EOF'
AIW_STATUS: working
AIW_READY: attempt-1
AIW_COORD_GENERATION: 1
AIW_TASK_ID: w1
AIW_ATTEMPT_ID: attempt-1
AIW_NEXT_BEGIN
等待当前任务。
AIW_NEXT_END
EOF
printf '# w1\n' > "$PROJECT/.aiw/briefs/w1.md"

printf '▸ 429 attempt 关联与退避\n'
if "$TEST_BASH" "$OPS/scripts/backoff.sh" --project "$PROJECT" --worker w1 --attempt old-attempt > "$SB/old.out" 2>&1; then
  bad '旧 attempt 的 429 应被拒绝'
else
  ok '旧 attempt 的 429 被拒绝'
fi
assert_contains "$PROJECT/.aiw/handoffs/w1.md" 'AIW_STATUS: working' '旧错误不改当前状态'
if "$TEST_BASH" "$OPS/scripts/backoff.sh" --project "$PROJECT" --worker w1 --attempt attempt-1 --delay-seconds 0 > "$SB/backoff.out" 2>&1; then
  ok '当前 attempt 退避记录成功'
else
  bad '当前 attempt 退避记录成功'
fi
assert_contains "$PROJECT/.aiw/handoffs/w1.md" 'AIW_STATUS: blocked' '429 后状态为 blocked'
assert_contains "$PROJECT/.aiw/handoffs/w1.md" 'AIW_RETRY_COUNT: 1' '记录重试计数'
assert_contains "$PROJECT/.aiw/handoffs/w1.md" 'AIW_BLOCKED_REASON: rate-limit' '记录机读原因'
assert_contains "$SB/backoff.out" 'AIW_FALLBACK_MODEL: none' '默认不建议自动换模型'
assert_contains "$PROJECT/.aiw/ops/events.tsv" 'attempt-1' '事件日志关联 attempt'

printf '▸ watchdog 到期只产生恢复候选\n'
if AIW_COORD_HOME="$CORE" AIW_HEAVY_LOCK="$SB/no-heavy" "$TEST_BASH" "$OPS/scripts/watchdog.sh" --project "$PROJECT" --once > "$SB/watchdog.out" 2>&1; then
  bad '有恢复候选时 watchdog 应非零'
else
  ok '有恢复候选时 watchdog 非零'
fi
assert_contains "$SB/watchdog.out" 'RECOVERY_CANDIDATE worker=w1' '到期退避产生恢复候选'
assert_contains "$PROJECT/.aiw/ops/watchdog.log" 'backoff-due' '恢复候选写历史日志'
assert_not_contains "$SB/watchdog.out" 'spawn.sh' 'watchdog 不自动派工'

printf '▸ ready queue 决策幂等与真实握手 ack\n'
printf '# q1\n' > "$PROJECT/.aiw/briefs/q1.md"
printf '# q2\n' > "$PROJECT/.aiw/briefs/q2.md"
if "$TEST_BASH" "$OPS/scripts/queue.sh" submit --project "$PROJECT" --task q1 --brief "$PROJECT/.aiw/briefs/q1.md" --decision d1 --priority 10 > "$SB/q1.out" 2>&1 &&
  "$TEST_BASH" "$OPS/scripts/queue.sh" submit --project "$PROJECT" --task q2 --brief "$PROJECT/.aiw/briefs/q2.md" --decision d2 --priority 90 > "$SB/q2.out" 2>&1; then
  ok '两个 ready 项提交成功'
else
  bad '两个 ready 项提交成功'
fi
if "$TEST_BASH" "$OPS/scripts/queue.sh" submit --project "$PROJECT" --task q1 --brief "$PROJECT/.aiw/briefs/q1.md" --decision d1 --priority 10 > "$SB/q1dup.out" 2>&1; then
  ok '同 decision 同内容重复提交幂等'
else
  bad '同 decision 同内容重复提交幂等'
fi
assert_contains "$SB/q1dup.out" 'AIW_QUEUE_IDEMPOTENT: q1' '幂等结果可机读'
if "$TEST_BASH" "$OPS/scripts/queue.sh" submit --project "$PROJECT" --task q1 --brief "$PROJECT/.aiw/briefs/q1.md" --decision changed --priority 10 > "$SB/conflict.out" 2>&1; then
  bad '同 task 不同 decision 应拒绝'
else
  ok '同 task 不同 decision 拒绝覆盖'
fi
"$TEST_BASH" "$OPS/scripts/queue.sh" next --project "$PROJECT" > "$SB/next.out" 2>&1
assert_contains "$SB/next.out" 'AIW_QUEUE_NEXT: q2' 'next 选择最高优先级'
if "$TEST_BASH" "$OPS/scripts/queue.sh" ack --project "$PROJECT" --task q2 --attempt q2-attempt > "$SB/early-ack.out" 2>&1; then
  bad '无 handoff 时 ack 应拒绝'
else
  ok '无 handoff 时 ack 拒绝'
fi
cat > "$PROJECT/.aiw/handoffs/q2.md" <<'EOF'
AIW_STATUS: working
AIW_READY: q2-attempt
AIW_COORD_GENERATION: 1
AIW_TASK_ID: q2
AIW_ATTEMPT_ID: q2-attempt
EOF
if "$TEST_BASH" "$OPS/scripts/queue.sh" ack --project "$PROJECT" --task q2 --attempt q2-attempt > "$SB/ack.out" 2>&1; then
  ok '真实 ready 握手后 ack 成功'
else
  bad '真实 ready 握手后 ack 成功'
fi
assert_contains "$PROJECT/.aiw/ops/queue/q2/fields" 'AIW_QUEUE_STATUS: spawned' 'ack 后离开 ready'
"$TEST_BASH" "$OPS/scripts/queue.sh" next --project "$PROJECT" > "$SB/next2.out" 2>&1
assert_contains "$SB/next2.out" 'AIW_QUEUE_NEXT: q1' 'ack 后 next 选择剩余 ready 项'

printf '\n══ coord-ops：%s 通过 / %s 失败（bash：%s）\n' "$PASS" "$FAIL" "$TEST_BASH"
[ "$FAIL" -eq 0 ]
