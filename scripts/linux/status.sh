#!/usr/bin/env bash
# 狀態總覽。不會啟動、停止或修改任何東西。全部正常回傳 0。
#
# 用法：
#   bash scripts/linux/status.sh

set -uo pipefail
# shellcheck source=scripts/linux/lib.sh
. "$(dirname "$(readlink -f "$0")")/lib.sh"

case "${1:-}" in -h|--help) usage; exit 0 ;; esac

PORT=$(env_port)
BAD=0
bad() { fail "$*"; BAD=1; }

say "執行檔與設定"
for f in "$ADAPTER_BIN" "$WBM_BIN" "$ADAPTER_JSON" "$ENV_FILE"; do
  if [ -f "$f" ]; then ok "${f#"$BASE"/}"; else bad "找不到 ${f#"$BASE"/}"; fi
done
token=$(env_get MCP_AUTH_TOKEN)
if [ "${#token}" -ge 24 ]; then ok "MCP_AUTH_TOKEN 已設定（${#token} 字元）"; else bad "MCP_AUTH_TOKEN 沒設定或太短"; fi

say "mcp-adapter（埠 $PORT）"
owner=$(port_owner_pid "$PORT")
if [ -z "$owner" ]; then bad "沒有在跑"
elif [ "$(exe_name "$owner")" != "mcp-adapter" ]; then bad "$PORT 埠被 $(exe_name "$owner")（PID $owner）佔著"
else
  ok "PID $owner，已執行 $(ps -o etime= -p "$owner" | tr -d ' ')"
  probe_backends "$PORT" "$token" || BAD=1
fi

say "Cloudflare Tunnel"
if ! pgrep -f "cloudflared tunnel run" > /dev/null; then bad "沒有在跑，看 $LOG_DIR/tunnel.err.log"
else
  n=$(read_logs tunnel | grep -c 'Registered tunnel connection' || true)
  if [ "${n:-0}" -ge 1 ]; then ok "已註冊 $n 條連線"; else bad "還沒註冊成功，看 $LOG_DIR/tunnel.err.log"; fi
fi

say "虛擬桌面"
if xdpyinfo -display :1 > /dev/null 2>&1 && pgrep -f "websockify.*6080" > /dev/null; then ok "DISPLAY=:1 與 noVNC 可用"
else bad "沒有在跑（bash $SCRIPTS_DIR/start-desktop.sh）"
fi

echo
if [ "$BAD" -eq 0 ]; then say "全部正常"; else say "有項目不正常"; fi
exit "$BAD"
