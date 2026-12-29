<#
.SYNOPSIS
  Quick lifecycle manager for DeskDive (status, show native HUD, hide native HUD, stop).
.EXAMPLE
  .\manage-deskdive.ps1 -Action status
  .\manage-deskdive.ps1 -Action hide-hud
  .\manage-deskdive.ps1 -Action stop
#>
param(
    [ValidateSet("status", "show-hud", "hide-hud", "stop")]
    [string]$Action = "status"
)

$candidates = @(
    $env:DESKDIVE_EXE,
    (Join-Path $PSScriptRoot "deskdive.exe"),
    (Join-Path $env:LOCALAPPDATA "gemini-skydive\bin\deskdive.exe"),
    (Join-Path $env:USERPROFILE ".t3\tools\deskdive\deskdive.exe")
)
$dd = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
$cfgPath = Join-Path $env:USERPROFILE ".config\deskdive\deskdive.toml"

switch ($Action) {
    "status" {
        $procs = Get-Process -Name "deskdive" -ErrorAction SilentlyContinue
        Write-Host "Active DeskDive processes: $($procs.Count)"
        if ($procs) { $procs | Select-Object Id, StartTime | Format-Table -AutoSize }
        if ($dd) {
            Write-Host "`nCurrent configuration ($dd):"
            & $dd config show | Select-String -Pattern "Appearance|interrupt_on_external_input|motion_trail|Brain|Voice"
        } else {
            Write-Warning "deskdive.exe not found. Run install.ps1 first."
        }
    }
    "show-hud" {
        if (Test-Path $cfgPath) {
            $c = Get-Content $cfgPath -Raw
            $c = $c -replace '(?m)^\s*hud_style\s*=.*\r?\n?', ''
            Set-Content -Path $cfgPath -Value $c.Trim() -Encoding UTF8
        }
        Write-Host "Native DeskDive HUD restored to visible." -ForegroundColor Green
    }
    "hide-hud" {
        New-Item -ItemType Directory -Force -Path (Split-Path $cfgPath) | Out-Null
        if (Test-Path $cfgPath) {
            $c = Get-Content $cfgPath -Raw
            if ($c -match '(?m)^\s*hud_style\s*=') {
                $c = $c -replace '(?m)^\s*hud_style\s*=.*', 'hud_style = "tray-only"'
            } else {
                $c = $c.Trim() + "`nhud_style = `"tray-only`"`n"
            }
            Set-Content -Path $cfgPath -Value $c -Encoding UTF8
        } else {
            Set-Content -Path $cfgPath -Value "version = 1`n`n[ui]`nhud_style = `"tray-only`"`nonboarding_completed = true`nmotion_trail = true`nshare_annotations = true`n" -Encoding UTF8
        }
        Write-Host "Native DeskDive HUD hidden (tray-only). Use the Gemini Skydive HUD pill." -ForegroundColor Yellow
    }
    "stop" {
        Get-Process -Name "deskdive" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Write-Host "DeskDive processes stopped." -ForegroundColor Yellow
    }
}
