#!/usr/bin/env bash
# 停掉 mcp-adapter（連同後端）與 Cloudflare Tunnel。
#
# 用法（請在自己的終端機執行）：
#   bash scripts/linux/stop.sh
#   bash scripts/linux/stop.sh --desktop   虛擬桌面也一起關

set -uo pipefail
# shellcheck source=scripts/linux/lib.sh
. "$(dirname "$(readlink -f "$0")")/lib.sh"

DESKTOP=0
case "${1:-}" in
  "") ;;
  --desktop) DESKTOP=1 ;;
  -h|--help) usage; exit 0 ;;
  *) die "不認得的參數：$1" ;;
esac

in_remote_session && die "目前在 connector 的行程底下，下線會中斷自己。請在自己的終端機執行。"

stop_services "$(env_port)" || die "$(env_port) 埠還是被佔用"
if [ "$DESKTOP" = 1 ]; then
  pkill -f "websockify.*6080" || true
  pkill -x x11vnc || true
  pkill -x fluxbox || true
  pkill -x Xvfb || true
fi
ok "已停止"
