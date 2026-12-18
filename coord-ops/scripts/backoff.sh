#!/usr/bin/env bash
# coord-ops · 记录 429 退避；只更新对应 attempt 的 handoff 与事件日志，不重跑命令、不换模型。
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
用法：backoff.sh --project DIR --worker NAME --attempt ID [--kind 429] [--delay-seconds N]
按 policy.md 计算退避；超过 retry_429_max 后保持 blocked 并输出 retry-exhausted。
EOF
  exit 2
}
fail() { printf 'coord-ops backoff: %s\n' "$1" >&2; exit 1; }

PROJECT_INPUT=''
WORKER=''
ATTEMPT=''
KIND='429'
DELAY_OVERRIDE=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project) [ "$#" -ge 2 ] || usage; PROJECT_INPUT="$2"; shift 2 ;;
    --worker) [ "$#" -ge 2 ] || usage; WORKER="$2"; shift 2 ;;
    --attempt) [ "$#" -ge 2 ] || usage; ATTEMPT="$2"; shift 2 ;;
    --kind) [ "$#" -ge 2 ] || usage; KIND="$2"; shift 2 ;;
    --delay-seconds) [ "$#" -ge 2 ] || usage; DELAY_OVERRIDE="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$PROJECT_INPUT" ] && [ -n "$WORKER" ] && [ -n "$ATTEMPT" ] || usage
[ "$KIND" = '429' ] || fail '只接受 --kind 429；其他错误不要套用速率限制重试。'
case "$WORKER" in ''|*[!a-z0-9-]*|-*) fail 'worker 名不合法。' ;; esac
case "$ATTEMPT" in ''|*[!A-Za-z0-9._-]*) fail 'attempt 只能含字母、数字、点、下划线和连字符。' ;; esac
PROJECT="$(cd "$PROJECT_INPUT" 2>/dev/null && pwd -P)" || fail '项目目录不存在。'
STATE="$PROJECT/.aiw"
HANDOFF="$STATE/handoffs/$WORKER.md"
POLICY="$STATE/policy.md"
[ -f "$HANDOFF" ] || fail "handoff 不存在：$HANDOFF"
grep -Fqx -- "AIW_ATTEMPT_ID: $ATTEMPT" "$HANDOFF" || fail 'attempt 与 handoff 当前身份不一致；拒绝记录旧错误。'

policy_value() {
  sed -n "s/^$2: //p" "$1" 2>/dev/null | head -n 1
}
MAX_RETRIES="$(policy_value "$POLICY" retry_429_max)"
BASE_DELAY="$(policy_value "$POLICY" retry_429_base_seconds)"
FALLBACK="$(policy_value "$POLICY" fallback_model)"
case "$MAX_RETRIES" in ''|*[!0-9]*) MAX_RETRIES=2 ;; esac
case "$BASE_DELAY" in ''|*[!0-9]*) BASE_DELAY=900 ;; esac
[ -n "$FALLBACK" ] || FALLBACK='none'
case "$FALLBACK" in *$'\n'*|*$'\r'*) fail 'fallback_model 不能含换行。' ;; esac
RETRY="$(sed -n 's/^AIW_RETRY_COUNT: //p' "$HANDOFF" | head -n 1)"
case "$RETRY" in ''|*[!0-9]*) RETRY=0 ;; esac
RETRY=$((RETRY + 1))
if [ -n "$DELAY_OVERRIDE" ]; then
  case "$DELAY_OVERRIDE" in ''|*[!0-9]*) fail 'delay-seconds 必须是非负整数。' ;; esac
  DELAY="$DELAY_OVERRIDE"
else
  DELAY="$BASE_DELAY"
  n=1
  while [ "$n" -lt "$RETRY" ] && [ "$DELAY" -lt 86400 ]; do
    DELAY=$((DELAY * 2))
    [ "$DELAY" -le 86400 ] || DELAY=86400
    n=$((n + 1))
  done
fi

NOW_EPOCH="$(date +%s)"
if [ "$RETRY" -gt "$MAX_RETRIES" ]; then
  WAKE='none'
  REASON='rate-limit-exhausted'
else
  WAKE_EPOCH=$((NOW_EPOCH + DELAY))
  WAKE="$(date -u -r "$WAKE_EPOCH" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$WAKE_EPOCH" +%Y-%m-%dT%H:%M:%SZ)"
  REASON='rate-limit'
fi
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
TMP="$HANDOFF.backoff.$$"
awk -v now="$NOW" -v wake="$WAKE" -v reason="$REASON" -v retry="$RETRY" '
  /^AIW_STATUS:/ { print "AIW_STATUS: blocked"; seen_status=1; next }
  /^AIW_UPDATED_AT:/ { print "AIW_UPDATED_AT: " now; seen_updated=1; next }
  /^AIW_WAKE_AT:/ { print "AIW_WAKE_AT: " wake; seen_wake=1; next }
  /^AIW_BLOCKED_REASON:/ { print "AIW_BLOCKED_REASON: " reason; seen_reason=1; next }
  /^AIW_RETRY_COUNT:/ { print "AIW_RETRY_COUNT: " retry; seen_retry=1; next }
  { print }
  END {
    if (!seen_status) print "AIW_STATUS: blocked"
    if (!seen_updated) print "AIW_UPDATED_AT: " now
    if (!seen_wake) print "AIW_WAKE_AT: " wake
    if (!seen_reason) print "AIW_BLOCKED_REASON: " reason
    if (!seen_retry) print "AIW_RETRY_COUNT: " retry
  }
' "$HANDOFF" > "$TMP"
mv "$TMP" "$HANDOFF"
mkdir -p "$STATE/ops"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$NOW" "$WORKER" "$ATTEMPT" "$KIND" "$REASON" "$WAKE" >> "$STATE/ops/events.tsv"
printf 'AIW_STATUS: blocked\nAIW_BLOCKED_REASON: %s\nAIW_RETRY_COUNT: %s\nAIW_WAKE_AT: %s\n' \
  "$REASON" "$RETRY" "$WAKE"
if [ "$RETRY" -gt "$MAX_RETRIES" ]; then
  printf 'AIW_RETRY_ALLOWED: false\n请交 coord / 用户决定，不再自动建议重试。\n'
else
  printf 'AIW_RETRY_ALLOWED: true\n到期只生成恢复候选，不自动执行。\n'
fi
printf 'AIW_FALLBACK_MODEL: %s\n' "$FALLBACK"
