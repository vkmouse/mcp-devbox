#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2034  # 變數給 source 它的腳本用
# 共用路徑與函式，只給其他腳本 source。

SCRIPTS_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
BASE="$(dirname "$(dirname "$SCRIPTS_DIR")")"    # repo 根目錄，所有執行期檔案都在底下
case "$BASE" in
  *[[:space:]]*) printf '  [FAIL] 路徑不能有空白（.env 是用 shell 載入的）：%s\n' "$BASE" >&2; exit 1 ;;
esac

ADAPTER_REPO_URL="${ADAPTER_REPO_URL:-https://github.com/vkmouse/mcp-adapter.git}"
WBM_REPO_URL="${WBM_REPO_URL:-https://github.com/vkmouse/webview-browser-mcp.git}"

ENV_FILE="$BASE/config/.env"
ENV_EXAMPLE="$BASE/config/.env.example"
ADAPTER_JSON="$BASE/config/adapter.json"
DATA_DIR="$BASE/data/browser-data"
LOG_DIR="$BASE/logs"
BIN_DIR="$BASE/bin"
ADAPTER_BIN="$BIN_DIR/mcp-adapter"
WBM_BIN="$BIN_DIR/webview-browser-mcp"
ADAPTER_DIR="$BASE/app/mcp-adapter"
WBM_DIR="$BASE/app/webview-browser-mcp"
WBM_PROC_RE='(/bin|/release)/webview-browser-mcp'
CLAUDE_CLI="$HOME/.local/bin/claude"

# .env 是用 shell 載入的，空白、引號、$ 會把它弄壞
SAFE_VALUE_RE='^[A-Za-z0-9._~@%+=:,/-]+$'

say()  { printf '==> %s\n' "$*"; }
ok()   { printf '  [OK]   %s\n' "$*"; }
warn() { printf '  [注意] %s\n' "$*"; }
fail() { printf '  [FAIL] %s\n' "$*" >&2; }
die()  { fail "$*"; exit 1; }
usage() { sed -n '2,/^set /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

env_get() { grep -E "^$1=" "$ENV_FILE" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"'; }
env_port() { local p; p=$(env_get MCP_PORT); echo "${p:-8000}"; }

set_env_var() {
  local tmp="$ENV_FILE.tmp"
  ( umask 077
    awk -v k="$1" -v v="$2" 'index($0, k "=") == 1 { if (!done) print k "=" v; done = 1; next } { print }
      END { if (!done) print k "=" v }' "$ENV_FILE" > "$tmp" ) && mv -f "$tmp" "$ENV_FILE"
}

# 環境變數（Codespaces secrets）蓋過 .env：改了 secret 之後重啟就生效
sync_env() {
  local k v
  [ -f "$ENV_FILE" ] || return 0
  for k in MCP_AUTH_TOKEN TUNNEL_TOKEN ANTHROPIC_API_KEY; do
    v="${!k:-}"
    [ -n "$v" ] && [ "$v" != "$(env_get "$k")" ] || continue
    if [[ "$v" =~ $SAFE_VALUE_RE ]]; then set_env_var "$k" "$v" && ok "$k 取自環境變數"
    else warn "環境變數 $k 含空白、引號或 \$ 等字元，沒有寫入"; fi
  done
}

# shellcheck disable=SC1090
load_env() { set -a; . "$ENV_FILE"; set +a; }

read_logs() { cat "$LOG_DIR/$1.log" "$LOG_DIR/$1.err.log" 2> /dev/null; }
port_owner_pid() { ss -H -ltnp "sport = :$1" 2>/dev/null | grep -o 'pid=[0-9]*' | head -1 | cut -d= -f2; }
exe_name() { basename "$(readlink "/proc/$1/exe" 2>/dev/null)" 2>/dev/null | sed 's/ (deleted)$//'; }

# 在 adapter 帶起來的行程裡重啟或下線，會把自己的連線殺掉
in_remote_session() {
  local pid=$$ cmd
  while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
    cmd=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true)
    case "$cmd" in
      *"claude mcp serve"*|*/mcp-adapter*|*/mcp-hub*) return 0 ;;
    esac
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  done
  return 1
}

# 逐一對後端送 tools/list。adapter 是第一次請求才啟動後端，只看 healthz 不知道後端能不能用。
probe_backends() {
  local port="$1" token="$2" name body rc=0
  local meta='"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"status","version":"1"}}'
  for name in $(python3 -c 'import json,sys; print(*json.load(open(sys.argv[1]))["servers"])' "$ADAPTER_JSON"); do
    body=$(curl -s -m 60 -X POST "http://127.0.0.1:$port/mcp/$name" \
      -H @<(printf 'Authorization: Bearer %s\n' "$token") \
      -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
      -H 'MCP-Protocol-Version: 2026-07-28' -H 'Mcp-Method: tools/list' \
      -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{$meta}}")
    if [[ "$body" == *'"tools":['* ]]; then ok "後端 $name 可用"
    else fail "後端 $name 沒有回應工具清單：${body:0:150}"; rc=1; fi
  done
  return "$rc"
}

ensure_desktop() {
  export DISPLAY=:1
  if ! pgrep -x Xvfb > /dev/null; then
    rm -f /tmp/.X1-lock /tmp/.X11-unix/X1
    nohup setsid Xvfb :1 -screen 0 1280x800x24 > /dev/null 2>&1 &
    sleep 1
  fi
  pgrep -x fluxbox > /dev/null || { nohup setsid fluxbox > /dev/null 2>&1 & sleep 1; }
  pgrep -x x11vnc  > /dev/null || { nohup setsid x11vnc -display :1 -localhost -forever -nopw -shared -rfbport 5900 > /dev/null 2>&1 & sleep 1; }
  pgrep -f "websockify.*6080" > /dev/null || { nohup setsid websockify --web /usr/share/novnc 6080 localhost:5900 > /dev/null 2>&1 & sleep 1; }
  xdpyinfo -display :1 > /dev/null 2>&1 || die "虛擬桌面 :1 連不上（Xvfb 沒有起來）"
  ok "虛擬桌面可用（noVNC：6080 port，網址加 /vnc.html）"
}

stop_services() {
  local port="$1" pid
  pid=$(port_owner_pid "$port")
  if [ -n "$pid" ]; then
    echo "    停止佔用 $port 埠的行程（PID $pid：$(exe_name "$pid")）"
    kill -TERM "$pid" 2>/dev/null || true
    for _ in $(seq 1 15); do [ -z "$(port_owner_pid "$port")" ] && break; sleep 1; done
    if [ -n "$(port_owner_pid "$port")" ]; then kill -KILL "$pid" 2>/dev/null || true; sleep 1; fi
  fi
  pkill -x mcp-adapter || true
  pkill -f "$WBM_PROC_RE" || true    # 殘留的瀏覽器行程會佔著登入資料夾
  pkill -f "cloudflared tunnel run" || true
  sleep 1
  [ -z "$(port_owner_pid "$port")" ]
}
