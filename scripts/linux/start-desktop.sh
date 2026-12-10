#!/usr/bin/env bash
# 只啟動虛擬桌面（restart.sh 本來就會做）。
#
# 用法：
#   bash scripts/linux/start-desktop.sh

set -uo pipefail
# shellcheck source=scripts/linux/lib.sh
. "$(dirname "$(readlink -f "$0")")/lib.sh"

case "${1:-}" in -h|--help) usage; exit 0 ;; esac

ensure_desktop
