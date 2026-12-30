<#
.SYNOPSIS
  1-click installer for Gemini Skydive on Windows (fully dynamic, < 25 MB on disk).
.DESCRIPTION
  1. Checks Node.js 22+ and Antigravity CLI (agy.exe).
  2. Copies scripts and browser-cdp-safe MCP to %LOCALAPPDATA%\gemini-skydive.
  3. Automatically downloads the official DeskDive Windows binary (~8 MB zip -> ~19.5 MB exe) and deletes the zip.
  4. Registers `deskdive` and `browser-cdp-safe` in %USERPROFILE%\.gemini\config\mcp_config.json (preserving existing MCPs).
  5. Installs the global `skydive-desktop-operator` skill in %USERPROFILE%\.gemini\skills\.
  6. Creates Desktop and Start Menu shortcuts (no flashing console window).
#>
param(
    [switch]$SkipDeskDiveDownload,
    [switch]$SkipShortcuts,
    [switch]$LaunchNow
)

$ErrorActionPreference = "Stop"

Write-Host "`n=== Installing Gemini Skydive ===" -ForegroundColor Cyan

# 1. Verify Node.js 22+
$nodeCmd = Get-Command node -ErrorAction SilentlyContinue
if (-not $nodeCmd) {
    Write-Error "Node.js 22+ not found in PATH. Install via: winget install OpenJS.NodeJS.LTS"
    exit 1
}
$nodeVerRaw = (& node -v).Trim()
$nodeMajor = [int]($nodeVerRaw.TrimStart('v').Split('.')[0])
if ($nodeMajor -lt 22) {
    Write-Warning "Node.js $nodeVerRaw detected. browser-cdp-safe uses native WebSocket from Node 22+. Updating Node is recommended."
} else {
    Write-Host "[OK] Node.js $nodeVerRaw" -ForegroundColor Green
}

# 2. Verify Antigravity CLI (agy.exe)
$agyCandidates = @(
    (Get-Command agy.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source),
    (Join-Path $env:LOCALAPPDATA "agy\bin\agy.exe"),
    (Join-Path $env:USERPROFILE ".agy\bin\agy.exe")
) | Where-Object { $_ -and (Test-Path $_) }
$agyExe = $agyCandidates | Select-Object -First 1
if ($agyExe) {
    Write-Host "[OK] Antigravity CLI found: $agyExe" -ForegroundColor Green
} else {
    Write-Warning "Antigravity CLI (agy.exe) not found yet. Install Antigravity CLI and run 'agy' to sign in with your Google AI Pro account."
}

# 3. Copy repository files to %LOCALAPPDATA%\gemini-skydive
$InstallRoot = Join-Path $env:LOCALAPPDATA "gemini-skydive"
$BinDir = Join-Path $InstallRoot "bin"
$McpDir = Join-Path $InstallRoot "mcp\browser-cdp-safe"
$WorkDir = Join-Path $InstallRoot "workspace"

New-Item -ItemType Directory -Force -Path $BinDir, $McpDir, $WorkDir | Out-Null

Copy-Item -Path (Join-Path $PSScriptRoot "bin\*") -Destination $BinDir -Force
Copy-Item -Path (Join-Path $PSScriptRoot "mcp\browser-cdp-safe\browser-cdp-safe-mcp.mjs") -Destination $McpDir -Force
Write-Host "[OK] Scripts and browser-cdp-safe copied to $InstallRoot" -ForegroundColor Green

# 4. Download DeskDive Windows x64 (if missing)
$DeskDiveExe = Join-Path $BinDir "deskdive.exe"
if (-not $SkipDeskDiveDownload -and -not (Test-Path $DeskDiveExe)) {
    Write-Host "Fetching latest lymvista/DeskDive release from GitHub..." -ForegroundColor Yellow
    $headers = @{ "User-Agent" = "gemini-skydive-installer" }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/lymvista/DeskDive/releases/latest" -Headers $headers
    $asset = $rel.assets | Where-Object { $_.name -match "x86_64-pc-windows-msvc\.zip$" } | Select-Object -First 1
    if (-not $asset) {
        Write-Error "Could not locate Windows x64 binary in latest DeskDive release."
        exit 1
    }
    $zipPath = Join-Path $BinDir "deskdive.zip"
    Write-Host "Downloading $($asset.name) ($([math]::Round($asset.size / 1MB, 2)) MB)..."
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath
    Expand-Archive -Path $zipPath -DestinationPath $BinDir -Force
    Remove-Item -Path $zipPath -Force
    Write-Host "[OK] DeskDive $($rel.tag_name) installed at $DeskDiveExe" -ForegroundColor Green
} elseif (Test-Path $DeskDiveExe) {
    Write-Host "[OK] DeskDive already present at $DeskDiveExe" -ForegroundColor Green
}

# 5. Configure deskdive.toml so it does not duplicate the floating HUD pill
$ddCfgDir = Join-Path $env:USERPROFILE ".config\deskdive"
$ddCfgPath = Join-Path $ddCfgDir "deskdive.toml"
New-Item -ItemType Directory -Force -Path $ddCfgDir | Out-Null
if (-not (Test-Path $ddCfgPath)) {
    $toml = @"
version = 1

[routing]

[control]
interrupt_on_external_input = false

[ui]
hud_style = "tray-only"
onboarding_completed = true
motion_trail = true
share_annotations = true
"@
    Set-Content -Path $ddCfgPath -Value $toml -Encoding UTF8
    Write-Host "[OK] deskdive.toml created at $ddCfgPath" -ForegroundColor Green
}

# 6. Register MCP servers in %USERPROFILE%\.gemini\config\mcp_config.json (preserving existing entries)
$geminiCfgDir = Join-Path $env:USERPROFILE ".gemini\config"
$mcpCfgPath = Join-Path $geminiCfgDir "mcp_config.json"
New-Item -ItemType Directory -Force -Path $geminiCfgDir | Out-Null

$cfgObj = $null
if (Test-Path $mcpCfgPath) {
    try {
        $cfgObj = Get-Content $mcpCfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Copy-Item $mcpCfgPath "$mcpCfgPath.bak" -Force
        $cfgObj = $null
    }
}
if (-not $cfgObj) { $cfgObj = [PSCustomObject]@{ mcpServers = [PSCustomObject]@{} } }
if (-not $cfgObj.mcpServers) { $cfgObj | Add-Member -MemberType NoteProperty -Name "mcpServers" -Value ([PSCustomObject]@{}) -Force }

$browserMcpScript = Join-Path $McpDir "browser-cdp-safe-mcp.mjs"
$deskdiveEntry = [PSCustomObject]@{
    command = $DeskDiveExe
    args    = @("mcp", "--headless")
}
$browserEntry = [PSCustomObject]@{
    command = "node"
    args    = @($browserMcpScript)
}

$cfgObj.mcpServers | Add-Member -MemberType NoteProperty -Name "deskdive" -Value $deskdiveEntry -Force
$cfgObj.mcpServers | Add-Member -MemberType NoteProperty -Name "browser-cdp-safe" -Value $browserEntry -Force

$cfgObj | ConvertTo-Json -Depth 10 | Set-Content -Path $mcpCfgPath -Encoding UTF8
Write-Host "[OK] MCPs 'deskdive' and 'browser-cdp-safe' registered in $mcpCfgPath" -ForegroundColor Green

# 7. Install global skill
$skillDest = Join-Path $env:USERPROFILE ".gemini\skills\skydive-desktop-operator"
New-Item -ItemType Directory -Force -Path $skillDest | Out-Null
Copy-Item -Path (Join-Path $PSScriptRoot "skills\skydive-desktop-operator\SKILL.md") -Destination (Join-Path $skillDest "SKILL.md") -Force
Write-Host "[OK] Skill installed at $skillDest\SKILL.md" -ForegroundColor Green

# 8. Create Desktop and Start Menu shortcuts (silent launcher, no console flash)
if (-not $SkipShortcuts) {
    $vbsPath = Join-Path $BinDir "Launch-Skydive.vbs"
    $wsh = New-Object -ComObject WScript.Shell
    $shortcutTargets = @(
        (Join-Path ([Environment]::GetFolderPath("Desktop")) "Gemini Skydive.lnk"),
        (Join-Path ([Environment]::GetFolderPath("Programs")) "Gemini Skydive.lnk")
    )
    foreach ($lnkPath in $shortcutTargets) {
        $sc = $wsh.CreateShortcut($lnkPath)
        $sc.TargetPath = "wscript.exe"
        $sc.Arguments = "`"$vbsPath`""
        $sc.WorkingDirectory = $BinDir
        $sc.Description = "Gemini Skydive: floating Windows desktop agent powered by Gemini Helium"
        $sc.IconLocation = "$env:SystemRoot\System32\shell32.dll,238"
        $sc.Save()
    }
    Write-Host "[OK] Shortcuts created on Desktop and Start Menu." -ForegroundColor Green
}

Write-Host "`nInstallation complete!" -ForegroundColor Cyan
Write-Host "  * Summon HUD from any app : Alt + Shift + Space"
Write-Host "  * Emergency stop          : Alt + Shift + X"
Write-Host "  * Optional: launch your default browser with safe CDP (port 9222):"
Write-Host "      powershell -ExecutionPolicy Bypass -File `"$BinDir\launch-browser-cdp.ps1`" -CloseFirst"

if ($LaunchNow) {
    Start-Process "wscript.exe" -ArgumentList "`"$(Join-Path $BinDir 'Launch-Skydive.vbs')`""
}
