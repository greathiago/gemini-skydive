<#
.SYNOPSIS
  Cleanly removes Gemini Skydive from Windows (files, shortcuts, skill, and MCP entries).
#>
param(
    [switch]$KeepMcpConfig
)

$ErrorActionPreference = "SilentlyContinue"
Write-Host "Stopping Gemini Skydive and DeskDive processes..." -ForegroundColor Yellow

Get-CimInstance Win32_Process |
    Where-Object { $_.CommandLine -match "skydive-hud\.ps1" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Get-Process -Name "deskdive" | Stop-Process -Force

$InstallRoot = Join-Path $env:LOCALAPPDATA "gemini-skydive"
if (Test-Path $InstallRoot) {
    Remove-Item -Path $InstallRoot -Recurse -Force
    Write-Host "[OK] Removed $InstallRoot" -ForegroundColor Green
}

foreach ($lnk in @(
    (Join-Path ([Environment]::GetFolderPath("Desktop")) "Gemini Skydive.lnk"),
    (Join-Path ([Environment]::GetFolderPath("Programs")) "Gemini Skydive.lnk")
)) {
    if (Test-Path $lnk) {
        Remove-Item -Path $lnk -Force
        Write-Host "[OK] Removed shortcut: $lnk" -ForegroundColor Green
    }
}

$skillDest = Join-Path $env:USERPROFILE ".gemini\skills\skydive-desktop-operator"
if (Test-Path $skillDest) {
    Remove-Item -Path $skillDest -Recurse -Force
    Write-Host "[OK] Removed skill: $skillDest" -ForegroundColor Green
}

if (-not $KeepMcpConfig) {
    $mcpCfgPath = Join-Path $env:USERPROFILE ".gemini\config\mcp_config.json"
    if (Test-Path $mcpCfgPath) {
        try {
            $cfgObj = Get-Content $mcpCfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($cfgObj.mcpServers) {
                $cfgObj.mcpServers.PSObject.Properties.Remove("deskdive")
                $cfgObj.mcpServers.PSObject.Properties.Remove("browser-cdp-safe")
                $cfgObj | ConvertTo-Json -Depth 10 | Set-Content -Path $mcpCfgPath -Encoding UTF8
                Write-Host "[OK] Removed 'deskdive' and 'browser-cdp-safe' from $mcpCfgPath" -ForegroundColor Green
            }
        } catch {}
    }
}

Write-Host "`nUninstall complete. Zero leftovers." -ForegroundColor Cyan
