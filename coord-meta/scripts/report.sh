#!/usr/bin/env bash
# coord-meta · 从 registry / doctor / 证据账生成日报；不把在线时长当成果。
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
. "$HERE/lib.sh"
usage() { printf '用法：report.sh [--date YYYY-MM-DD] [--output 新文件]\n' >&2; exit 2; }
DATE="$(date -u +%Y-%m-%d)"
OUTPUT=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --date) [ "$#" -ge 2 ] || usage; DATE="$2"; shift 2 ;;
    --output) [ "$#" -ge 2 ] || usage; OUTPUT="$2"; shift 2 ;;
    *) usage ;;
  esac
done
printf '%s' "$DATE" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' || meta_fail 'date 格式应为 YYYY-MM-DD。'
[ -f "$PROJECTS" ] || meta_fail '尚无项目登记。'
TMP="$(mktemp -d /tmp/coord-meta-report.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

metric_cell() { # <project> <metric>
  awk -F '\t' -v date="$DATE" -v project="$1" -v metric="$2" '
    substr($1,1,10) == date && $3 == project && $6 == metric { sum += $7; count++ }
    END { if (count) printf "%.3f", sum; else printf "—" }
  ' "$LEDGER" 2>/dev/null
}
ready_count() {
  local count
  [ -x "$OPS_HOME/scripts/queue.sh" ] || { printf '—'; return 0; }
  count="$(AIW_COORD_HOME="$CORE_HOME" "$OPS_HOME/scripts/queue.sh" list --project "$1" 2>/dev/null |
    grep -c 'status=ready' || true)"
  printf '%s' "$count"
}

generate() {
  printf '# Coord 经营日报 · %s\n\n' "$DATE"
  printf '> 口径：只汇总有证据的交付、介入、恢复耗时与成本；在线时长和 agent 数量不计为成果。「—」表示未记录，不表示实际为零。\n\n'
  printf '| 优先级 | 项目 | 工作区 | coord 代际 | doctor | ready |\n|---:|---|---|---:|---|---:|\n'
  local tab project session priority registered idx=0 generation doctor_rc summary health ready
  tab="$(printf '\t')"
  while IFS="$tab" read -r project session priority registered; do
    case "$project" in ''|\#*) continue ;; esac
    idx=$((idx + 1))
    generation="$(sed -n 's/^- coord 代数：//p' "$project/.aiw/workspace.md" 2>/dev/null | head -n 1)"
    [ -n "$generation" ] || generation='1(旧格式)'
    doctor_rc=0
    "$CORE_HOME/scripts/doctor.sh" --project "$project" --session "$session" > "$TMP/doctor.$idx" 2>&1 || doctor_rc=$?
    summary="$(sed -n 's/^AIW_DOCTOR_SUMMARY /&/p' "$TMP/doctor.$idx" | head -n 1)"
    if [ "$doctor_rc" = '0' ]; then health='ok'; else health="rc=$doctor_rc ${summary:-无摘要}"; fi
    ready="$(ready_count "$project")"
    printf '| %s | %s | %s | %s | %s | %s |\n' "$priority" "${project//|/\\|}" "$session" "$generation" "$health" "$ready"
  done < <(sort -t "$tab" -k3,3nr -k1,1 "$PROJECTS")

  printf '\n## 当日证据账\n\n'
  printf '| 项目 | 交付 | 人工介入 | 恢复秒 | 输入 tokens | 输出 tokens | USD | CNY |\n|---|---:|---:|---:|---:|---:|---:|---:|\n'
  while IFS="$tab" read -r project session priority registered; do
    case "$project" in ''|\#*) continue ;; esac
    printf '| %s | %s | %s | %s | %s | %s | %s | %s |\n' \
      "${project//|/\\|}" \
      "$(metric_cell "$project" delivery)" \
      "$(metric_cell "$project" intervention)" \
      "$(metric_cell "$project" recovery_seconds)" \
      "$(metric_cell "$project" input_tokens)" \
      "$(metric_cell "$project" output_tokens)" \
      "$(metric_cell "$project" cost_usd)" \
      "$(metric_cell "$project" cost_cny)"
  done < <(sort -t "$tab" -k3,3nr -k1,1 "$PROJECTS")
  decision_count="$(awk -F '\t' -v date="$DATE" 'substr($1,1,10) == date { count++ } END { print count+0 }' "$DECISIONS" 2>/dev/null)"
  printf '\n## 决策与审计\n\n- 当日版本化优先级决策：%s 条。\n- 证据账：`%s`（每条含 event ID 与 evidence SHA-256）。\n- doctor 异常只代表需核查，不自动清理或恢复。\n' "$decision_count" "$LEDGER"
}

if [ -z "$OUTPUT" ]; then
  generate
else
  [ ! -e "$OUTPUT" ] || meta_fail "输出已存在，拒绝覆盖：$OUTPUT"
  [ -d "$(dirname "$OUTPUT")" ] || meta_fail '输出目录不存在。'
  generate > "$TMP/report.md"
  cp "$TMP/report.md" "$OUTPUT"
  printf 'AIW_META_REPORT: %s\n' "$OUTPUT"
fi
