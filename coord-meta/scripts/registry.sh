#!/usr/bin/env bash
# coord-meta · 跨项目登记、版本化优先级决策与全局 ready 选择。
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
. "$HERE/lib.sh"
usage() {
  cat >&2 <<'EOF'
用法：
  registry.sh register --project DIR --priority N
  registry.sh priority --project DIR --priority N --decision ID --reason TEXT
  registry.sh list
  registry.sh next
next 调用 coord-ops ready queue，只选择、不派工；无 ready 项退出 3。
EOF
  exit 2
}
[ "$#" -ge 1 ] || usage
COMMAND="$1"; shift
case "$COMMAND" in register|priority|list|next) ;; *) usage ;; esac
PROJECT_INPUT=''
PRIORITY=''
DECISION=''
REASON=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project) [ "$#" -ge 2 ] || usage; PROJECT_INPUT="$2"; shift 2 ;;
    --priority) [ "$#" -ge 2 ] || usage; PRIORITY="$2"; shift 2 ;;
    --decision) [ "$#" -ge 2 ] || usage; DECISION="$2"; shift 2 ;;
    --reason) [ "$#" -ge 2 ] || usage; REASON="$2"; shift 2 ;;
    *) usage ;;
  esac
done
case "$PRIORITY" in ''|*[!0-9]*) [ "$COMMAND" = 'list' ] || [ "$COMMAND" = 'next' ] || usage ;; esac
case "$REASON" in *$'\t'*|*$'\n'*|*$'\r'*) meta_fail 'reason 不能含 tab 或换行。' ;; esac

update_priority() { # <project> <new-priority>
  local tmp="$META_HOME/projects.tsv.$$"
  awk -F '\t' -v OFS='\t' -v p="$1" -v priority="$2" '
    $1 == p { $3=priority; changed=1 }
    { print }
    END { if (!changed) exit 1 }
  ' "$PROJECTS" > "$tmp"
  mv "$tmp" "$PROJECTS"
}

case "$COMMAND" in
  register)
    [ -n "$PROJECT_INPUT" ] && [ -n "$PRIORITY" ] || usage
    meta_project "$PROJECT_INPUT"
    meta_init
    if awk -F '\t' -v p="$META_PROJECT" '$1 == p { found=1 } END { exit !found }' "$PROJECTS"; then
      old_session="$(awk -F '\t' -v p="$META_PROJECT" '$1 == p { print $2; exit }' "$PROJECTS")"
      old_priority="$(meta_priority "$META_PROJECT")"
      [ "$old_session" = "$META_SESSION" ] || meta_fail '项目已用另一个 session 登记；不静默改写。'
      [ "$old_priority" = "$PRIORITY" ] || meta_fail '优先级变化必须使用 priority 子命令并绑定 decision。'
      printf 'AIW_META_IDEMPOTENT: %s\n' "$META_PROJECT"
      exit 0
    fi
    printf '%s\t%s\t%s\t%s\n' "$META_PROJECT" "$META_SESSION" "$PRIORITY" "$(meta_now)" >> "$PROJECTS"
    printf 'AIW_META_REGISTERED: %s\nAIW_PRIORITY: %s\n' "$META_PROJECT" "$PRIORITY"
    ;;
  priority)
    [ -n "$PROJECT_INPUT" ] && [ -n "$PRIORITY" ] && [ -n "$DECISION" ] && [ -n "$REASON" ] || usage
    meta_safe_id "$DECISION" || meta_fail 'decision ID 含非法字符。'
    meta_project "$PROJECT_INPUT"
    meta_init
    awk -F '\t' -v p="$META_PROJECT" '$1 == p { found=1 } END { exit !found }' "$PROJECTS" || meta_fail '请先 register。'
    existing_version="$(awk -F '\t' -v id="$DECISION" '$4 == id { print $3; exit }' "$DECISIONS")"
    if [ -n "$existing_version" ]; then
      awk -F '\t' -v id="$DECISION" -v p="$META_PROJECT" -v v="$PRIORITY" -v r="$REASON" '
        $4 == id { if ($2 == p && $5 == "priority" && $6 == v && $7 == r) same=1; else conflict=1 }
        END { if (conflict || !same) exit 1 }
      ' "$DECISIONS" || meta_fail 'decision ID 已用于不同内容。'
      latest="$(awk -F '\t' -v p="$META_PROJECT" '$2 == p && $5 == "priority" { if ($3+0 > max) max=$3+0 } END { print max+0 }' "$DECISIONS")"
      if [ "$existing_version" = "$latest" ] && [ "$(meta_priority "$META_PROJECT")" != "$PRIORITY" ]; then
        update_priority "$META_PROJECT" "$PRIORITY"
      fi
      printf 'AIW_META_IDEMPOTENT: %s\nAIW_DECISION_VERSION: %s\n' "$DECISION" "$existing_version"
      exit 0
    fi
    version="$(awk -F '\t' -v p="$META_PROJECT" '$2 == p && $5 == "priority" { if ($3+0 > max) max=$3+0 } END { print max+1 }' "$DECISIONS")"
    printf '%s\t%s\t%s\t%s\tpriority\t%s\t%s\n' \
      "$(meta_now)" "$META_PROJECT" "$version" "$DECISION" "$PRIORITY" "$REASON" >> "$DECISIONS"
    update_priority "$META_PROJECT" "$PRIORITY"
    printf 'AIW_DECISION_VERSION: %s\nAIW_PRIORITY: %s\n' "$version" "$PRIORITY"
    ;;
  list)
    [ -f "$PROJECTS" ] || exit 0
    cat "$PROJECTS"
    ;;
  next)
    [ -f "$PROJECTS" ] || exit 3
    [ -x "$OPS_HOME/scripts/queue.sh" ] || meta_fail '全局 next 需要 coord-ops。'
    tab="$(printf '\t')"
    while IFS="$tab" read -r project session priority registered; do
      case "$project" in ''|\#*) continue ;; esac
      rc=0
      selected="$(AIW_COORD_HOME="$CORE_HOME" "$OPS_HOME/scripts/queue.sh" next --project "$project")" || rc=$?
      if [ "$rc" = '0' ]; then
        printf 'AIW_META_PROJECT: %s\nAIW_META_SESSION: %s\nAIW_META_PRIORITY: %s\n%s\n' \
          "$project" "$session" "$priority" "$selected"
        exit 0
      fi
      [ "$rc" = '3' ] || meta_fail "队列读取失败：$project"
    done < <(sort -t "$tab" -k3,3nr -k1,1 "$PROJECTS")
    exit 3
    ;;
esac
