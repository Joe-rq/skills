#!/usr/bin/env bash
# coord-meta 隔离回归：临时 meta home + 假 curl；不碰真实注册表，不发网络请求。
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
META_SKILL="$(cd "$HERE/.." && pwd -P)"
CORE="$(cd "$META_SKILL/../tmux-claude-coord" && pwd -P)"
OPS="$(cd "$META_SKILL/../coord-ops" && pwd -P)"
TEST_BASH="${AIW_TEST_BASH:-bash}"
SB="$(mktemp -d /tmp/coord-meta-test.XXXXXX)"
trap 'rm -rf "$SB"' EXIT
export AIW_META_HOME="$SB/meta"
export AIW_COORD_HOME="$CORE"
export AIW_OPS_HOME="$OPS"
export AIW_HEAVY_LOCK="$SB/no-heavy"
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; }
assert_contains() { if grep -Fq -- "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }

make_project() { # <short-name> <session>
  local name="$1" session="$2"
  mkdir -p "$SB/$name/.aiw/handoffs" "$SB/$name/.aiw/briefs" "$SB/$name/.aiw/inbox"
  cat > "$SB/$name/.aiw/workspace.md" <<EOF
- 项目根目录：$SB/$name
- tmux 工作区：$session
- coord 窗口：coord
- coord 会话名：$session-coord
- coord 代数：1
EOF
  cat > "$SB/$name/.aiw/board.md" <<'EOF'
# 看板
## Worker 登记
| worker | tmux 窗口 | 模式 | brief | handoff | 状态 |
|---|---|---|---|---|---|
## 重资源名额
EOF
}
make_project low "meta-low-$$"
make_project high "meta-high-$$"
printf '# low\n' > "$SB/low/.aiw/briefs/l1.md"
printf '# high\n' > "$SB/high/.aiw/briefs/h1.md"
printf 'accepted evidence\n' > "$SB/low/.aiw/inbox/delivery.md"

printf '▸ 注册、版本化优先级与全局 next\n'
if "$TEST_BASH" "$META_SKILL/scripts/registry.sh" register --project "$SB/low" --priority 10 > "$SB/reg-low.out" 2>&1 &&
  "$TEST_BASH" "$META_SKILL/scripts/registry.sh" register --project "$SB/high" --priority 90 > "$SB/reg-high.out" 2>&1; then
  ok '两个项目注册成功'
else
  bad '两个项目注册成功'
fi
"$TEST_BASH" "$OPS/scripts/queue.sh" submit --project "$SB/low" --task l1 --brief "$SB/low/.aiw/briefs/l1.md" --decision low-d1 > /dev/null 2>&1
"$TEST_BASH" "$OPS/scripts/queue.sh" submit --project "$SB/high" --task h1 --brief "$SB/high/.aiw/briefs/h1.md" --decision high-d1 > /dev/null 2>&1
"$TEST_BASH" "$META_SKILL/scripts/registry.sh" next > "$SB/next-high.out" 2>&1
assert_contains "$SB/next-high.out" 'AIW_QUEUE_NEXT: h1' '全局 next 先选高优先级项目'
if "$TEST_BASH" "$META_SKILL/scripts/registry.sh" priority --project "$SB/high" --priority 5 \
    --decision high-priority-v1 --reason '用户明确先处理 low' > "$SB/priority.out" 2>&1; then
  ok '版本化优先级调整成功'
else
  bad '版本化优先级调整成功'
fi
assert_contains "$SB/priority.out" 'AIW_DECISION_VERSION: 1' '首条项目优先级版本为 1'
"$TEST_BASH" "$META_SKILL/scripts/registry.sh" next > "$SB/next-low.out" 2>&1
assert_contains "$SB/next-low.out" 'AIW_QUEUE_NEXT: l1' '优先级调整后全局顺序改变'
if "$TEST_BASH" "$META_SKILL/scripts/registry.sh" priority --project "$SB/high" --priority 5 \
    --decision high-priority-v1 --reason '用户明确先处理 low' > "$SB/priority-dup.out" 2>&1; then
  ok '同 decision 重放幂等'
else
  bad '同 decision 重放幂等'
fi
if "$TEST_BASH" "$META_SKILL/scripts/registry.sh" priority --project "$SB/high" --priority 99 \
    --decision high-priority-v1 --reason '不同内容' > "$SB/priority-conflict.out" 2>&1; then
  bad '同 decision 不同内容应拒绝'
else
  ok '同 decision 不同内容拒绝'
fi
assert_eq_decisions="$(awk -F '\t' '$4 == "high-priority-v1" { count++ } END { print count+0 }' "$AIW_META_HOME/decisions.tsv")"
if [ "$assert_eq_decisions" = '1' ]; then ok '决策重放不产生重复版本'; else bad '决策重放不产生重复版本'; fi

printf '▸ 证据账与经营日报\n'
if "$TEST_BASH" "$META_SKILL/scripts/record.sh" --project "$SB/low" --task l1 --attempt a1 \
    --event delivery-l1 --metric delivery --value 1 --evidence "$SB/low/.aiw/inbox/delivery.md" > "$SB/delivery.out" 2>&1 &&
  "$TEST_BASH" "$META_SKILL/scripts/record.sh" --project "$SB/low" --task l1 --attempt a1 \
    --event intervention-l1 --metric intervention --value 2 --evidence "$SB/low/.aiw/inbox/delivery.md" > "$SB/intervention.out" 2>&1; then
  ok '交付与介入证据事件记录成功'
else
  bad '交付与介入证据事件记录成功'
fi
if "$TEST_BASH" "$META_SKILL/scripts/record.sh" --project "$SB/low" --task l1 --attempt a1 \
    --event delivery-l1 --metric delivery --value 1 --evidence "$SB/low/.aiw/inbox/delivery.md" > "$SB/delivery-dup.out" 2>&1; then
  ok '证据事件重放幂等'
else
  bad '证据事件重放幂等'
fi
if "$TEST_BASH" "$META_SKILL/scripts/record.sh" --project "$SB/low" --task l1 --attempt a1 \
    --event delivery-l1 --metric delivery --value 2 --evidence "$SB/low/.aiw/inbox/delivery.md" > "$SB/delivery-conflict.out" 2>&1; then
  bad '同 event 不同值应拒绝'
else
  ok '同 event 不同值拒绝'
fi
REPORT="$SB/report.md"
if "$TEST_BASH" "$META_SKILL/scripts/report.sh" --output "$REPORT" > "$SB/report.out" 2>&1; then
  ok '经营日报生成成功'
else
  bad '经营日报生成成功'
fi
assert_contains "$REPORT" '| 1.000 | 2.000 |' '日报汇总交付与人工介入'
assert_contains "$REPORT" '当日版本化优先级决策：1 条' '日报汇总版本化决策'
assert_contains "$REPORT" '在线时长和 agent 数量不计为成果' '日报声明效果口径'
if "$TEST_BASH" "$META_SKILL/scripts/report.sh" --output "$REPORT" > "$SB/report-overwrite.out" 2>&1; then
  bad '日报不得覆盖既有输出'
else
  ok '日报拒绝覆盖既有输出'
fi

printf '▸ webhook SHA 门与假 curl\n'
mkdir -p "$SB/fake-bin"
cat > "$SB/fake-bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_CURL_OUT/args"
for arg in "$@"; do
  case "$arg" in @*) cat "${arg#@}" > "$FAKE_CURL_OUT/body" ;; esac
done
EOF
chmod +x "$SB/fake-bin/curl"
export FAKE_CURL_OUT="$SB/curl"
mkdir -p "$FAKE_CURL_OUT"
printf 'AIW_WEBHOOK_URL: https://example.invalid/hook\n' > "$AIW_META_HOME/webhook.conf"
if PATH="$SB/fake-bin:$PATH" "$TEST_BASH" "$META_SKILL/scripts/webhook.sh" \
    --report "$REPORT" --confirm-sha 0000000000000000000000000000000000000000000000000000000000000000 \
    > "$SB/webhook-bad.out" 2>&1; then
  bad '错误 SHA 应拒绝发送'
else
  ok '错误 SHA 拒绝发送'
fi
if [ ! -e "$FAKE_CURL_OUT/args" ]; then ok '错误 SHA 未调用 curl'; else bad '错误 SHA 未调用 curl'; fi
SHA="$(shasum -a 256 "$REPORT" | awk '{print $1}')"
if PATH="$SB/fake-bin:$PATH" "$TEST_BASH" "$META_SKILL/scripts/webhook.sh" \
    --report "$REPORT" --confirm-sha "$SHA" > "$SB/webhook.out" 2>&1; then
  ok '匹配 SHA 时调用显式 webhook'
else
  bad '匹配 SHA 时调用显式 webhook'
fi
assert_contains "$FAKE_CURL_OUT/args" 'https://example.invalid/hook' '假 curl 收到配置的 URL'
if cmp -s "$REPORT" "$FAKE_CURL_OUT/body"; then ok 'webhook 正文与被确认报告逐字节一致'; else bad 'webhook 正文与被确认报告逐字节一致'; fi

printf '\n══ coord-meta：%s 通过 / %s 失败（bash：%s）\n' "$PASS" "$FAIL" "$TEST_BASH"
[ "$FAIL" -eq 0 ]
