# 安裝依賴、clone 並編譯、建立設定檔。可以重複執行，已經有的會跳過。
#
# 用法（PowerShell）：
#   powershell -ExecutionPolicy Bypass -File scripts\windows\init.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\windows\init.ps1 -Check    只檢查缺什麼
#   powershell -ExecutionPolicy Bypass -File scripts\windows\init.ps1 -Update   git pull 並重新編譯（先執行 stop.ps1）
#
# 需要 wsl、wslc（編譯用）和 winget。
param([switch]$Check, [switch]$Update, [switch]$Help)

. (Join-Path $PSScriptRoot 'lib.ps1')
if ($Help) { Get-Content $PSCommandPath -Encoding UTF8 | Select-Object -First 8; exit 0 }
if ($Check -and $Update) { Die '-Check 與 -Update 不能一起用' }

$script:Problems = 0
function Miss($m) { Write-Host "  [缺少] $m" -ForegroundColor Yellow; $script:Problems++ }
function Bad($m)  { Fail $m; $script:Problems++ }

function Update-SessionPath {
    $env:Path = (@($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) | Where-Object { $_ }) -join ';'
}

function Install-Tool([string]$Exe, [string]$Id) {
    if (Find-Exe $Exe) { Ok $Exe; return }
    if ($Check) { Miss "$Exe 還沒安裝"; return }
    if (-not (Find-Exe 'winget')) { Bad "找不到 winget，請手動安裝 $Exe"; return }
    & winget install --id $Id -e --silent --accept-package-agreements --accept-source-agreements | Out-Host
    Update-SessionPath
    if (Find-Exe $Exe) { Ok "$Exe 已安裝" } else { Bad "找不到 $Exe，重開視窗後再執行一次" }
}

function Step-Claude {
    if (Resolve-ClaudeCli) { Ok 'claude'; return }
    if ($Check) { Miss 'Claude Code 還沒安裝'; return }
    # 放進子 PowerShell，安裝腳本呼叫 exit 才不會把這支腳本一起結束
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command 'irm https://claude.ai/install.ps1 | iex' | Out-Host
    Update-SessionPath
    if (Resolve-ClaudeCli) { Ok 'Claude Code 已安裝' } else { Bad 'Claude Code 安裝失敗' }
}

function Step-WebView2 {
    $guid = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    $keys = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$guid", "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$guid", "HKCU:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$guid"
    foreach ($k in $keys) {
        $v = (Get-ItemProperty -Path $k -Name pv -ErrorAction SilentlyContinue).pv
        if ($v -and $v -ne '0.0.0.0') { Ok "WebView2 Runtime $v"; return }
    }
    if ($Check) { Miss 'WebView2 Runtime 還沒安裝'; return }
    & winget install --id Microsoft.EdgeWebView2Runtime -e --silent --accept-package-agreements --accept-source-agreements | Out-Host
    if ($LASTEXITCODE -eq 0) { Ok 'WebView2 Runtime 已安裝' } else { Bad 'WebView2 Runtime 安裝失敗' }
}

# .env 只給目前使用者讀寫。用 SID 授權，且先授權再移除繼承，避免把自己鎖在外面
function Protect-EnvFile {
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    & icacls.exe $EnvFile /grant:r "*${sid}:(F)" /inheritance:r | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "設定 $EnvFile 的權限失敗" }
}

function Write-AdapterJson {
    $claude = Resolve-ClaudeCli
    if (-not $claude) { $claude = $ClaudeCliDefault }
    $cfg = [ordered]@{ servers = [ordered]@{
        claude  = [ordered]@{ command = $claude; args = @('mcp', 'serve'); cwd = (Join-Path $Base 'workspace') }
        browser = [ordered]@{ command = $WbmBin; args = @('--vision'); env = [ordered]@{ WEBVIEW_BROWSER_DATA_DIR = $DataDir }; idle_secs = 0 }
    } }
    Write-Utf8 $AdapterJson @($cfg | ConvertTo-Json -Depth 6)
}

function Step-Files {
    if (-not $Check) {
        foreach ($d in $BinDir, $DataDir, $LogDir, (Join-Path $Base 'app'), (Join-Path $Base 'workspace')) {
            New-Item -ItemType Directory -Force -Path $d | Out-Null
        }
    }
    foreach ($item in @(@($AdapterDir, $AdapterRepoUrl), @($WbmDir, $WbmRepoUrl))) {
        $dir = $item[0]; $url = $item[1]
        if (Test-Path -LiteralPath (Join-Path $dir 'Cargo.toml')) {
            if ($Update) { & git -C $dir pull --ff-only | Out-Host; if ($LASTEXITCODE -ne 0) { Bad "git pull 失敗：$dir" } }
            Ok "原始碼：$dir"
        } elseif ($Check) { Miss "還沒 clone $url" }
        else {
            & git clone $url $dir | Out-Host
            if ($LASTEXITCODE -eq 0) { Ok "已 clone $url" } else { Bad "clone 失敗：$url" }
        }
    }
    if (Test-Path -LiteralPath $EnvFile) { Ok 'config\.env 存在' }
    elseif ($Check) { Miss 'config\.env 不存在' }
    else { Copy-Item -LiteralPath $EnvExample -Destination $EnvFile; Protect-EnvFile; Ok '已建立 config\.env' }

    if (Test-Path -LiteralPath $AdapterJson) { Ok 'config\adapter.json 存在' }
    elseif ($Check) { Miss 'config\adapter.json 不存在' }
    else { Write-AdapterJson; Ok '已建立 config\adapter.json（claude、browser）' }
}

# build.bat 結尾有 pause，所以 stdin 接 nul；出錯時結束代碼不一定可靠，另外看輸出
function Invoke-BuildBat([string]$Dir) {
    $script:Failed = $false
    Push-Location -LiteralPath $Dir
    try {
        & cmd.exe /c 'build.bat < nul' 2>&1 | ForEach-Object { Write-Host "    $_"; if ("$_" -match 'Build failed') { $script:Failed = $true } }
        $code = $LASTEXITCODE
    } finally { Pop-Location }
    return (($code -eq 0) -and (-not $script:Failed))
}

function Build-One([string]$Dir, [string]$Dest, [string]$Loader) {
    $exe = Split-Path -Leaf $Dest
    if ((Test-Path -LiteralPath $Dest) -and -not $Update) { Ok "$exe 已在 bin\"; return }
    if ($Check) { Miss "$exe 還沒編譯"; return }
    if (-not (Invoke-BuildBat $Dir)) { Bad "$exe 編譯失敗"; return }
    try {
        Copy-Item -LiteralPath (Join-Path $Dir "$TargetRel\$exe") -Destination $Dest -Force -ErrorAction Stop
        if ($Loader) { Copy-Item -LiteralPath (Join-Path $Dir 'WebView2Loader.dll') -Destination $Loader -Force -ErrorAction Stop }
        Ok "$exe → bin\"
    } catch { Bad "複製 $exe 失敗（正在執行的話先 stop.ps1）：$($_.Exception.Message)" }
}

function Read-Secret([string]$Prompt) {
    $s = Read-Host -Prompt $Prompt -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr).Trim() }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

function New-Secret {
    $b = New-Object byte[] 16
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($b); $rng.Dispose()
    return (($b | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Step-Values {
    if ($Check) {
        if (-not (Get-EnvValue 'MCP_AUTH_TOKEN') -or -not (Get-EnvValue 'TUNNEL_TOKEN')) { Warn 'token 還沒填齊' }
        return
    }
    Sync-Env
    if (-not (Get-EnvValue 'MCP_AUTH_TOKEN')) {
        while ($true) {
            $t = Read-Secret '    MCP_AUTH_TOKEN（至少 24 字元；留空＝自動產生）'
            if (-not $t -or ($t.Length -ge 24 -and $t -match $SafeValueRe)) { break }
            Warn '至少 24 字元，只能用英數字與 . _ ~ @ % + = : , / -'
        }
        if (-not $t) { $t = New-Secret; Ok "已產生 MCP_AUTH_TOKEN：$t（gateway 要填同一個值）" }
        Set-EnvVar 'MCP_AUTH_TOKEN' $t
    }
    if (-not (Get-EnvValue 'TUNNEL_TOKEN')) {
        while ($true) {
            $t = Read-Secret '    TUNNEL_TOKEN（留空＝先跳過）'
            if ($t) { $t = ($t -split '\s+')[-1] }    # 貼整行 cloudflared 指令時取最後一段
            if (-not $t -or $t -match $SafeValueRe) { break }
            Warn 'token 含有不認得的字元，請再貼一次'
        }
        if ($t) { Set-EnvVar 'TUNNEL_TOKEN' $t }
    }
}

Say '1/5 工具'
Install-Tool 'git' 'Git.Git'
Install-Tool 'cloudflared' 'Cloudflare.cloudflared'
Step-Claude
Step-WebView2
Say '2/5 原始碼與設定檔'
Step-Files
Say '3/5 編譯 mcp-adapter'
Build-One $AdapterDir $AdapterBin $null
Say '4/5 編譯 webview-browser-mcp'
Build-One $WbmDir $WbmBin $WbmLoader
Say '5/5 token'
Step-Values

Write-Host ''
if ($script:Problems -eq 0) { Say "完成。啟動服務：powershell -ExecutionPolicy Bypass -File $ScriptsDir\restart.ps1"; exit 0 }
Say "有 $($script:Problems) 項沒完成，處理上面的訊息後重跑"
exit 1
