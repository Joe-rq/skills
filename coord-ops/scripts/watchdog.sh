#!/usr/bin/env bash
# coord-ops · 项目外运行的只读巡查；发现恢复候选并写 ops 日志，不自动重启、派工或换模型。
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
用法：watchdog.sh --project DIR [--once] [--stale-after 秒，默认 900]
      watchdog.sh --project DIR --watch [--interval 秒，默认 60] [--stale-after 秒]
默认 --once。--watch 是前台循环，不安装定时器或守护进程。
EOF
  exit 2
}
fail() { printf 'coord-ops watchdog: %s\n' "$1" >&2; exit 2; }

OPS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
COORD_HOME="${AIW_COORD_HOME:-$(cd "$OPS_DIR/../tmux-claude-coord" && pwd -P)}"
# shellcheck source=../../tmux-claude-coord/scripts/lib.sh
. "$COORD_HOME/scripts/lib.sh"

PROJECT_INPUT=''
WATCH=0
INTERVAL=60
STALE_AFTER=900
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project) [ "$#" -ge 2 ] || usage; PROJECT_INPUT="$2"; shift 2 ;;
    --once) WATCH=0; shift ;;
    --watch) WATCH=1; shift ;;
    --interval) [ "$#" -ge 2 ] || usage; INTERVAL="$2"; shift 2 ;;
    --stale-after) [ "$#" -ge 2 ] || usage; STALE_AFTER="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$PROJECT_INPUT" ] || usage
case "$INTERVAL$STALE_AFTER" in *[!0-9]*) fail 'interval 与 stale-after 必须是非负整数。' ;; esac
[ "$INTERVAL" -gt 0 ] || fail 'interval 必须大于 0。'
PROJECT="$(cd "$PROJECT_INPUT" 2>/dev/null && pwd -P)" || fail '项目目录不存在。'
STATE="$PROJECT/.aiw"
META="$STATE/workspace.md"
BOARD="$STATE/board.md"
[ -f "$META" ] && [ -f "$BOARD" ] || fail '工作区缺少 workspace.md 或 board.md。'
SESSION="$(aiw_meta_value 'tmux 工作区' "$META")"
aiw_safe_name "$SESSION" || fail '工作区名不合法。'
mkdir -p "$STATE/ops"

iso_epoch() {
  date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null || date -u -d "$1" +%s 2>/dev/null
}
mtime_epoch() {
  stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null
}
trim() { printf '%s' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }

run_once() {
  local now doctor_rc candidates worker_cell worker handoff_cell handoff_rel handoff
  local status wake wake_epoch mtime age event
  now="$(date +%s)"
  doctor_rc=0
  "$COORD_HOME/scripts/doctor.sh" --project "$PROJECT" --session "$SESSION" || doctor_rc=$?
  candidates=0
  while IFS='|' read -r _ worker_cell _window_cell _mode_cell _brief_cell handoff_cell _status_cell _rest; do
    worker="$(trim "$worker_cell")"
    worker="${worker//\`/}"
    case "$worker" in ''|'worker'|'---') continue ;; esac
    aiw_safe_name "$worker" || continue
    handoff_rel="$(printf '%s' "$handoff_cell" | grep -oE '\.aiw/handoffs/[a-z0-9.-]+\.md' | head -n 1 || true)"
    [ -n "$handoff_rel" ] || handoff_rel=".aiw/handoffs/$worker.md"
    handoff="$PROJECT/$handoff_rel"
    [ -f "$handoff" ] || continue
    status="$(sed -n 's/^AIW_STATUS: //p' "$handoff" | head -n 1)"
    wake="$(sed -n 's/^AIW_WAKE_AT: //p' "$handoff" | head -n 1)"
    if [ -n "$wake" ] && [ "$wake" != 'none' ]; then
      if printf '%s' "$wake" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'; then
        wake_epoch="$(iso_epoch "$wake" || true)"
        if [ -n "$wake_epoch" ] && [ "$wake_epoch" -le "$now" ]; then
          event="RECOVERY_CANDIDATE worker=$worker reason=backoff-due wake=$wake"
          printf '%s\n' "$event"
          printf '%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$event" >> "$STATE/ops/watchdog.log"
          candidates=$((candidates + 1))
        fi
      else
        printf 'FINDING worker=%s reason=invalid-wake-at\n' "$worker"
        candidates=$((candidates + 1))
      fi
    fi
    if [ "$status" = 'working' ]; then
      wid="$(aiw_window_id "$SESSION" "$worker")"
      if [ -n "$wid" ] && [ "$(aiw_pane_field "$wid" '#{pane_dead}')" = '0' ]; then
        mtime="$(mtime_epoch "$handoff")"
        age=$((now - mtime))
        if [ "$age" -ge "$STALE_AFTER" ]; then
          event="STALE_CANDIDATE worker=$worker reason=no-handoff-update age=$age"
          printf '%s\n' "$event"
          printf '%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$event" >> "$STATE/ops/watchdog.log"
          candidates=$((candidates + 1))
        fi
      fi
    fi
  done < <(awk '
    /^## Worker 登记/ { active=1; next }
    active && /^## / { exit }
    active && /^\|/ { print }
  ' "$BOARD")
  printf 'AIW_WATCHDOG_SUMMARY candidates=%s doctor_rc=%s\n' "$candidates" "$doctor_rc"
  [ "$candidates" -eq 0 ] && [ "$doctor_rc" -eq 0 ]
}

if [ "$WATCH" = '0' ]; then
  run_once
else
  while true; do
    run_once || true
    sleep "$INTERVAL"
  done
fi
