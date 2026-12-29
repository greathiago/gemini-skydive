<#
.SYNOPSIS
  Automatically detects your Windows default browser (from the Registry) and launches it
  with localhost-only CDP (127.0.0.1:9222) for `browser-cdp-safe` without waking hibernated tabs.
.PARAMETER Port
  Local CDP port (default: 9222).
.PARAMETER CloseFirst
  Gracefully closes existing instances of the detected browser before relaunching with CDP enabled.
#>
param(
    [int]$Port = 9222,
    [switch]$CloseFirst
)

function Get-DefaultBrowserExe {
    try {
        $progId = (Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice" -Name "ProgId" -ErrorAction Stop).ProgId
        if ($progId) {
            $cmd = (Get-ItemProperty -Path "Registry::HKEY_CLASSES_ROOT\$progId\shell\open\command" -Name "(default)" -ErrorAction Stop)."(default)"
            if ($cmd -match '^"([^"]+\.exe)"') {
                $exe = $Matches[1]
                if (Test-Path $exe) { return $exe }
            } elseif ($cmd -match '^(\S+\.exe)') {
                $exe = $Matches[1]
                if (Test-Path $exe) { return $exe }
            }
        }
    } catch {}
    return $null
}

$exe = Get-DefaultBrowserExe

# Fallback to common Chromium browsers if default browser detection fails or is non-Chromium
if (-not $exe -or $exe -match "firefox|librewolf|waterfox") {
    if ($exe -match "firefox|librewolf|waterfox") {
        Write-Warning "Detected default browser ($exe) is not Chromium-based and does not support CDP. Looking for a Chromium browser fallback..."
    }
    $fallbacks = @(
        "$env:PROGRAMFILES\Google\Chrome\Application\chrome.exe",
        "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
        "$env:PROGRAMFILES\BraveSoftware\Brave-Browser\Application\brave.exe",
        "$env:LOCALAPPDATA\Programs\Opera GX\opera.exe",
        "$env:LOCALAPPDATA\Programs\Opera\opera.exe",
        "$env:LOCALAPPDATA\Vivaldi\Application\vivaldi.exe",
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
    )
    $exe = $fallbacks | Where-Object { Test-Path $_ } | Select-Object -First 1
}

if (-not $exe) {
    Write-Error "No Chromium-based browser found. You can still control any browser visually using DeskDive."
    exit 1
}

$procName = [System.IO.Path]::GetFileNameWithoutExtension($exe)

if ($CloseFirst) {
    Write-Host "Gracefully closing $procName to preserve session and hibernated tabs..."
    Get-Process -Name $procName -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowHandle -ne 0 } |
        ForEach-Object { $_.CloseMainWindow() | Out-Null }
    Start-Sleep -Seconds 3
    Get-Process -Name $procName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1
}

Write-Host "Launching $exe with localhost CDP on 127.0.0.1:$Port..."
Start-Process -FilePath $exe -ArgumentList @(
    "--remote-debugging-port=$Port",
    "--remote-debugging-address=127.0.0.1"
)

Start-Sleep -Seconds 3
try {
    $info = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/version" -TimeoutSec 3
    Write-Host "SUCCESS! Browser ready for browser-cdp-safe:" -ForegroundColor Green
    Write-Host "  Browser: $($info.Browser)"
} catch {
    Write-Warning "Port $Port did not respond. If the browser was already running in the background, re-run with -CloseFirst."
}
