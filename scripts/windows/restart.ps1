# 啟動或重啟 mcp-adapter 與 Cloudflare Tunnel。改了 config\ 底下的檔案、重開機後用這個。
#
# 要在你登入後的桌面開 PowerShell 執行（瀏覽器要開得出視窗），不能當服務或排程工作。
#   powershell -ExecutionPolicy Bypass -File scripts\windows\restart.ps1

. (Join-Path $PSScriptRoot 'lib.ps1')

if (Test-InRemoteSession) { Die '目前在 connector 的行程底下，重啟會中斷自己。請在自己的 PowerShell 執行。' }
if (-not (Test-Path -LiteralPath $EnvFile)) { Die "找不到 $EnvFile，請先執行 $ScriptsDir\init.ps1" }
Sync-Env
foreach ($f in $AdapterBin, $WbmBin, $WbmLoader, $AdapterJson) {
    if (-not (Test-Path -LiteralPath $f)) { Die "找不到 $f，請先執行 $ScriptsDir\init.ps1" }
}
$Cloudflared = Find-Exe 'cloudflared'
if (-not $Cloudflared) { Die "找不到 cloudflared，請先執行 $ScriptsDir\init.ps1" }
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

Import-DotEnv
if (-not $env:TUNNEL_TOKEN) { Die 'TUNNEL_TOKEN 還沒填' }
if (-not $env:MCP_AUTH_TOKEN -or $env:MCP_AUTH_TOKEN.Length -lt 24) { Die 'MCP_AUTH_TOKEN 沒填或少於 24 字元' }
$Port = Get-EnvPort
$env:MCP_PORT = "$Port"
$env:MCP_ADAPTER_CONFIG = $AdapterJson

Say '停止舊的行程'
if (-not (Stop-Services $Port)) { Die "$Port 埠還是被佔用" }

Say '啟動 mcp-adapter'
# tunnel token 只給 cloudflared，不讓後端工具繼承
$tunnelToken = $env:TUNNEL_TOKEN
Remove-Item Env:TUNNEL_TOKEN
$proc = Start-Process -FilePath $AdapterBin -ArgumentList 'http' -WorkingDirectory $Base -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput (Join-Path $LogDir 'server.log') -RedirectStandardError (Join-Path $LogDir 'server.err.log')

Say '啟動 Cloudflare Tunnel'
$env:TUNNEL_TOKEN = $tunnelToken
$tunnel = Start-Process -FilePath $Cloudflared -ArgumentList 'tunnel', 'run' -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput (Join-Path $LogDir 'tunnel.log') -RedirectStandardError (Join-Path $LogDir 'tunnel.err.log')

Say '檢查'
$healthy = $false
for ($i = 0; $i -lt 30 -and -not $proc.HasExited; $i++) {
    try { $healthy = ((Invoke-WebRequest -Uri "http://127.0.0.1:$Port/healthz" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200) } catch { }
    if ($healthy) { break }
    Start-Sleep -Seconds 1
}
$good = $healthy -and (Get-ProcName (Get-PortOwnerPid $Port)) -eq 'mcp-adapter'
if ($good) { Ok "mcp-adapter 上線（埠 $Port）"; $good = Test-Backends $Port $env:MCP_AUTH_TOKEN }
else { Fail "mcp-adapter 沒有起來，看 $LogDir\server.err.log" }
Start-Sleep -Seconds 1
if (-not $tunnel.HasExited) { Ok 'tunnel 執行中' } else { Fail "tunnel 沒有起來，看 $LogDir\tunnel.err.log"; $good = $false }
if ($good) { exit 0 } else { exit 1 }
