# 共用路徑與函式，只給其他腳本 dot-source。對應 scripts/linux/lib.sh。

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$ScriptsDir = $PSScriptRoot
$Base = Split-Path -Parent (Split-Path -Parent $ScriptsDir)    # repo 根目錄，所有執行期檔案都在底下

if ($env:ADAPTER_REPO_URL) { $AdapterRepoUrl = $env:ADAPTER_REPO_URL } else { $AdapterRepoUrl = 'https://github.com/vkmouse/mcp-adapter.git' }
if ($env:WBM_REPO_URL) { $WbmRepoUrl = $env:WBM_REPO_URL } else { $WbmRepoUrl = 'https://github.com/vkmouse/webview-browser-mcp.git' }

$EnvFile = Join-Path $Base 'config\.env'
$EnvExample = Join-Path $Base 'config\.env.example'
$AdapterJson = Join-Path $Base 'config\adapter.json'
$DataDir = Join-Path $Base 'data\browser-data'
$LogDir = Join-Path $Base 'logs'
$BinDir = Join-Path $Base 'bin'
$AdapterBin = Join-Path $BinDir 'mcp-adapter.exe'
$WbmBin = Join-Path $BinDir 'webview-browser-mcp.exe'
$WbmLoader = Join-Path $BinDir 'WebView2Loader.dll'    # 要跟 exe 放在一起
$AdapterDir = Join-Path $Base 'app\mcp-adapter'
$WbmDir = Join-Path $Base 'app\webview-browser-mcp'
$TargetRel = 'target\x86_64-pc-windows-gnu\release'    # build.bat 跨編譯的輸出位置
$ClaudeCliDefault = Join-Path $env:USERPROFILE '.local\bin\claude.exe'

$SafeValueRe = '^[A-Za-z0-9._~@%+=:,/-]+$'

function Say($m)  { Write-Host "==> $m" }
function Ok($m)   { Write-Host "  [OK]   $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  [注意] $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "  [FAIL] $m" -ForegroundColor Red }
function Die($m)  { Fail $m; exit 1 }

function Find-Exe([string]$Name) {
    $c = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    return $null
}

# adapter.json 的 command 要的是 .exe，不能是 .cmd
function Resolve-ClaudeCli {
    if (Test-Path -LiteralPath $ClaudeCliDefault) { return $ClaudeCliDefault }
    $c = Find-Exe 'claude'
    if ($c -and $c.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { return $c }
    return $null
}

function Write-Utf8([string]$Path, [string[]]$Lines) {
    [System.IO.File]::WriteAllLines($Path, $Lines, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-EnvLines {
    if (-not (Test-Path -LiteralPath $EnvFile)) { return @() }
    return [System.IO.File]::ReadAllLines($EnvFile, [System.Text.Encoding]::UTF8)
}

function Get-EnvValue([string]$Key) {
    $val = ''
    foreach ($ln in (Read-EnvLines)) {
        if ($ln -match ('^' + [regex]::Escape($Key) + '=(.*)$')) { $val = $Matches[1].Trim().Trim('"') }
    }
    return $val
}

function Set-EnvVar([string]$Key, [string]$Val) {
    $done = $false
    $out = @(foreach ($ln in (Read-EnvLines)) {
        if (-not $ln.StartsWith("$Key=")) { $ln }
        elseif (-not $done) { "$Key=$Val"; $done = $true }
    })
    if (-not $done) { $out += "$Key=$Val" }
    Write-Utf8 $EnvFile $out
}

# 環境變數蓋過 .env，行為和 Linux 版一致
function Sync-Env {
    if (-not (Test-Path -LiteralPath $EnvFile)) { return }
    foreach ($k in 'MCP_AUTH_TOKEN', 'TUNNEL_TOKEN', 'ANTHROPIC_API_KEY') {
        $v = [Environment]::GetEnvironmentVariable($k, 'Process')
        if (-not $v -or $v -ceq (Get-EnvValue $k)) { continue }
        if ($v -match $SafeValueRe) { Set-EnvVar $k $v; Ok "$k 取自環境變數" }
        else { Warn "環境變數 $k 含空白或引號等字元，沒有寫入" }
    }
}

function Import-DotEnv {
    foreach ($ln in (Read-EnvLines)) {
        if ($ln -notmatch '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') { continue }
        [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2].Trim().Trim('"'), 'Process')
    }
}

function Get-EnvPort {
    $p = Get-EnvValue 'MCP_PORT'
    if ($p -match '^\d+$') { return [int]$p }
    return 8000
}

# $PID 是內建變數，這裡不能拿來當變數名
function Get-PortOwnerPid([int]$Port) {
    try {
        $c = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop | Select-Object -First 1
        if ($c) { return [int]$c.OwningProcess }
    } catch { }
    return $null
}

function Get-ProcName($ProcId) {
    try { return (Get-Process -Id $ProcId -ErrorAction Stop).ProcessName } catch { return '' }
}

function Stop-ProcessTree($ProcId) { & taskkill.exe /PID $ProcId /T /F 2>&1 | Out-Null }

function Get-TunnelProcesses {
    Get-CimInstance Win32_Process -Filter "Name='cloudflared.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*tunnel*run*' }
}

function Test-InRemoteSession {
    $cur = $PID
    for ($i = 0; $i -lt 20 -and $cur -gt 4; $i++) {
        $p = Get-CimInstance Win32_Process -Filter "ProcessId=$cur" -ErrorAction SilentlyContinue
        if (-not $p) { break }
        if ($p.Name -in 'mcp-adapter.exe', 'mcp-hub.exe' -or $p.CommandLine -like '*mcp serve*') { return $true }
        $cur = [int]$p.ParentProcessId
    }
    return $false
}

function Stop-Services([int]$Port) {
    $owner = Get-PortOwnerPid $Port
    if ($owner -and $owner -gt 4) {
        Write-Host "    停止佔用 $Port 埠的行程（PID ${owner}：$(Get-ProcName $owner)）"
        Stop-ProcessTree $owner
        for ($i = 0; $i -lt 15 -and (Get-PortOwnerPid $Port); $i++) { Start-Sleep -Seconds 1 }
    }
    foreach ($n in 'mcp-adapter', 'webview-browser-mcp') {
        Get-Process -Name $n -ErrorAction SilentlyContinue | ForEach-Object { Stop-ProcessTree $_.Id }
    }
    foreach ($t in @(Get-TunnelProcesses)) { Stop-ProcessTree $t.ProcessId }
    Start-Sleep -Seconds 1
    return (-not (Get-PortOwnerPid $Port))
}

# adapter 是第一次請求才啟動後端，只看 healthz 不知道後端能不能用
function Test-Backends([int]$Port, [string]$Token) {
    $meta = '"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"status","version":"1"}}'
    $headers = @{ Authorization = "Bearer $Token"; Accept = 'application/json, text/event-stream'; 'MCP-Protocol-Version' = '2026-07-28'; 'Mcp-Method' = 'tools/list' }
    $names = (Get-Content -LiteralPath $AdapterJson -Raw -Encoding UTF8 | ConvertFrom-Json).servers.PSObject.Properties.Name
    $all = $true
    foreach ($name in $names) {
        $body = ''
        try {
            $r = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/mcp/$name" -Method Post -Headers $headers -ContentType 'application/json' `
                -Body "{`"jsonrpc`":`"2.0`",`"id`":1,`"method`":`"tools/list`",`"params`":{$meta}}" -UseBasicParsing -TimeoutSec 60
            $body = [string]$r.Content
        } catch { $body = $_.Exception.Message }
        if ($body.Contains('"tools":[')) { Ok "後端 $name 可用" } else { Fail "後端 $name 沒有回應工具清單"; $all = $false }
    }
    return $all
}
