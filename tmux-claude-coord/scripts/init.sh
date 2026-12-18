#!/usr/bin/env bash
# 唯一入口。无参数只查看全局看板，不接管当前目录。
set -eu
[ "$#" -gt 0 ] || set -- status
exec python3 "$(dirname "$0")/global.py" "$@"
