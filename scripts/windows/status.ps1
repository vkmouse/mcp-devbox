# 狀態總覽。不會啟動、停止或修改任何東西。全部正常回傳 0。
#
#   powershell -ExecutionPolicy Bypass -File scripts\windows\status.ps1

. (Join-Path $PSScriptRoot 'lib.ps1')
$script:Bad = 0
function Bad($m) { Fail $m; $script:Bad = 1 }

Say '執行檔與設定'
foreach ($f in $AdapterBin, $WbmBin, $WbmLoader, $AdapterJson, $EnvFile) {
    if (Test-Path -LiteralPath $f) { Ok $f } else { Bad "找不到 $f" }
}
$token = Get-EnvValue 'MCP_AUTH_TOKEN'
if ($token.Length -ge 24) { Ok "MCP_AUTH_TOKEN 已設定（$($token.Length) 字元）" } else { Bad 'MCP_AUTH_TOKEN 沒設定或太短' }

$Port = Get-EnvPort
Say "mcp-adapter（埠 $Port）"
$owner = Get-PortOwnerPid $Port
if (-not $owner) { Bad '沒有在跑' }
elseif ((Get-ProcName $owner) -ne 'mcp-adapter') { Bad "$Port 埠被 $(Get-ProcName $owner)（PID $owner）佔著" }
else { Ok "PID $owner"; if (-not (Test-Backends $Port $token)) { $script:Bad = 1 } }

Say 'Cloudflare Tunnel'
if (@(Get-TunnelProcesses).Count -eq 0) { Bad "沒有在跑，看 $LogDir\tunnel.err.log" }
else {
    $log = Join-Path $LogDir 'tunnel.err.log'
    $n = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'Registered tunnel connection' }).Count
    if ($n -ge 1) { Ok "已註冊 $n 條連線" } else { Bad "還沒註冊成功，看 $log" }
}

Write-Host ''
if ($script:Bad -eq 0) { Say '全部正常' } else { Say '有項目不正常' }
exit $script:Bad
