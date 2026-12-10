# 停掉 mcp-adapter（連同後端）與 Cloudflare Tunnel。請在自己的 PowerShell 執行。
#
#   powershell -ExecutionPolicy Bypass -File scripts\windows\stop.ps1

. (Join-Path $PSScriptRoot 'lib.ps1')

if (Test-InRemoteSession) { Die '目前在 connector 的行程底下，下線會中斷自己。請在自己的 PowerShell 執行。' }
$Port = Get-EnvPort
if (-not (Stop-Services $Port)) { Die "$Port 埠還是被佔用" }
Ok '已停止'
