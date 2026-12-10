# mcp-devbox

架起 [mcp-adapter](https://github.com/vkmouse/mcp-adapter)、
[webview-browser-mcp](https://github.com/vkmouse/webview-browser-mcp) 與 Cloudflare Tunnel，
讓 [mcp-gateway](https://github.com/vkmouse/mcp-gateway) 操作這台機器上的 Claude Code 和瀏覽器。
支援 GitHub Codespaces / Linux 與 Windows。

## 事前準備

- Cloudflare Tunnel，ingress 指向 `http://localhost:8000`，取得它的 token
- 自己決定一個至少 24 字元的 `MCP_AUTH_TOKEN`（`openssl rand -hex 16`）

## Codespaces

1. 到 GitHub **Settings → Codespaces → Secrets** 新增 `MCP_AUTH_TOKEN`、`TUNNEL_TOKEN`，
   Repository access 選這個 repo。
2. 從這個 repo 建立 Codespace。安裝、編譯、啟動會自動完成，第一次要等幾分鐘。
3. 開終端機：

   ```bash
   ~/.local/bin/claude                 # 登入 Claude Code
   bash scripts/linux/gh-auth.sh       # 要推其他 repo 才需要
   bash scripts/linux/status.sh
   ```

之後每次啟動 Codespace，服務會自動起來。

沒設 secrets 的話，在終端機執行 `bash scripts/linux/init.sh` 輸入，再執行 `restart.sh`。

## Linux

需要 Ubuntu 22.04 以上、`sudo`、Node.js。

```bash
git clone https://github.com/vkmouse/mcp-devbox.git && cd mcp-devbox
bash scripts/linux/init.sh
~/.local/bin/claude
bash scripts/linux/restart.sh
```

## Windows

需要 `wsl`、`wslc`（編譯用）和 `winget`。要在你登入後的桌面執行。

```powershell
git clone https://github.com/vkmouse/mcp-devbox.git; cd mcp-devbox
powershell -ExecutionPolicy Bypass -File scripts\windows\init.ps1
claude
powershell -ExecutionPolicy Bypass -File scripts\windows\restart.ps1
```

## 接到 mcp-gateway

在 gateway 管理介面新增兩個後端，Token 都填 `MCP_AUTH_TOKEN`：

| 名稱 | MCP 網址 |
|---|---|
| `claude` | `https://<tunnel 網域>/mcp/claude` |
| `browser` | `https://<tunnel 網域>/mcp/browser` |

tunnel 網域固定的話只要設一次，換新的 Codespace 不用改。

## 指令

| 用途 | `scripts/linux/` | `scripts\windows\` |
|---|---|---|
| 安裝、編譯、建立設定 | `init.sh [--check] [--update]` | `init.ps1 [-Check] [-Update]` |
| 啟動、重啟 | `restart.sh` | `restart.ps1` |
| 停止 | `stop.sh [--desktop]` | `stop.ps1` |
| 狀態 | `status.sh` | `status.ps1` |

`restart` 和 `stop` 要在自己的終端機執行，透過 connector 執行會中斷自己。

## 檔案位置

全部在 repo 資料夾裡，都已排除在版控外。

| 路徑 | 內容 |
|---|---|
| `config/.env` | token。有同名環境變數時以環境變數為準 |
| `config/adapter.json` | 後端設定，改完要 `restart` |
| `app/`、`bin/` | 原始碼與執行檔 |
| `data/` | 瀏覽器登入資料 |
| `logs/` | `server(.err).log`、`tunnel(.err).log` |
| `workspace/` | Claude 的工作資料夾 |

## 注意

- 知道 `MCP_AUTH_TOKEN` 的人，能呼叫這台機器上的所有工具。
- 同一個 tunnel token 不要同時在兩台機器使用。
- Codespace 閒置會自動停止（預設 30 分鐘，最長可設 4 小時），經 connector 呼叫工具不一定算活動。停止後要自己啟動。
- Linux 看瀏覽器畫面：開 `6080` port，網址加 `/vnc.html`。這個 port 保持 Private（沒有密碼）。
