#!/usr/bin/env bash
# coord-ops · 可选 ready queue；只排队/选择/确认已启动，不自动派工。
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
用法：
  queue.sh submit --project DIR --task NAME --brief FILE --decision ID [--priority N] [--generation N]
  queue.sh next   --project DIR [--generation N]
  queue.sh list   --project DIR
  queue.sh ack    --project DIR --task NAME --attempt ID [--generation N]
next 无当前代 ready 项时退出 3；ack 前必须已有对应 attempt 的 worker handoff。
EOF
  exit 2
}
fail() { printf 'coord-ops queue: %s\n' "$1" >&2; exit 1; }

OPS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
COORD_HOME="${AIW_COORD_HOME:-$(cd "$OPS_DIR/../tmux-claude-coord" && pwd -P)}"
# shellcheck source=../../tmux-claude-coord/scripts/lib.sh
. "$COORD_HOME/scripts/lib.sh"
[ "$#" -ge 1 ] || usage
COMMAND="$1"
shift
case "$COMMAND" in submit|next|list|ack) ;; *) usage ;; esac

PROJECT_INPUT=''
TASK=''
BRIEF_INPUT=''
DECISION=''
ATTEMPT=''
PRIORITY=50
GENERATION=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project) [ "$#" -ge 2 ] || usage; PROJECT_INPUT="$2"; shift 2 ;;
    --task) [ "$#" -ge 2 ] || usage; TASK="$2"; shift 2 ;;
    --brief) [ "$#" -ge 2 ] || usage; BRIEF_INPUT="$2"; shift 2 ;;
    --decision) [ "$#" -ge 2 ] || usage; DECISION="$2"; shift 2 ;;
    --attempt) [ "$#" -ge 2 ] || usage; ATTEMPT="$2"; shift 2 ;;
    --priority) [ "$#" -ge 2 ] || usage; PRIORITY="$2"; shift 2 ;;
    --generation) [ "$#" -ge 2 ] || usage; GENERATION="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$PROJECT_INPUT" ] || usage
PROJECT="$(cd "$PROJECT_INPUT" 2>/dev/null && pwd -P)" || fail '项目目录不存在。'
STATE="$PROJECT/.aiw"
META="$STATE/workspace.md"
[ -f "$META" ] || fail 'workspace.md 不存在。'
SESSION="$(aiw_meta_value 'tmux 工作区' "$META")"
aiw_load_coord_identity "$META"
[ -n "$GENERATION" ] || GENERATION="$COORD_GEN"
case "$GENERATION" in ''|*[!0-9]*) fail 'generation 必须是正整数。' ;; esac
[ "$GENERATION" -gt 0 ] || fail 'generation 必须是正整数。'
QUEUE="$STATE/ops/queue"

if [ "$COMMAND" = 'submit' ] || [ "$COMMAND" = 'ack' ]; then
  aiw_guard_coord_caller "$COORD_GEN" || exit 1
fi
if [ "$COMMAND" = 'submit' ] || [ "$COMMAND" = 'ack' ]; then
  aiw_safe_name "$TASK" || fail 'task 必须使用与 worker 相同的安全短名。'
fi
case "$PRIORITY" in ''|*[!0-9]*) fail 'priority 必须是非负整数。' ;; esac
case "$DECISION$ATTEMPT" in *$'\n'*|*$'\r'*) fail 'decision 与 attempt 不能含换行。' ;; esac

value() { sed -n "s/^$2: //p" "$1" 2>/dev/null | head -n 1; }

case "$COMMAND" in
  submit)
    [ -n "$BRIEF_INPUT" ] && [ -n "$DECISION" ] || usage
    case "$DECISION" in *[!A-Za-z0-9._-]*) fail 'decision 只能含字母、数字、点、下划线和连字符。' ;; esac
    case "$BRIEF_INPUT" in /*) BRIEF="$BRIEF_INPUT" ;; *) BRIEF="$PROJECT/$BRIEF_INPUT" ;; esac
    [ -f "$BRIEF" ] || fail 'brief 不存在。'
    BRIEF_DIR="$(cd "$(dirname "$BRIEF")" && pwd -P)"
    BRIEF="$BRIEF_DIR/$(basename "$BRIEF")"
    [ "$BRIEF_DIR" = "$STATE/briefs" ] || fail 'brief 必须位于 .aiw/briefs。'
    mkdir -p "$QUEUE"
    ENTRY="$QUEUE/$TASK"
    if [ -d "$ENTRY" ]; then
      [ -f "$ENTRY/fields" ] || fail '队列项存在但 fields 缺失；拒绝覆盖。'
      grep -Fqx -- "AIW_DECISION_ID: $DECISION" "$ENTRY/fields" &&
        grep -Fqx -- "AIW_COORD_GENERATION: $GENERATION" "$ENTRY/fields" &&
        grep -Fqx -- "AIW_BRIEF: $BRIEF" "$ENTRY/fields" &&
        grep -Fqx -- "AIW_PRIORITY: $PRIORITY" "$ENTRY/fields" ||
        fail '同 task 已有不同内容的队列项；请使用新 task 或由用户撤销旧决策。'
      printf 'AIW_QUEUE_IDEMPOTENT: %s\n' "$TASK"
      cat "$ENTRY/fields"
      exit 0
    fi
    [ ! -e "$ENTRY" ] || fail '队列路径已被非目录占用。'
    mkdir "$ENTRY"
    TMP="$ENTRY/.fields.$$"
    printf '%s\n' \
      'AIW_QUEUE_STATUS: ready' \
      "AIW_TASK_ID: $TASK" \
      "AIW_BRIEF: $BRIEF" \
      "AIW_PRIORITY: $PRIORITY" \
      "AIW_DECISION_ID: $DECISION" \
      "AIW_COORD_GENERATION: $GENERATION" \
      'AIW_ATTEMPT_ID: none' \
      "AIW_CREATED_AT: $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$TMP"
    mv "$TMP" "$ENTRY/fields"
    printf 'AIW_QUEUE_SUBMITTED: %s\n' "$TASK"
    cat "$ENTRY/fields"
    ;;
  list)
    for fields in "$QUEUE"/*/fields; do
      [ -f "$fields" ] || continue
      task="$(value "$fields" AIW_TASK_ID)"
      status="$(value "$fields" AIW_QUEUE_STATUS)"
      priority="$(value "$fields" AIW_PRIORITY)"
      decision="$(value "$fields" AIW_DECISION_ID)"
      printf 'AIW_QUEUE_ITEM task=%s status=%s priority=%s decision=%s\n' "$task" "$status" "$priority" "$decision"
    done
    ;;
  next)
    best=''
    best_priority=-1
    for fields in "$QUEUE"/*/fields; do
      [ -f "$fields" ] || continue
      [ "$(value "$fields" AIW_QUEUE_STATUS)" = 'ready' ] || continue
      [ "$(value "$fields" AIW_COORD_GENERATION)" = "$GENERATION" ] || continue
      task="$(value "$fields" AIW_TASK_ID)"
      priority="$(value "$fields" AIW_PRIORITY)"
      case "$priority" in ''|*[!0-9]*) continue ;; esac
      if [ -z "$best" ] || [ "$priority" -gt "$best_priority" ] ||
        { [ "$priority" -eq "$best_priority" ] && [ "$task" \< "$best" ]; }; then
        best="$task"
        best_priority="$priority"
      fi
    done
    [ -n "$best" ] || exit 3
    printf 'AIW_QUEUE_NEXT: %s\n' "$best"
    cat "$QUEUE/$best/fields"
    ;;
  ack)
    [ -n "$ATTEMPT" ] || usage
    case "$ATTEMPT" in *[!A-Za-z0-9._-]*) fail 'attempt 含非法字符。' ;; esac
    ENTRY="$QUEUE/$TASK"
    [ -f "$ENTRY/fields" ] || fail '队列项不存在。'
    grep -Fqx -- "AIW_COORD_GENERATION: $GENERATION" "$ENTRY/fields" || fail '队列项代际不匹配。'
    HANDOFF="$STATE/handoffs/$TASK.md"
    [ -f "$HANDOFF" ] || fail 'ack 前必须先 spawn 并生成 worker handoff。'
    grep -Fqx -- "AIW_ATTEMPT_ID: $ATTEMPT" "$HANDOFF" || fail 'ack attempt 与 worker handoff 不一致。'
    grep -Fqx -- "AIW_READY: $ATTEMPT" "$HANDOFF" || fail 'ack 前必须完成同 attempt 的 ready 握手。'
    status="$(value "$ENTRY/fields" AIW_QUEUE_STATUS)"
    old_attempt="$(value "$ENTRY/fields" AIW_ATTEMPT_ID)"
    if [ "$status" = 'spawned' ] && [ "$old_attempt" = "$ATTEMPT" ]; then
      printf 'AIW_QUEUE_IDEMPOTENT: %s\n' "$TASK"
      exit 0
    fi
    [ "$status" = 'ready' ] || fail "只有 ready 项可 ack，当前是 $status。"
    TMP="$ENTRY/fields.$$"
    awk -v attempt="$ATTEMPT" '
      /^AIW_QUEUE_STATUS:/ { print "AIW_QUEUE_STATUS: spawned"; next }
      /^AIW_ATTEMPT_ID:/ { print "AIW_ATTEMPT_ID: " attempt; next }
      { print }
    ' "$ENTRY/fields" > "$TMP"
    mv "$TMP" "$ENTRY/fields"
    printf 'AIW_QUEUE_ACKED: %s\nAIW_ATTEMPT_ID: %s\n' "$TASK" "$ATTEMPT"
    ;;
esac
