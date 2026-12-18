#!/usr/bin/env bash
# tmux-claude-coord · 一次性只读对账；报告异常与清理候选，不修改状态、不清理窗口或锁。
set -euo pipefail

usage() {
  printf '用法：doctor.sh --project DIR [--session NAME]\n' >&2
  exit 2
}

fail() {
  printf 'tmux-claude-coord doctor: %s\n' "$1" >&2
  exit 2
}

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=lib.sh
. "$SKILL_DIR/scripts/lib.sh"

PROJECT_INPUT=''
SESSION_INPUT=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project) [ "$#" -ge 2 ] || usage; PROJECT_INPUT="$2"; shift 2 ;;
    --session) [ "$#" -ge 2 ] || usage; SESSION_INPUT="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$PROJECT_INPUT" ] || usage
command -v tmux >/dev/null 2>&1 || fail '缺少依赖：tmux。'
PROJECT="$(cd "$PROJECT_INPUT" 2>/dev/null && pwd -P)" || fail "项目目录不存在：$PROJECT_INPUT"
STATE="$PROJECT/.aiw"
META="$STATE/workspace.md"
BOARD="$STATE/board.md"
[ -f "$META" ] || fail 'workspace.md 不存在。'
[ -f "$BOARD" ] || fail 'board.md 不存在。'
grep -Fqx -- "- 项目根目录：$PROJECT" "$META" || fail 'workspace.md 与项目不匹配。'
SESSION="$SESSION_INPUT"
[ -n "$SESSION" ] || SESSION="$(aiw_meta_value 'tmux 工作区' "$META")"
aiw_safe_name "$SESSION" || fail '工作区名不合法。'
aiw_load_coord_identity "$META"

FINDINGS=0
WARNINGS=0
WINDOW_ID=''
WINDOW_STATE='missing'
window_state() { # <session> <window>；设置 WINDOW_ID / WINDOW_STATE
  WINDOW_ID="$(aiw_window_id "$1" "$2")"
  if [ -z "$WINDOW_ID" ]; then
    WINDOW_STATE='missing'
  elif [ "$(aiw_pane_field "$WINDOW_ID" '#{pane_dead}')" = '0' ]; then
    WINDOW_STATE='alive'
  else
    WINDOW_STATE='dead'
  fi
}

trim() {
  printf '%s' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

window_state "$SESSION" "$COORD_WINDOW"
printf 'AIW_DOCTOR_COORD session=%s window=%s state=%s generation=%s\n' \
  "$SESSION" "$COORD_WINDOW" "$WINDOW_STATE" "$COORD_GEN"
if [ "$WINDOW_STATE" != 'alive' ]; then
  printf 'FINDING coord=%s reason=current-coord-not-alive\n' "$COORD_NAME"
  FINDINGS=$((FINDINGS + 1))
fi

while IFS='|' read -r _ worker_cell _window_cell _mode_cell _brief_cell handoff_cell board_cell _rest; do
  worker="$(trim "$worker_cell")"
  worker="${worker//\`/}"
  case "$worker" in ''|'worker'|'---') continue ;; esac
  aiw_safe_name "$worker" || continue

  handoff_rel="$(printf '%s' "$handoff_cell" | grep -oE '\.aiw/handoffs/[a-z0-9.-]+\.md' | head -n 1 || true)"
  [ -n "$handoff_rel" ] || handoff_rel=".aiw/handoffs/$worker.md"
  handoff="$PROJECT/$handoff_rel"
  board_status="$(trim "$board_cell")"
  handoff_status='missing'
  if [ -f "$handoff" ]; then
    handoff_status="$(sed -n 's/^AIW_STATUS: //p' "$handoff" | head -n 1)"
    [ -n "$handoff_status" ] || handoff_status='unknown'
  fi
  window_state "$SESSION" "$worker"
  printf 'AIW_DOCTOR_WORKER worker=%s window=%s handoff=%s\n' "$worker" "$WINDOW_STATE" "$handoff_status"

  if [ "$handoff_status" = 'working' ] && [ "$WINDOW_STATE" != 'alive' ]; then
    printf 'FINDING worker=%s reason=working-window-%s\n' "$worker" "$WINDOW_STATE"
    FINDINGS=$((FINDINGS + 1))
  fi
  case "$board_status" in
    *working*)
      if [ "$handoff_status" != 'working' ]; then
        printf 'FINDING worker=%s reason=board-working-handoff-%s\n' "$worker" "$handoff_status"
        FINDINGS=$((FINDINGS + 1))
      fi
      ;;
  esac
  case "$board_status" in
    *已验收*|*已完成*|*已关闭*|*已合并*|*全闭环*)
      if [ "$WINDOW_STATE" != 'missing' ]; then
        printf 'CLEANUP_CANDIDATE worker=%s window=%s reason=board-complete-window-retained\n' \
          "$worker" "$WINDOW_STATE"
        FINDINGS=$((FINDINGS + 1))
      fi
      ;;
  esac
  if [ -f "$handoff" ] && ! grep -q '^AIW_TASK_ID: ' "$handoff"; then
    printf 'LEGACY worker=%s reason=missing-task-identity\n' "$worker"
    WARNINGS=$((WARNINGS + 1))
  fi
  if [ -f "$handoff" ]; then
    handoff_gen="$(sed -n 's/^AIW_COORD_GENERATION: //p' "$handoff" | head -n 1)"
    case "$handoff_gen" in
      ''|unknown|"$COORD_GEN") ;;
      *)
        if [ "$handoff_status" = 'working' ]; then
          printf 'FINDING worker=%s reason=reporting-old-generation-%s\n' "$worker" "$handoff_gen"
          FINDINGS=$((FINDINGS + 1))
        fi
        ;;
    esac
  fi
done < <(awk '
  /^## Worker 登记/ { active=1; next }
  active && /^## / { exit }
  active && /^\|/ { print }
' "$BOARD")

LOCK="${AIW_HEAVY_LOCK:-$HOME/.claude/aiw/locks/heavy}"
if [ -d "$LOCK" ]; then
  if [ -f "$LOCK/owner" ]; then
    lock_worker="$(sed -n 's/^AIW_WORKER: //p' "$LOCK/owner" | head -n 1)"
    lock_session="$(sed -n 's/^AIW_SESSION: //p' "$LOCK/owner" | head -n 1)"
    printf 'AIW_DOCTOR_HEAVY status=held session=%s worker=%s\n' "${lock_session:-unknown}" "${lock_worker:-unknown}"
    if [ "$lock_session" = "$SESSION" ] && [ -n "$lock_worker" ] && aiw_safe_name "$lock_worker"; then
      window_state "$SESSION" "$lock_worker"
      if [ "$WINDOW_STATE" != 'alive' ]; then
        printf 'STALE_LOCK_CANDIDATE worker=%s window=%s reason=owner-not-alive\n' "$lock_worker" "$WINDOW_STATE"
        FINDINGS=$((FINDINGS + 1))
      fi
    fi
  else
    printf 'FINDING heavy=held reason=owner-missing\n'
    FINDINGS=$((FINDINGS + 1))
  fi
else
  if [ -e "$LOCK" ]; then
    printf 'FINDING heavy=invalid reason=lock-path-not-directory\n'
    FINDINGS=$((FINDINGS + 1))
  else
    printf 'AIW_DOCTOR_HEAVY status=free\n'
  fi
fi

MANIFEST="$STATE/manifest.sha256"
if [ -f "$MANIFEST" ] && [ -s "$MANIFEST" ]; then
  if command -v shasum >/dev/null 2>&1; then
    printf 'AIW_DOCTOR_SPEC manifest=present\n'
    drift_out="$(cd "$PROJECT" && shasum -a 256 -c ".aiw/manifest.sha256" 2>&1 || true)"
    while IFS= read -r line; do
      case "$line" in
        *': FAILED'*)
          rel="${line%: FAILED}"
          printf 'FINDING spec=%s reason=manifest-drift\n' "$rel"
          FINDINGS=$((FINDINGS + 1))
          ;;
        'shasum: '*': No such file'*' directory')
          rel="${line#shasum: }"
          rel="${rel%%: No such file*}"
          printf 'FINDING spec=%s reason=manifest-drift\n' "$rel"
          FINDINGS=$((FINDINGS + 1))
          ;;
      esac
    done <<EOF
$drift_out
EOF
  else
    printf 'WARNING spec=manifest-unchecked reason=shasum-missing\n'
    WARNINGS=$((WARNINGS + 1))
  fi
fi

if [ -d "$STATE/inbox" ]; then
  inbox_now="$(date +%s)"
  for inbox_file in "$STATE/inbox"/*.md; do
    [ -e "$inbox_file" ] || continue
    grep -q '^AIW_INBOX: pending' "$inbox_file" || continue
    inbox_mtime="$(stat -f %m "$inbox_file" 2>/dev/null || stat -c %Y "$inbox_file" 2>/dev/null || printf '%s' "$inbox_now")"
    case "$inbox_mtime" in ''|*[!0-9]*) continue ;; esac
    inbox_age_h=$(( (inbox_now - inbox_mtime) / 3600 ))
    if [ "$inbox_age_h" -ge 24 ]; then
      printf 'FINDING inbox=%s reason=inbox-stale age_hours=%s\n' "$(basename "$inbox_file")" "$inbox_age_h"
      FINDINGS=$((FINDINGS + 1))
    fi
  done
fi

printf 'AIW_DOCTOR_SUMMARY findings=%s warnings=%s\n' "$FINDINGS" "$WARNINGS"
[ "$FINDINGS" -eq 0 ]
