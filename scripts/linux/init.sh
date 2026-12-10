#!/usr/bin/env bash
# 安裝依賴、clone 並編譯、建立設定檔。可以重複執行，已經有的會跳過。
#
# 用法：
#   bash scripts/linux/init.sh            安裝缺的、編譯、建立設定檔
#   bash scripts/linux/init.sh --check    只檢查缺什麼，不改任何東西
#   bash scripts/linux/init.sh --update   git pull 兩個原始碼並重新編譯
#
# 需要 sudo、Node.js、Ubuntu 22.04 以上。

set -uo pipefail
# shellcheck source=scripts/linux/lib.sh
. "$(dirname "$(readlink -f "$0")")/lib.sh"

CHECK=0; UPDATE=0
case "${1:-}" in
  "") ;;
  --check) CHECK=1 ;;
  --update) UPDATE=1 ;;
  -h|--help) usage; exit 0 ;;
  *) die "不認得的參數：$1（用 --help 看用法）" ;;
esac

PROBLEMS=0
miss() { printf '  [缺少] %s\n' "$*"; PROBLEMS=$((PROBLEMS + 1)); }
bad()  { fail "$*"; PROBLEMS=$((PROBLEMS + 1)); }

APT_PKGS=(
  build-essential pkg-config libssl-dev
  libwebkit2gtk-4.1-dev libgtk-3-dev libsoup-3.0-dev
  libxdo-dev libayatana-appindicator3-dev librsvg2-dev
  xvfb x11vnc fluxbox novnc websockify x11-utils
  git curl python3 iproute2 procps
)

step_apt() {
  say "1/8 系統套件"
  local missing=() p
  for p in "${APT_PKGS[@]}"; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || missing+=("$p")
  done
  if [ "${#missing[@]}" -eq 0 ]; then ok "全部已安裝"; return; fi
  if [ "$CHECK" = 1 ]; then miss "缺少套件：${missing[*]}"; return; fi
  sudo apt-get update && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}" \
    && ok "已安裝" || bad "apt-get 安裝失敗"
}

load_cargo() {
  # shellcheck disable=SC1091
  if [ -f "$HOME/.cargo/env" ]; then . "$HOME/.cargo/env"; fi
}

step_tools() {
  say "2/8 Rust、Node.js"
  load_cargo
  if command -v cargo > /dev/null 2>&1; then ok "$(cargo --version)"
  elif [ "$CHECK" = 1 ]; then miss "Rust 還沒安裝"
  else
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal && load_cargo \
      && ok "Rust 已安裝" || bad "Rust 安裝失敗"
  fi
  if command -v npm > /dev/null 2>&1; then ok "node $(node -v)"
  else bad "找不到 npm，請先安裝 Node.js 再重跑"; fi
}

step_claude() {
  say "3/8 Claude Code"
  if [ -x "$CLAUDE_CLI" ]; then ok "$("$CLAUDE_CLI" --version 2>/dev/null | head -1)"
  elif [ "$CHECK" = 1 ]; then miss "Claude Code 還沒安裝"
  else curl -fsSL https://claude.ai/install.sh | bash && ok "已安裝" || bad "Claude Code 安裝失敗"
  fi
}

step_cloudflared() {
  say "4/8 cloudflared"
  if command -v cloudflared > /dev/null 2>&1; then ok "$(cloudflared --version 2>&1 | head -1)"; return; fi
  if [ "$CHECK" = 1 ]; then miss "cloudflared 還沒安裝"; return; fi
  local deb="$BASE/downloads/cloudflared.deb"
  mkdir -p "$BASE/downloads"
  curl -fL -o "$deb" "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$(dpkg --print-architecture).deb" \
    && sudo dpkg -i "$deb" && ok "已安裝" || bad "cloudflared 安裝失敗"
}

write_adapter_json() {
  CLAUDE_CMD="$CLAUDE_CLI" WORKDIR="$BASE/workspace" BROWSER_CMD="$WBM_BIN" DATA="$DATA_DIR" OUT="$ADAPTER_JSON" python3 - <<'PY'
import json, os
env = os.environ
servers = {
    "claude": {"command": env["CLAUDE_CMD"], "args": ["mcp", "serve"], "cwd": env["WORKDIR"]},
    "browser": {
        "command": env["BROWSER_CMD"],
        "args": ["--vision"],
        "env": {"DISPLAY": ":1", "WEBVIEW_BROWSER_DATA_DIR": env["DATA"]},
        # 瀏覽器被回收就會掉登入中的頁面
        "idle_secs": 0,
    },
}
with open(env["OUT"], "w", encoding="utf-8") as f:
    json.dump({"servers": servers}, f, indent=2)
    f.write("\n")
PY
}

step_files() {
  say "5/8 原始碼與設定檔"
  [ "$CHECK" = 1 ] || mkdir -p "$BIN_DIR" "$DATA_DIR" "$LOG_DIR" "$BASE/app" "$BASE/workspace"
  local dir url
  for dir in "$ADAPTER_DIR" "$WBM_DIR"; do
    url="$WBM_REPO_URL"; [ "$dir" = "$ADAPTER_DIR" ] && url="$ADAPTER_REPO_URL"
    if [ -f "$dir/Cargo.toml" ]; then
      if [ "$UPDATE" = 1 ]; then git -C "$dir" pull --ff-only || bad "git pull 失敗：$dir"; fi
      ok "原始碼：app/$(basename "$dir")"
    elif [ "$CHECK" = 1 ]; then miss "還沒 clone $url"
    else git clone "$url" "$dir" && ok "已 clone $url" || bad "clone 失敗：$url"
    fi
  done

  if [ -f "$ENV_FILE" ]; then ok "config/.env 存在"
  elif [ "$CHECK" = 1 ]; then miss "config/.env 不存在"
  else install -m 600 "$ENV_EXAMPLE" "$ENV_FILE" && ok "已建立 config/.env" || bad "無法建立 config/.env"
  fi

  if [ -f "$ADAPTER_JSON" ]; then ok "config/adapter.json 存在"
  elif [ "$CHECK" = 1 ]; then miss "config/adapter.json 不存在"
  else write_adapter_json && ok "已建立 config/adapter.json（claude、browser）" || bad "無法建立 config/adapter.json"
  fi
}

# 參數：名稱、bin 目標、編譯產物、原始碼資料夾
build_one() {
  local name="$1" dest="$2" built="$3" src="$4"
  if [ -x "$dest" ] && [ "$UPDATE" = 0 ]; then ok "$name 已在 bin/"; return; fi
  if [ "$CHECK" = 1 ]; then miss "$name 還沒編譯"; return; fi
  [ -f "$src/Cargo.toml" ] || { bad "沒有 $name 原始碼"; return; }
  if [ -d "$src/browser-ui" ]; then    # cargo 編譯時會內嵌 browser-ui/dist
    (cd "$src/browser-ui" && npm install && npm run build) || { bad "browser-ui 編譯失敗"; return; }
  fi
  echo "    cargo build --release（$name，第一次要幾分鐘）"
  (cd "$src" && cargo build --release) || { bad "$name 編譯失敗"; return; }
  # 先複製再改名，執行中的舊行程不受影響
  cp -f "$built" "$dest.new" && mv -f "$dest.new" "$dest" && ok "$name → bin/" || bad "複製 $name 失敗"
}

step_build() {
  say "6/8 編譯"
  build_one mcp-adapter "$ADAPTER_BIN" "$ADAPTER_DIR/target/release/mcp-adapter" "$ADAPTER_DIR"
  build_one webview-browser-mcp "$WBM_BIN" "$WBM_DIR/target/release/webview-browser-mcp" "$WBM_DIR"
}

ask_values() {
  local token
  if [ -z "$(env_get MCP_AUTH_TOKEN)" ]; then
    while :; do
      read -r -s -p "    MCP_AUTH_TOKEN（至少 24 字元；留空＝自動產生）: " token; echo
      [ -z "$token" ] && break
      [ "${#token}" -ge 24 ] && [[ "$token" =~ $SAFE_VALUE_RE ]] && break
      warn "至少 24 字元，只能用英數字與 . _ ~ @ % + = : , / -"
    done
    if [ -z "$token" ]; then
      token=$(python3 -c 'import secrets; print(secrets.token_hex(16))')
      ok "已產生 MCP_AUTH_TOKEN：$token（gateway 要填同一個值）"
    fi
    set_env_var MCP_AUTH_TOKEN "$token"
  fi
  if [ -z "$(env_get TUNNEL_TOKEN)" ]; then
    while :; do
      read -r -s -p "    TUNNEL_TOKEN（留空＝先跳過）: " token; echo
      token="${token##*[[:space:]]}"    # 貼整行 cloudflared 指令時取最後一段
      [ -z "$token" ] || [[ "$token" =~ $SAFE_VALUE_RE ]] && break
      warn "token 含有不認得的字元，請再貼一次"
    done
    if [ -n "$token" ]; then set_env_var TUNNEL_TOKEN "$token"; fi
  fi
}

step_values() {
  say "7/8 token"
  if [ "$CHECK" = 1 ]; then
    [ -n "$(env_get MCP_AUTH_TOKEN)" ] && [ -n "$(env_get TUNNEL_TOKEN)" ] || warn "token 還沒填齊"
    return
  fi
  [ -f "$ENV_FILE" ] || return
  sync_env
  if [ -n "$(env_get MCP_AUTH_TOKEN)" ] && [ -n "$(env_get TUNNEL_TOKEN)" ]; then ok "已填齊"
  elif [ -t 0 ]; then ask_values
  else warn "不是互動式終端機，沒有詢問。在終端機再跑一次 init.sh，或編輯 $ENV_FILE"
  fi
}

step_desktop() {
  say "8/8 虛擬桌面"
  if [ "$CHECK" != 1 ]; then ensure_desktop
  elif xdpyinfo -display :1 > /dev/null 2>&1; then ok "運作中"
  else warn "目前沒有在跑（restart.sh 會啟動）"
  fi
}

step_apt
step_tools
step_claude
step_cloudflared
step_files
step_build
step_values
step_desktop

echo
if [ "$PROBLEMS" -eq 0 ]; then
  say "完成。啟動服務：bash $SCRIPTS_DIR/restart.sh"
else
  say "有 $PROBLEMS 項沒完成，處理上面的訊息後重跑"
  exit 1
fi
