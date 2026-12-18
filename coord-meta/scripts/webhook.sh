#!/usr/bin/env bash
# coord-meta · 可选 webhook；显式命令 + 报告 SHA 双重绑定，默认不发送任何内容。
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
. "$HERE/lib.sh"
usage() { printf '用法：webhook.sh --report FILE --confirm-sha SHA256\n需先在 meta home/webhook.conf 写：AIW_WEBHOOK_URL: https://...\n' >&2; exit 2; }
REPORT=''
CONFIRM=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --report) [ "$#" -ge 2 ] || usage; REPORT="$2"; shift 2 ;;
    --confirm-sha) [ "$#" -ge 2 ] || usage; CONFIRM="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$REPORT" ] && [ -n "$CONFIRM" ] || usage
[ -f "$REPORT" ] || meta_fail '报告不存在。'
CONFIG="$META_HOME/webhook.conf"
[ -f "$CONFIG" ] || meta_fail 'webhook 未配置；不会发送。'
URL="$(sed -n 's/^AIW_WEBHOOK_URL: //p' "$CONFIG" | head -n 1)"
case "$URL" in https://*) ;; *) meta_fail 'webhook URL 必须使用 https。' ;; esac
case "$URL" in *$'\n'*|*$'\r'*) meta_fail 'webhook URL 含换行。' ;; esac
printf '%s' "$CONFIRM" | grep -Eq '^[0-9a-f]{64}$' || meta_fail 'confirm-sha 格式不正确。'
ACTUAL="$(meta_sha256 "$REPORT")"
[ "$ACTUAL" = "$CONFIRM" ] || meta_fail '报告 SHA 与确认值不一致；未发送。'
command -v curl >/dev/null 2>&1 || meta_fail '缺少 curl；未发送。'
curl --fail --silent --show-error --request POST \
  --header 'Content-Type: text/markdown; charset=utf-8' \
  --data-binary "@$REPORT" "$URL"
meta_init
printf '%s\t%s\n' "$(meta_now)" "$ACTUAL" >> "$META_HOME/webhook.log"
printf 'AIW_WEBHOOK_SENT: %s\n' "$ACTUAL"
