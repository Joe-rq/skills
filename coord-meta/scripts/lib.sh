#!/usr/bin/env bash
# coord-meta 内部共用函数。
META_HOME="${AIW_META_HOME:-$HOME/.claude/aiw/meta}"
META_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
CORE_HOME="${AIW_COORD_HOME:-$(cd "$META_DIR/../tmux-claude-coord" && pwd -P)}"
OPS_HOME="${AIW_OPS_HOME:-$(cd "$META_DIR/../coord-ops" && pwd -P)}"
PROJECTS="$META_HOME/projects.tsv"
DECISIONS="$META_HOME/decisions.tsv"
LEDGER="$META_HOME/ledger.tsv"

meta_fail() { printf 'coord-meta: %s\n' "$1" >&2; exit 1; }
meta_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
meta_init() {
  mkdir -p "$META_HOME"
  touch "$PROJECTS" "$DECISIONS" "$LEDGER"
}
meta_project() { # <输入路径>；设置 META_PROJECT / META_SESSION
  META_PROJECT="$(cd "$1" 2>/dev/null && pwd -P)" || meta_fail "项目目录不存在：$1"
  [ -f "$META_PROJECT/.aiw/workspace.md" ] || meta_fail '项目尚未初始化 workspace.md。'
  case "$META_PROJECT" in *$'\t'*|*$'\n'*|*$'\r'*) meta_fail '项目路径不能含 tab 或换行。' ;; esac
  META_SESSION="$(sed -n 's/^- tmux 工作区：//p' "$META_PROJECT/.aiw/workspace.md" | head -n 1)"
  [ -n "$META_SESSION" ] || meta_fail 'workspace.md 缺少 tmux 工作区。'
}
meta_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}
meta_safe_id() {
  case "$1" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
  [ "${#1}" -le 128 ]
}
meta_priority() { # <project> [registry-file]
  local file="${2:-$PROJECTS}"
  awk -F '\t' -v p="$1" '$1 == p { print $3; found=1; exit } END { if (!found) print 0 }' "$file"
}
