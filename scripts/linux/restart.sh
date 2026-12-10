#!/usr/bin/env bash
# 啟動或重啟 mcp-adapter 與 Cloudflare Tunnel。改了 config/ 底下的檔案、Codespace 重開後都用這個。
#
# 用法（請在自己的終端機執行，透過 connector 執行會中斷自己的連線）：
#   bash scripts/linux/restart.sh
#   bash scripts/linux/restart.sh --if-configured   token 沒填齊時直接結束（給 devcontainer 用）

set -uo pipefail
# shellcheck source=scripts/linux/lib.sh
. "$(dirname "$(readlink -f "$0")")/lib.sh"

OPTIONAL=0
case "${1:-}" in
  "") ;;
  --if-configured) OPTIONAL=1 ;;
  -h|--help) usage; exit 0 ;;
  *) die "不認得的參數：$1" ;;
esac

in_remote_session && die "目前在 connector 的行程底下，重啟會中斷自己。請在自己的終端機執行。"

[ -f "$ENV_FILE" ] || die "找不到 $ENV_FILE，請先執行 bash $SCRIPTS_DIR/init.sh"
sync_env
token=$(env_get MCP_AUTH_TOKEN)
if [ -z "$token" ] || [ -z "$(env_get TUNNEL_TOKEN)" ]; then
  msg="MCP_AUTH_TOKEN 或 TUNNEL_TOKEN 還沒填，執行 bash $SCRIPTS_DIR/init.sh 補上"
  [ "$OPTIONAL" = 1 ] && { warn "$msg"; exit 0; }
  die "$msg"
fi
# 停掉舊服務之前先檢查完
[ "${#token}" -ge 24 ] || die "MCP_AUTH_TOKEN 少於 24 字元"
[ -x "$ADAPTER_BIN" ] && [ -x "$WBM_BIN" ] || die "bin/ 缺執行檔，請先執行 bash $SCRIPTS_DIR/init.sh"
[ -f "$ADAPTER_JSON" ] || die "找不到 $ADAPTER_JSON，請先執行 bash $SCRIPTS_DIR/init.sh"
mkdir -p "$LOG_DIR"
load_env
export MCP_PORT="${MCP_PORT:-8000}"

say "虛擬桌面"
ensure_desktop

say "停止舊的行程"
stop_services "$MCP_PORT" || die "$MCP_PORT 埠還是被佔用"

say "啟動 mcp-adapter 與 tunnel"
# tunnel token 只給 cloudflared，不讓後端工具繼承
( cd "$BASE" && MCP_ADAPTER_CONFIG="$ADAPTER_JSON" exec env -u TUNNEL_TOKEN setsid nohup "$ADAPTER_BIN" http \
    > "$LOG_DIR/server.log" 2> "$LOG_DIR/server.err.log" < /dev/null ) &
nohup setsid cloudflared tunnel run > "$LOG_DIR/tunnel.log" 2> "$LOG_DIR/tunnel.err.log" < /dev/null &

say "檢查"
for _ in $(seq 1 30); do
  curl -fsS "http://127.0.0.1:$MCP_PORT/healthz" > /dev/null 2>&1 && break
  sleep 1
done
rc=0
if [ "$(exe_name "$(port_owner_pid "$MCP_PORT")")" = "mcp-adapter" ]; then
  ok "mcp-adapter 上線（埠 $MCP_PORT）"
  probe_backends "$MCP_PORT" "$token" || rc=1
else
  fail "mcp-adapter 沒有起來，看 $LOG_DIR/server.err.log"; rc=1
fi
sleep 2
if pgrep -f "cloudflared tunnel run" > /dev/null; then ok "tunnel 執行中"
else fail "tunnel 沒有起來，看 $LOG_DIR/tunnel.err.log"; rc=1
fi
exit "$rc"
