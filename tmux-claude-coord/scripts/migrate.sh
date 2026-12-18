#!/usr/bin/env bash
# tmux-claude-coord · 旧 handoff → schema 1；默认预览，--apply 才写入并保留逐文件备份。
set -euo pipefail

usage() {
  printf '用法：migrate.sh --project DIR [--apply]\n' >&2
  exit 2
}

fail() {
  printf 'tmux-claude-coord migrate: %s\n' "$1" >&2
  exit 1
}

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=lib.sh
. "$SKILL_DIR/scripts/lib.sh"

PROJECT_INPUT=''
APPLY=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project) [ "$#" -ge 2 ] || usage; PROJECT_INPUT="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    *) usage ;;
  esac
done
[ -n "$PROJECT_INPUT" ] || usage
PROJECT="$(cd "$PROJECT_INPUT" 2>/dev/null && pwd -P)" || fail "项目目录不存在：$PROJECT_INPUT"
STATE="$PROJECT/.aiw"
META="$STATE/workspace.md"
HANDOFFS="$STATE/handoffs"
[ -f "$META" ] || fail 'workspace.md 不存在。'
[ -d "$HANDOFFS" ] || fail 'handoffs/ 不存在。'
grep -Fqx -- "- 项目根目录：$PROJECT" "$META" || fail 'workspace.md 与项目不匹配。'
SESSION="$(aiw_meta_value 'tmux 工作区' "$META")"
[ -n "$SESSION" ] || SESSION='aiw'
aiw_load_coord_identity "$META"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/aiw-migrate.XXXXXX")" || fail '无法创建临时目录。'
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

build_handoff() { # <源> <临时目标> <worker 名>
  local src="$1" out="$2" worker="$3"
  local ready generation attempt begins headings rc=0
  ready="$(sed -n 's/^AIW_READY: //p' "$src" | head -n 1)"
  generation='unknown'
  [ "$worker" != 'coord' ] || generation="$COORD_GEN"
  attempt="$ready"
  case "$attempt" in ''|none) attempt='legacy-unknown' ;; esac

  {
    grep -q '^AIW_STATUS: ' "$src" || printf 'AIW_STATUS: unknown\n'
    grep -q '^AIW_READY: ' "$src" || printf 'AIW_READY: none\n'
    grep -q '^AIW_COORD_GENERATION: ' "$src" || printf 'AIW_COORD_GENERATION: %s\n' "$generation"
    grep -q '^AIW_TASK_ID: ' "$src" || printf 'AIW_TASK_ID: %s\n' "$worker"
    grep -q '^AIW_ATTEMPT_ID: ' "$src" || printf 'AIW_ATTEMPT_ID: %s\n' "$attempt"
    cat "$src"
  } > "$out"

  aiw_handoff_next "$src" >/dev/null || rc=$?
  [ "$rc" = '0' ] || return "$rc"
  begins="$(grep -c '^AIW_NEXT_BEGIN[[:space:]]*$' "$src" || true)"
  [ "$begins" = '0' ] || return 0
  headings="$(grep -c '^#\{2,6\}[[:space:]]*下一步' "$src" || true)"

  # 重新从源文件生成，这次同时插入缺失头部并包住唯一旧式下一步。
  {
    grep -q '^AIW_STATUS: ' "$src" || printf 'AIW_STATUS: unknown\n'
    grep -q '^AIW_READY: ' "$src" || printf 'AIW_READY: none\n'
    grep -q '^AIW_COORD_GENERATION: ' "$src" || printf 'AIW_COORD_GENERATION: %s\n' "$generation"
    grep -q '^AIW_TASK_ID: ' "$src" || printf 'AIW_TASK_ID: %s\n' "$worker"
    grep -q '^AIW_ATTEMPT_ID: ' "$src" || printf 'AIW_ATTEMPT_ID: %s\n' "$attempt"
    if [ "$headings" = '1' ]; then
      awk '
        !done && /^#{2,6}[[:space:]]*下一步/ {
          print; print "AIW_NEXT_BEGIN"; active=1; next
        }
        active && /^#{2,6}[[:space:]]/ {
          print "AIW_NEXT_END"; print ""; active=0; done=1
        }
        { print }
        END { if (active) print "AIW_NEXT_END" }
      ' "$src"
    else
      cat "$src"
      printf '\n## 下一步\n\nAIW_NEXT_BEGIN\n按 board.md 与 handoff 恢复上下文，等待用户交代下一步。\nAIW_NEXT_END\n'
    fi
  } > "$out"
}

CHANGED=0
FOUND=0
for src in "$HANDOFFS"/*.md; do
  [ -f "$src" ] || continue
  FOUND=$((FOUND + 1))
  base="$(basename "$src")"
  worker="${base%.md}"
  out="$TMP/$base"
  build_handoff "$src" "$out" "$worker" || fail "无法安全迁移 $src；整批未写入。"
  if cmp -s "$src" "$out"; then
    rm "$out"
    continue
  fi
  CHANGED=$((CHANGED + 1))
  printf '▸ %s\n' "$base"
  diff -u "$src" "$out" || rc=$?
  [ "${rc:-0}" -le 1 ] || fail "diff 失败：$src"
  unset rc
done
[ "$FOUND" -gt 0 ] || fail '没有可迁移的 handoff。'

if [ "$APPLY" = '0' ]; then
  printf 'AIW_MIGRATE_PREVIEW: %s 个文件待迁移；未写入。应用请加 --apply。\n' "$CHANGED"
  exit 0
fi

# 写入前先排除所有备份冲突，避免半路才发现某个文件无法安全备份。
for src in "$HANDOFFS"/*.md; do
  [ -f "$src" ] || continue
  base="$(basename "$src")"
  out="$TMP/$base"
  [ -f "$out" ] || continue
  [ ! -e "$src.pre-schema1.bak" ] || fail "备份已存在：$src.pre-schema1.bak；整批未写入。"
done

for src in "$HANDOFFS"/*.md; do
  [ -f "$src" ] || continue
  base="$(basename "$src")"
  out="$TMP/$base"
  [ -f "$out" ] || continue
  cp -p "$src" "$src.pre-schema1.bak"
  staged="$src.schema1.tmp.$$"
  cp "$out" "$staged"
  mv "$staged" "$src"
  printf '已迁移 %s；备份 %s\n' "$src" "$src.pre-schema1.bak"
done
printf 'AIW_MIGRATE_APPLIED: %s 个文件。\n' "$CHANGED"
