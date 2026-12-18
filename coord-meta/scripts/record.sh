#!/usr/bin/env bash
# coord-meta · 记录有证据的交付/介入/恢复/成本事件；不采集、不估算、不伪造用量。
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
. "$HERE/lib.sh"
usage() {
  cat >&2 <<'EOF'
用法：record.sh --project DIR --task ID --attempt ID --event ID \
  --metric delivery|intervention|recovery_seconds|input_tokens|output_tokens|cost_usd|cost_cny \
  --value 非负数字 --evidence FILE
event ID 幂等；evidence 记录绝对路径与 SHA-256。未测量的数据不要记录。
EOF
  exit 2
}
PROJECT_INPUT=''
TASK=''
ATTEMPT=''
EVENT=''
METRIC=''
VALUE=''
EVIDENCE_INPUT=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project) [ "$#" -ge 2 ] || usage; PROJECT_INPUT="$2"; shift 2 ;;
    --task) [ "$#" -ge 2 ] || usage; TASK="$2"; shift 2 ;;
    --attempt) [ "$#" -ge 2 ] || usage; ATTEMPT="$2"; shift 2 ;;
    --event) [ "$#" -ge 2 ] || usage; EVENT="$2"; shift 2 ;;
    --metric) [ "$#" -ge 2 ] || usage; METRIC="$2"; shift 2 ;;
    --value) [ "$#" -ge 2 ] || usage; VALUE="$2"; shift 2 ;;
    --evidence) [ "$#" -ge 2 ] || usage; EVIDENCE_INPUT="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$PROJECT_INPUT" ] && [ -n "$TASK" ] && [ -n "$ATTEMPT" ] && [ -n "$EVENT" ] &&
  [ -n "$METRIC" ] && [ -n "$VALUE" ] && [ -n "$EVIDENCE_INPUT" ] || usage
meta_safe_id "$TASK" || meta_fail 'task ID 含非法字符。'
meta_safe_id "$ATTEMPT" || meta_fail 'attempt ID 含非法字符。'
meta_safe_id "$EVENT" || meta_fail 'event ID 含非法字符。'
case "$METRIC" in delivery|intervention|recovery_seconds|input_tokens|output_tokens|cost_usd|cost_cny) ;; *) usage ;; esac
printf '%s' "$VALUE" | grep -Eq '^[0-9]+([.][0-9]+)?$' || meta_fail 'value 必须是非负数字。'
meta_project "$PROJECT_INPUT"
meta_init
awk -F '\t' -v p="$META_PROJECT" '$1 == p { found=1 } END { exit !found }' "$PROJECTS" || meta_fail '请先 register 项目。'
case "$EVIDENCE_INPUT" in /*) EVIDENCE="$EVIDENCE_INPUT" ;; *) EVIDENCE="$META_PROJECT/$EVIDENCE_INPUT" ;; esac
[ -f "$EVIDENCE" ] || meta_fail 'evidence 必须是存在的文件。'
EVIDENCE="$(cd "$(dirname "$EVIDENCE")" && pwd -P)/$(basename "$EVIDENCE")"
case "$EVIDENCE" in *$'\t'*|*$'\n'*|*$'\r'*) meta_fail 'evidence 路径不能含 tab 或换行。' ;; esac
EVIDENCE_REF="$EVIDENCE#sha256:$(meta_sha256 "$EVIDENCE")"
existing="$(awk -F '\t' -v id="$EVENT" '$2 == id { print; exit }' "$LEDGER")"
if [ -n "$existing" ]; then
  printf '%s\n' "$existing" | awk -F '\t' -v p="$META_PROJECT" -v task="$TASK" -v attempt="$ATTEMPT" \
    -v metric="$METRIC" -v value="$VALUE" -v evidence="$EVIDENCE_REF" '
    { if ($3 == p && $4 == task && $5 == attempt && $6 == metric && $7 == value && $8 == evidence) same=1 }
    END { exit !same }
  ' || meta_fail 'event ID 已用于不同内容。'
  printf 'AIW_META_IDEMPOTENT: %s\n' "$EVENT"
  exit 0
fi
now="$(meta_now)"
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$now" "$EVENT" "$META_PROJECT" "$TASK" "$ATTEMPT" "$METRIC" "$VALUE" "$EVIDENCE_REF" >> "$LEDGER"
printf 'AIW_META_RECORDED: %s\nAIW_METRIC: %s\nAIW_VALUE: %s\n' "$EVENT" "$METRIC" "$VALUE"
