#!/usr/bin/env bash
# tmux-claude-coord · 项目规约清单（manifest）：记录接入时 coord 工作树里规约文件的哈希，
# 供 doctor 发现「规约在接入后被改过/缺失」。只管 CLAUDE.md / AGENTS.md / .42cog/ / specs/。
# 用法：manifest.sh write --project DIR --source DIR   按项目当前视图（跟随软链）重写清单
#       manifest.sh check --project DIR                校验；无清单时退出 0
set -euo pipefail

usage() {
  printf '用法：manifest.sh write --project DIR --source DIR | check --project DIR\n' >&2
  exit 2
}

fail() {
  printf 'tmux-claude-coord manifest: %s\n' "$1" >&2
  exit 2
}

MODE=''
PROJECT_INPUT=''
SOURCE_INPUT=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    write|check) [ -z "$MODE" ] || usage; MODE="$1"; shift ;;
    --project) [ "$#" -ge 2 ] || usage; PROJECT_INPUT="$2"; shift 2 ;;
    --source) [ "$#" -ge 2 ] || usage; SOURCE_INPUT="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$MODE" ] && [ -n "$PROJECT_INPUT" ] || usage
command -v shasum >/dev/null 2>&1 || fail '缺少依赖：shasum。'
PROJECT="$(cd "$PROJECT_INPUT" 2>/dev/null && pwd -P)" || fail "项目目录不存在：$PROJECT_INPUT"
MANIFEST="$PROJECT/.aiw/manifest.sha256"

spec_files() { # <source> <project>：在 source 中收集规约相对路径，只保留 project 视图里存在的
  local source="$1" project="$2" rel
  {
    for rel in CLAUDE.md AGENTS.md; do
      [ -e "$source/$rel" ] && [ -e "$project/$rel" ] && printf '%s\n' "$rel"
    done
    for rel in .42cog specs; do
      [ -d "$source/$rel" ] || continue
      (cd "$source" && find "$rel" -type f -o -type l | sort) | while IFS= read -r f; do
        [ -e "$project/$f" ] && printf '%s\n' "$f"
      done
    done
  } | sort -u
}

case "$MODE" in
  write)
    [ -n "$SOURCE_INPUT" ] || usage
    SOURCE="$(cd "$SOURCE_INPUT" 2>/dev/null && pwd -P)" || fail "来源目录不存在：$SOURCE_INPUT"
    mkdir -p "$PROJECT/.aiw"
    tmp="$MANIFEST.tmp.$$"
    : > "$tmp"
    count=0
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      hash="$(shasum -a 256 "$PROJECT/$rel" | awk '{print $1}')"
      printf '%s  %s\n' "$hash" "$rel" >> "$tmp"
      count=$((count + 1))
    done <<EOF
$(spec_files "$SOURCE" "$PROJECT")
EOF
    mv "$tmp" "$MANIFEST"
    printf 'manifest 已写入 %s（%s 条）\n' "$MANIFEST" "$count"
    ;;
  check)
    [ -f "$MANIFEST" ] || { printf '无 manifest，跳过规约校验\n'; exit 0; }
    [ -s "$MANIFEST" ] || { printf 'manifest 为空，跳过规约校验\n'; exit 0; }
    (cd "$PROJECT" && shasum -a 256 -c ".aiw/manifest.sha256")
    ;;
esac
