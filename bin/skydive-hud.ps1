<#
.SYNOPSIS
  Gemini Skydive HUD v6.0: floating OpenAI Skydive style pill for Windows (WPF, 0 dependencies).
  Runs Google Antigravity CLI (`agy.exe --no-server --output-format stream-json`) with your
  Google AI Pro subscription (Gemini Helium / Neon), DeskDive MCP, and browser-cdp-safe MCP.
#>
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# --- Single-instance mutex (prevents duplicate pills on double-click) ---
$createdNew = $false
$script:SingleInstanceMutex = New-Object System.Threading.Mutex($true, "Local\GeminiSkydiveHUD_v6", [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

# --- Win32 Interop + Thread-Safe C# Process Streamer (immune to PS 5.1 Runspace thread crashes) ---
Add-Type @"
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public static class SkydiveWin32 {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    public const uint MOD_ALT = 0x0001;
    public const uint MOD_SHIFT = 0x0004;
    public const uint MOD_NOREPEAT = 0x4000;
    public const int WM_HOTKEY = 0x0312;

    public const byte VK_LWIN = 0x5B;
    public const byte VK_H = 0x48;
    public const uint KEYEVENTF_KEYUP = 0x0002;

    public static void TriggerVoiceTyping() {
        keybd_event(VK_LWIN, 0, 0, UIntPtr.Zero);
        keybd_event(VK_H, 0, 0, UIntPtr.Zero);
        keybd_event(VK_H, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
        keybd_event(VK_LWIN, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
    }
}

public sealed class SkydiveProcessRunner : IDisposable {
    public readonly Process Proc;
    public readonly ConcurrentQueue<string> OutQueue = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> ErrQueue = new ConcurrentQueue<string>();

    public SkydiveProcessRunner(ProcessStartInfo psi) {
        Proc = new Process();
        Proc.StartInfo = psi;
        Proc.EnableRaisingEvents = true;
        Proc.OutputDataReceived += (s, e) => { if (e.Data != null) OutQueue.Enqueue(e.Data); };
        Proc.ErrorDataReceived  += (s, e) => { if (e.Data != null) ErrQueue.Enqueue(e.Data); };
        Proc.Start();
        Proc.BeginOutputReadLine();
        Proc.BeginErrorReadLine();
    }

    public void Dispose() {
        try { Proc.Dispose(); } catch {}
    }
}
"@

# --- Dynamic path discovery (zero hardcoded local paths) ---
$DataDir = Join-Path $env:LOCALAPPDATA "gemini-skydive"
$WorkDir = Join-Path $DataDir "workspace"
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

$LogPath = Join-Path $DataDir "hud.log"
$PrefsPath = Join-Path $DataDir "prefs.json"
$VoiceScript = Join-Path $PSScriptRoot "speak.ps1"
$BrowserScript = Join-Path $PSScriptRoot "launch-browser-cdp.ps1"

function Find-Executable([string]$Name, [string[]]$Candidates) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Path $cmd.Source)) { return $cmd.Source }
    foreach ($p in $Candidates) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    return $null
}

$AgyExe = Find-Executable "agy.exe" @(
    $env:AGY_EXE,
    (Join-Path $env:LOCALAPPDATA "agy\bin\agy.exe"),
    (Join-Path $env:USERPROFILE ".agy\bin\agy.exe")
)

$DeskDiveExe = Find-Executable "deskdive.exe" @(
    $env:DESKDIVE_EXE,
    (Join-Path $PSScriptRoot "deskdive.exe"),
    (Join-Path $DataDir "bin\deskdive.exe"),
    (Join-Path $env:USERPROFILE ".t3\tools\deskdive\deskdive.exe")
)

function Write-HudLog([string]$msg) {
    $line = "[$(Get-Date -Format 'HH:mm:ss')] $msg"
    try { Add-Content -Path $LogPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
}

# --- Persistent preferences (model, TTS) ---
$Models = @(
    @{ Id = "gemini-helium-low";    Label = "⚡ Fast";   Tip = "Gemini Helium (Low): fastest speed, minimal quota usage" },
    @{ Id = "gemini-helium-medium"; Label = "✦ Helium";  Tip = "Gemini Helium (Medium): best speed/accuracy balance" },
    @{ Id = "gemini-4-neon-medium"; Label = "🧠 Neon";   Tip = "Gemini Neon (Medium): deeper reasoning" },
    @{ Id = "gemini-4-neon-high";   Label = "🔥 Neon+";  Tip = "Gemini Neon (High): maximum reasoning for complex tasks" }
)

$script:modelIndex = 1
$script:ttsEnabled = $false
if (Test-Path $PrefsPath) {
    try {
        $p = Get-Content $PrefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -ne $p.modelIndex -and $p.modelIndex -ge 0 -and $p.modelIndex -lt $Models.Count) {
            $script:modelIndex = [int]$p.modelIndex
        }
        if ($null -ne $p.ttsEnabled) { $script:ttsEnabled = [bool]$p.ttsEnabled }
    } catch {}
}

function Save-Prefs {
    try {
        @{ modelIndex = $script:modelIndex; ttsEnabled = $script:ttsEnabled } |
            ConvertTo-Json | Set-Content -Path $PrefsPath -Encoding UTF8
    } catch {}
}

# --- Modern WPF XAML with rounded pill buttons, hover states, pulse, and response drawer ---
[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Gemini Skydive"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        Topmost="True"
        ShowInTaskbar="False"
        SizeToContent="Height"
        Width="600"
        ResizeMode="NoResize">
    <Window.Resources>
        <Style x:Key="PillBtn" TargetType="Button">
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FontFamily" Value="Segoe UI Semibold"/>
            <Setter Property="FontSize" Value="11.5"/>
            <Setter Property="Padding" Value="7,3"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd"
                                Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="8"
                                Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Opacity" Value="0.86"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Bd" Property="Opacity" Value="0.70"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Border x:Name="MainBorder"
            Background="#F210141E"
            BorderBrush="#7738BDF8"
            BorderThickness="1.3"
            CornerRadius="18"
            Padding="13,9,13,10"
            Margin="8">
        <Border.Effect>
            <DropShadowEffect Color="Black" BlurRadius="18" ShadowDepth="4" Opacity="0.6"/>
        </Border.Effect>
        <StackPanel>
            <!-- Top bar (draggable) -->
            <Grid x:Name="DragBar" Background="Transparent" Margin="0,0,0,7">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>

                <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                    <Ellipse x:Name="StatusDot" Width="9" Height="9" Fill="#38BDF8" Margin="0,0,8,0"/>
                    <TextBlock Text="Skydive" Foreground="#F1F5F9" FontFamily="Segoe UI Semibold" FontSize="12.5" VerticalAlignment="Center"/>
                    <Button x:Name="BtnModel" Style="{StaticResource PillBtn}" Content="✦ Helium" Margin="8,0,0,0" Background="#2238BDF8" Foreground="#7DD3FC" FontSize="11" Padding="7,2"/>
                </StackPanel>

                <TextBlock x:Name="StatusText" Grid.Column="1" Text="Ready · Alt+Shift+Space" Foreground="#94A3B8" FontFamily="Segoe UI" FontSize="11.5" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="8,0,8,0" TextTrimming="CharacterEllipsis" Cursor="Hand" ToolTip="Click to expand or collapse the full response"/>

                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <Button x:Name="BtnNewChat" Style="{StaticResource PillBtn}" Content="↺" ToolTip="New chat (clear conversation context)" Width="25" Height="22" Padding="0" Margin="0,0,4,0" Background="#1FFFFFFF" Foreground="#CBD5E1"/>
                    <Button x:Name="BtnTts" Style="{StaticResource PillBtn}" Content="🔇" ToolTip="Toggle spoken replies (Windows SAPI, 0 MB)" Width="26" Height="22" Padding="0" Margin="0,0,4,0" Background="#1FFFFFFF" Foreground="#94A3B8"/>
                    <Button x:Name="BtnPause" Style="{StaticResource PillBtn}" Content="■" ToolTip="Stop active task now (Alt+Shift+X)" Width="26" Height="22" Padding="0" Margin="0,0,4,0" Background="#33F59E0B" Foreground="#FCD34D" Visibility="Collapsed"/>
                    <Button x:Name="BtnDrawer" Style="{StaticResource PillBtn}" Content="▾" ToolTip="Show/hide full response" Width="24" Height="22" Padding="0" Margin="0,0,4,0" Background="#1FFFFFFF" Foreground="#CBD5E1"/>
                    <Button x:Name="BtnCollapse" Style="{StaticResource PillBtn}" Content="-" ToolTip="Collapse to compact pill" Width="24" Height="22" Padding="0" Margin="0,0,4,0" Background="#1FFFFFFF" Foreground="#CBD5E1"/>
                    <Button x:Name="BtnClose" Style="{StaticResource PillBtn}" Content="✕" ToolTip="Minimize to system tray (right-click tray icon to quit)" Width="24" Height="22" Padding="0" Background="#33EF4444" Foreground="#FCA5A5"/>
                </StackPanel>
            </Grid>

            <!-- Prompt input row -->
            <Grid x:Name="InputRow">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Border Background="#FF1A2030" BorderBrush="#3A94A3B8" BorderThickness="1" CornerRadius="11" Padding="10,6">
                    <Grid>
                        <TextBox x:Name="PromptBox"
                                 Background="Transparent"
                                 Foreground="#F8FAFC"
                                 CaretBrush="#38BDF8"
                                 BorderThickness="0"
                                 FontFamily="Segoe UI"
                                 FontSize="13"
                                 VerticalContentAlignment="Center"
                                 AcceptsReturn="False"/>
                        <TextBlock x:Name="Placeholder"
                                   Text="Ask me to do something on your screen (Enter sends · ↑↓ history)..."
                                   Foreground="#64748B"
                                   FontFamily="Segoe UI"
                                   FontSize="12.5"
                                   VerticalAlignment="Center"
                                   IsHitTestVisible="False"/>
                    </Grid>
                </Border>
                <Button x:Name="BtnMic" Grid.Column="1" Style="{StaticResource PillBtn}" Content="🎤" ToolTip="Voice dictation (Win+H)" Margin="6,0,0,0" Width="34" Height="32" Padding="0" Background="#FF1E293B" Foreground="#E2E8F0" FontSize="13"/>
                <Button x:Name="BtnSend" Grid.Column="2" Style="{StaticResource PillBtn}" Content="Send" Margin="6,0,0,0" Padding="14,6" Height="32" Background="#FF0284C7" Foreground="White" FontSize="12.5"/>
            </Grid>

            <!-- Expandable response drawer -->
            <Border x:Name="ResponseDrawer" Visibility="Collapsed" Margin="0,8,0,0" Background="#CC151B28" BorderBrush="#2694A3B8" BorderThickness="1" CornerRadius="11" Padding="10,8">
                <StackPanel>
                    <ScrollViewer MaxHeight="220" VerticalScrollBarVisibility="Auto">
                        <TextBox x:Name="ResponseText"
                                 IsReadOnly="True"
                                 TextWrapping="Wrap"
                                 Background="Transparent"
                                 Foreground="#E2E8F0"
                                 BorderThickness="0"
                                 FontFamily="Segoe UI"
                                 FontSize="12"
                                 Text="No response yet."/>
                    </ScrollViewer>
                    <Grid Margin="0,6,0,0">
                        <TextBlock x:Name="ResponseMeta" Text="" Foreground="#64748B" FontFamily="Segoe UI" FontSize="10.5" VerticalAlignment="Center"/>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                            <Button x:Name="BtnCopy" Style="{StaticResource PillBtn}" Content="Copy" Background="#1FFFFFFF" Foreground="#CBD5E1" FontSize="10.5" Padding="8,2" Margin="0,0,5,0"/>
                            <Button x:Name="BtnOpenLog" Style="{StaticResource PillBtn}" Content="Log" Background="#1FFFFFFF" Foreground="#94A3B8" FontSize="10.5" Padding="8,2"/>
                        </StackPanel>
                    </Grid>
                </StackPanel>
            </Border>
        </StackPanel>
    </Border>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$win = [Windows.Markup.XamlReader]::Load($reader)

[System.Windows.Threading.Dispatcher]::CurrentDispatcher.Add_UnhandledException({
    param($s, $e)
    Write-HudLog "WPF UnhandledException: $($e.Exception.Message)"
    $e.Handled = $true
})

$screenW = [System.Windows.SystemParameters]::PrimaryScreenWidth
$win.Left = [math]::Round(($screenW - $win.Width) / 2)
$win.Top = 14

$MainBorder     = $win.FindName("MainBorder")
$DragBar        = $win.FindName("DragBar")
$StatusDot      = $win.FindName("StatusDot")
$StatusText     = $win.FindName("StatusText")
$BtnModel       = $win.FindName("BtnModel")
$BtnNewChat     = $win.FindName("BtnNewChat")
$BtnTts         = $win.FindName("BtnTts")
$BtnPause       = $win.FindName("BtnPause")
$BtnDrawer      = $win.FindName("BtnDrawer")
$BtnCollapse    = $win.FindName("BtnCollapse")
$BtnClose       = $win.FindName("BtnClose")
$InputRow       = $win.FindName("InputRow")
$PromptBox      = $win.FindName("PromptBox")
$Placeholder    = $win.FindName("Placeholder")
$BtnMic         = $win.FindName("BtnMic")
$BtnSend        = $win.FindName("BtnSend")
$ResponseDrawer = $win.FindName("ResponseDrawer")
$ResponseText   = $win.FindName("ResponseText")
$ResponseMeta   = $win.FindName("ResponseMeta")
$BtnCopy        = $win.FindName("BtnCopy")
$BtnOpenLog     = $win.FindName("BtnOpenLog")

$BrushConv = [System.Windows.Media.BrushConverter]::new()

function Set-HudVisualState([string]$dotHex, [string]$borderHex, [string]$text) {
    try {
        $StatusDot.Fill = $BrushConv.ConvertFromString($dotHex)
        $MainBorder.BorderBrush = $BrushConv.ConvertFromString($borderHex)
        $StatusText.Text = $text
    } catch {}
}

function Update-ModelButton {
    $m = $Models[$script:modelIndex]
    $BtnModel.Content = $m.Label
    $BtnModel.ToolTip = "$($m.Tip) (click to switch)"
}

function Update-TtsButton {
    if ($script:ttsEnabled) {
        $BtnTts.Content = "🔊"
        $BtnTts.Background = $BrushConv.ConvertFromString("#3338BDF8")
        $BtnTts.Foreground = $BrushConv.ConvertFromString("#7DD3FC")
    } else {
        $BtnTts.Content = "🔇"
        $BtnTts.Background = $BrushConv.ConvertFromString("#1FFFFFFF")
        $BtnTts.Foreground = $BrushConv.ConvertFromString("#94A3B8")
    }
}

function Speak-Short([string]$text) {
    if (-not $script:ttsEnabled) { return }
    if (-not (Test-Path $VoiceScript)) { return }
    $clean = ($text -replace '[\r\n`*_#]+', ' ').Trim()
    if ([string]::IsNullOrWhiteSpace($clean)) { return }
    if ($clean.Length -gt 220) { $clean = $clean.Substring(0, 220) }
    try {
        Start-Process -FilePath "powershell.exe" -ArgumentList @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden",
            "-File", "`"$VoiceScript`"", "`"$($clean.Replace('"',''))`""
        ) -WindowStyle Hidden | Out-Null
    } catch {}
}

Update-ModelButton
Update-TtsButton

$script:isCollapsed = $false
$script:drawerOpen = $false
$script:conversationId = $null
$script:history = New-Object System.Collections.Generic.List[string]
$script:historyPos = -1
$script:currentRun = $null
$script:liveQueue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$script:errQueue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$script:livePhase = "Connecting..."
$script:streamedText = ""
$script:finalResultText = $null
$script:finalDurationSec = $null
$script:pulsePhase = 0.0

function Set-Drawer([bool]$open) {
    $script:drawerOpen = $open
    $ResponseDrawer.Visibility = if ($open -and -not $script:isCollapsed) { "Visible" } else { "Collapsed" }
    $BtnDrawer.Content = if ($open) { "▴" } else { "▾" }
}

function Show-AndFocusHud {
    if ($win.Visibility -ne "Visible") { $win.Show() }
    if ($script:isCollapsed) {
        $script:isCollapsed = $false
        $InputRow.Visibility = "Visible"
        $win.Width = 600
        $BtnCollapse.Content = "-"
    }
    $win.Topmost = $true
    $win.Activate() | Out-Null
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
        [SkydiveWin32]::SetForegroundWindow($hwnd) | Out-Null
    } catch {}
    $PromptBox.Focus() | Out-Null
}

function Stop-CurrentRun([string]$reason) {
    if ($null -ne $script:currentRun) {
        $procId = $null
        try {
            $procId = $script:currentRun.Proc.Id
            if (-not $script:currentRun.Proc.HasExited) {
                Start-Process -FilePath "taskkill.exe" -ArgumentList "/PID",$procId,"/T","/F" -WindowStyle Hidden -Wait -ErrorAction SilentlyContinue
            }
            $script:currentRun.Proc.Dispose()
        } catch {}
        $script:currentRun = $null
        $BtnPause.Visibility = "Collapsed"
        $StatusDot.Opacity = 1.0
        Write-HudLog "Run stopped (PID=$procId): $reason"
    }
    if ($DeskDiveExe -and (Test-Path $DeskDiveExe)) {
        Start-Process -FilePath $DeskDiveExe -ArgumentList "session","stop" -WindowStyle Hidden -ErrorAction SilentlyContinue
    }
}

# --- UI interactions ---
$DragBar.Add_MouseLeftButtonDown({ try { $win.DragMove() } catch {} })

$PromptBox.Add_TextChanged({
    $Placeholder.Visibility = if ([string]::IsNullOrEmpty($PromptBox.Text)) { "Visible" } else { "Collapsed" }
})

$BtnModel.Add_Click({
    $script:modelIndex = ($script:modelIndex + 1) % $Models.Count
    Update-ModelButton
    Save-Prefs
})

$BtnTts.Add_Click({
    $script:ttsEnabled = -not $script:ttsEnabled
    Update-TtsButton
    Save-Prefs
})

$BtnNewChat.Add_Click({
    $script:conversationId = $null
    $ResponseText.Text = "New conversation started. Previous context cleared."
    $ResponseMeta.Text = ""
    Set-HudVisualState "#38BDF8" "#7738BDF8" "New chat ready"
    $PromptBox.Focus() | Out-Null
})

$BtnDrawer.Add_Click({ Set-Drawer (-not $script:drawerOpen) })
$StatusText.Add_MouseLeftButtonUp({ Set-Drawer (-not $script:drawerOpen) })

$BtnCollapse.Add_Click({
    $script:isCollapsed = -not $script:isCollapsed
    if ($script:isCollapsed) {
        $InputRow.Visibility = "Collapsed"
        $ResponseDrawer.Visibility = "Collapsed"
        $win.Width = 340
        $BtnCollapse.Content = "+"
    } else {
        $InputRow.Visibility = "Visible"
        $win.Width = 600
        $BtnCollapse.Content = "-"
        if ($script:drawerOpen) { $ResponseDrawer.Visibility = "Visible" }
        $PromptBox.Focus() | Out-Null
    }
})

$BtnClose.Add_Click({
    $win.Hide()
})

$BtnMic.Add_Click({
    Show-AndFocusHud
    Start-Sleep -Milliseconds 80
    [SkydiveWin32]::TriggerVoiceTyping()
})

$BtnCopy.Add_Click({
    try { [System.Windows.Clipboard]::SetText($ResponseText.Text) } catch {}
    $BtnCopy.Content = "Copied!"
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(1200)
    $t.Add_Tick({ $BtnCopy.Content = "Copy"; $this.Stop() })
    $t.Start()
})

$BtnOpenLog.Add_Click({
    if (Test-Path $LogPath) { Start-Process notepad.exe $LogPath }
})

$BtnPause.Add_Click({
    Stop-CurrentRun "Stop button clicked"
    Set-HudVisualState "#94A3B8" "#6694A3B8" "Stopped by user"
})

# --- Dispatch task via agy --no-server --output-format stream-json ---
$sendAction = {
    try {
        $text = $PromptBox.Text.Trim()
        if ([string]::IsNullOrEmpty($text)) { return }

        if (-not $AgyExe -or -not (Test-Path $AgyExe)) {
            Set-HudVisualState "#F87171" "#88F87171" "agy.exe not found (run install.ps1)"
            $ResponseText.Text = "Could not find Antigravity CLI (agy.exe). Install Antigravity CLI, run 'agy' to sign in with your Google AI Pro account, and relaunch Gemini Skydive."
            Set-Drawer $true
            return
        }

        if ($script:history.Count -eq 0 -or $script:history[$script:history.Count - 1] -ne $text) {
            $script:history.Add($text)
        }
        $script:historyPos = $script:history.Count
        $PromptBox.Text = ""

        if ($null -ne $script:currentRun) {
            Stop-CurrentRun "Redirected by new prompt"
        }

        $tmp = $null
        while ($script:liveQueue.TryDequeue([ref]$tmp)) {}
        while ($script:errQueue.TryDequeue([ref]$tmp)) {}
        $script:livePhase = "Connecting to Gemini..."
        $script:streamedText = ""
        $script:finalResultText = $null
        $script:finalDurationSec = $null

        $modelId = $Models[$script:modelIndex].Id
        $BtnPause.Visibility = "Visible"
        Set-HudVisualState "#F59E0B" "#88F59E0B" "Connecting... (00:00)"
        Write-HudLog "Starting ($modelId, conv=$($script:conversationId)): $text"

        $fullPrompt = "[Skydive HUD] $text`n`n(Task sent by the user from Gemini Skydive HUD. Use the deskdive MCP to observe/act on screen or browser-cdp-safe for the default logged-in browser, following the skydive-desktop-operator skill. Action authorized directly via the HUD. Reply briefly and clearly in the same language as the user when done.)"
        $escapedPrompt = $fullPrompt.Replace('\', '\\').Replace('"', '\"').Replace("`r", "").Replace("`n", " ")

        $argList = "--no-server --model $modelId --output-format stream-json --print-timeout 180s --dangerously-skip-permissions"
        if ($script:conversationId) {
            $argList += " --conversation $($script:conversationId)"
        }
        $argList += " -p `"$escapedPrompt`""

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $AgyExe
        $psi.Arguments = $argList
        $psi.WorkingDirectory = $WorkDir
        $psi.UseShellExecute = $false
        $psi.RedirectStandardInput = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        $psi.CreateNoWindow = $true
        foreach ($k in @($psi.EnvironmentVariables.Keys)) {
            if ($k -match "^(ANTIGRAVITY_|AGY_|GEMINI_|T3_|T3CODE_|ELECTRON_RUN_AS_NODE|SSH_CONNECTION)") {
                $psi.EnvironmentVariables.Remove($k)
            }
        }

        $runner = New-Object SkydiveProcessRunner($psi)
        $script:liveQueue = $runner.OutQueue
        $script:errQueue = $runner.ErrQueue

        $script:currentRun = [PSCustomObject]@{
            Runner  = $runner
            Proc    = $runner.Proc
            Started = [DateTime]::UtcNow
            Model   = $Models[$script:modelIndex].Label
        }
    } catch {
        Write-HudLog "Failed to start agy: $($_.Exception.Message)"
        $BtnPause.Visibility = "Collapsed"
        Set-HudVisualState "#F87171" "#88F87171" "Launch error (click to inspect)"
        $ResponseText.Text = $_.Exception.Message
        Set-Drawer $true
    }
}

$BtnSend.Add_Click($sendAction)
$PromptBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        $_.Handled = $true
        & $sendAction
    } elseif ($_.Key -eq "Escape") {
        $_.Handled = $true
        if (-not [string]::IsNullOrEmpty($PromptBox.Text)) {
            $PromptBox.Text = ""
        } elseif ($script:drawerOpen) {
            Set-Drawer $false
        }
    } elseif ($_.Key -eq "Up" -and $script:history.Count -gt 0) {
        $_.Handled = $true
        if ($script:historyPos -gt 0) { $script:historyPos-- }
        $PromptBox.Text = $script:history[$script:historyPos]
        $PromptBox.CaretIndex = $PromptBox.Text.Length
    } elseif ($_.Key -eq "Down" -and $script:history.Count -gt 0) {
        $_.Handled = $true
        if ($script:historyPos -lt $script:history.Count - 1) {
            $script:historyPos++
            $PromptBox.Text = $script:history[$script:historyPos]
            $PromptBox.CaretIndex = $PromptBox.Text.Length
        } else {
            $script:historyPos = $script:history.Count
            $PromptBox.Text = ""
        }
    }
})

# --- Live NDJSON stream parsing + timer + breathing pulse ---
function Parse-StreamLine([string]$line) {
    if ([string]::IsNullOrWhiteSpace($line)) { return }
    try {
        $ev = $line | ConvertFrom-Json -ErrorAction Stop
        switch ($ev.event) {
            "init" {
                if ($ev.conversation_id) { $script:conversationId = $ev.conversation_id }
                $script:livePhase = "Thinking..."
            }
            "step_update" {
                $su = $ev.step_update
                if ($su.conversation_id) { $script:conversationId = $su.conversation_id }
                $st = [string]$su.step_type
                if ($su.text_delta) {
                    $script:streamedText += [string]$su.text_delta
                }
                if ($st -match "mcp|tool") {
                    $raw = ($su | ConvertTo-Json -Compress)
                    if ($raw -match "desktop_observe") { $script:livePhase = "Observing screen..." }
                    elseif ($raw -match "desktop_act") { $script:livePhase = "Acting on screen..." }
                    elseif ($raw -match "overlay_annotate") { $script:livePhase = "Annotating screen..." }
                    elseif ($raw -match "browser_") { $script:livePhase = "Working in browser..." }
                    else { $script:livePhase = "Running tool..." }
                } elseif ($st -match "command|terminal") {
                    $script:livePhase = "Running command..."
                } elseif ($st -match "agent_response") {
                    $script:livePhase = "Writing reply..."
                } elseif ($st -match "think|plan") {
                    $script:livePhase = "Reasoning..."
                }
            }
            "result" {
                if ($ev.result.conversation_id) { $script:conversationId = $ev.result.conversation_id }
                if ($ev.result.response) { $script:finalResultText = [string]$ev.result.response }
                if ($ev.result.duration_seconds) { $script:finalDurationSec = [double]$ev.result.duration_seconds }
            }
        }
    } catch {
        # Ignore occasional non-JSON output lines
    }
}

$pollTimer = New-Object System.Windows.Threading.DispatcherTimer
$pollTimer.Interval = [TimeSpan]::FromMilliseconds(180)
$pollTimer.Add_Tick({
    $line = $null
    while ($script:liveQueue.TryDequeue([ref]$line)) {
        Parse-StreamLine $line
    }

    if ($null -eq $script:currentRun) { return }
    $r = $script:currentRun
    $elapsed = [DateTime]::UtcNow - $r.Started
    $mmss = "{0:00}:{1:00}" -f [math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds

    $script:pulsePhase += 0.45
    $StatusDot.Opacity = 0.45 + 0.55 * (0.5 + 0.5 * [math]::Sin($script:pulsePhase))
    $StatusText.Text = "$($script:livePhase) ($mmss)"

    if ($r.Proc.HasExited) {
        Start-Sleep -Milliseconds 60
        while ($script:liveQueue.TryDequeue([ref]$line)) { Parse-StreamLine $line }
        $errLines = New-Object System.Collections.Generic.List[string]
        $el = $null
        while ($script:errQueue.TryDequeue([ref]$el)) { $errLines.Add($el) }

        $code = $r.Proc.ExitCode
        $modelLabel = $r.Model
        try { $r.Proc.Dispose() } catch {}
        $script:currentRun = $null
        $BtnPause.Visibility = "Collapsed"
        $StatusDot.Opacity = 1.0

        $reply = if ($script:finalResultText) { $script:finalResultText.Trim() } else { $script:streamedText.Trim() }
        $errText = ($errLines -join "`n").Trim()
        $durStr = if ($script:finalDurationSec) { "$([math]::Round($script:finalDurationSec, 1))s" } else { $mmss }

        Write-HudLog "agy exit=$code dur=$durStr reply=$($reply.Substring(0, [Math]::Min(240, $reply.Length))) err=$($errText.Substring(0, [Math]::Min(200, $errText.Length)))"

        if ($code -eq 0) {
            if (-not $reply) { $reply = "Done!" }
            $ResponseText.Text = $reply
            $convTag = if ($script:conversationId) { " · context active" } else { "" }
            $ResponseMeta.Text = "$modelLabel · $durStr$convTag"

            $short = ($reply -replace '\s+', ' ').Trim()
            if ($short.Length -gt 44) { $short = $short.Substring(0, 44) + "..." }
            Set-HudVisualState "#34D399" "#7734D399" "✓ $short"
            if ($reply.Length -gt 44) { Set-Drawer $true }
            Speak-Short $reply
        } else {
            $eMsg = if ($errText) { $errText } elseif ($reply) { $reply } else { "Unexpected failure (exit code $code)." }
            $ResponseText.Text = $eMsg
            $ResponseMeta.Text = "$modelLabel · error ($code) · $durStr"
            if ($eMsg -match "sign in|login") {
                Set-HudVisualState "#F87171" "#88F87171" "Sign in once: run 'agy' in terminal"
            } else {
                $shortErr = ($eMsg -replace '\s+', ' ').Trim()
                if ($shortErr.Length -gt 42) { $shortErr = $shortErr.Substring(0, 42) + "..." }
                Set-HudVisualState "#F87171" "#88F87171" "Error: $shortErr"
            }
            Set-Drawer $true
        }
    }
})
$pollTimer.Start()

# --- System Tray Icon ---
$tray = New-Object System.Windows.Forms.NotifyIcon
$bmp = New-Object System.Drawing.Bitmap(16, 16)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.Clear([System.Drawing.Color]::Transparent)
$g.FillEllipse([System.Drawing.Brushes]::DeepSkyBlue, 1, 1, 14, 14)
$g.FillEllipse([System.Drawing.Brushes]::White, 5, 5, 6, 6)
$g.Dispose()
$tray.Icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
$tray.Text = "Gemini Skydive (Alt+Shift+Space)"
$tray.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miShow    = $menu.Items.Add("Show / Focus Skydive (Alt+Shift+Space)")
$miNew     = $menu.Items.Add("New chat (clear context)")
$miStop    = $menu.Items.Add("Stop active task (Alt+Shift+X)")
$menu.Items.Add("-") | Out-Null
$miBrowser = $menu.Items.Add("Launch default browser with safe CDP (port 9222)")
$miLog     = $menu.Items.Add("Open log (hud.log)")
$menu.Items.Add("-") | Out-Null
$miQuit    = $menu.Items.Add("Quit Gemini Skydive")

$miShow.Add_Click({ $win.Dispatcher.Invoke([action]{ Show-AndFocusHud }) })
$miNew.Add_Click({ $win.Dispatcher.Invoke([action]{ $BtnNewChat.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }) })
$miStop.Add_Click({ $win.Dispatcher.Invoke([action]{ Stop-CurrentRun "Tray menu"; Set-HudVisualState "#94A3B8" "#6694A3B8" "Stopped" }) })
$miBrowser.Add_Click({
    if (Test-Path $BrowserScript) {
        Start-Process powershell.exe -ArgumentList "-NoProfile","-ExecutionPolicy","Bypass","-File","`"$BrowserScript`"","-CloseFirst"
    }
})
$miLog.Add_Click({ if (Test-Path $LogPath) { Start-Process notepad.exe $LogPath } })
$miQuit.Add_Click({
    $win.Dispatcher.Invoke([action]{
        Stop-CurrentRun "Tray quit"
        $win.Close()
    })
})

$tray.ContextMenuStrip = $menu
$tray.Add_MouseClick({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        $win.Dispatcher.Invoke([action]{
            if ($win.Visibility -eq "Visible") { $win.Hide() } else { Show-AndFocusHud }
        })
    }
})

# --- Global Hotkeys via HwndSource ---
$script:hwndSource = $null
$HOTKEY_SUMMON = 9001
$HOTKEY_STOP   = 9002

$win.Add_SourceInitialized({
    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
    $script:hwndSource = [System.Windows.Interop.HwndSource]::FromHwnd($hwnd)
    $script:hwndSource.AddHook({
        param([IntPtr]$h, [int]$msg, [IntPtr]$wParam, [IntPtr]$lParam, [ref]$handled)
        if ($msg -eq [SkydiveWin32]::WM_HOTKEY) {
            $id = $wParam.ToInt32()
            if ($id -eq $HOTKEY_SUMMON) {
                Show-AndFocusHud
                $handled.Value = $true
            } elseif ($id -eq $HOTKEY_STOP) {
                Stop-CurrentRun "Global hotkey Alt+Shift+X"
                Set-HudVisualState "#F87171" "#88F87171" "Emergency stop (Alt+Shift+X)"
                $handled.Value = $true
            }
        }
        return [IntPtr]::Zero
    })
    [SkydiveWin32]::RegisterHotKey($hwnd, $HOTKEY_SUMMON, ([SkydiveWin32]::MOD_ALT -bor [SkydiveWin32]::MOD_SHIFT -bor [SkydiveWin32]::MOD_NOREPEAT), 0x20) | Out-Null
    [SkydiveWin32]::RegisterHotKey($hwnd, $HOTKEY_STOP, ([SkydiveWin32]::MOD_ALT -bor [SkydiveWin32]::MOD_SHIFT -bor [SkydiveWin32]::MOD_NOREPEAT), 0x58) | Out-Null
})

$win.Add_Closed({
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
        [SkydiveWin32]::UnregisterHotKey($hwnd, $HOTKEY_SUMMON) | Out-Null
        [SkydiveWin32]::UnregisterHotKey($hwnd, $HOTKEY_STOP) | Out-Null
    } catch {}
    try { $tray.Visible = $false; $tray.Dispose() } catch {}
    try { $script:SingleInstanceMutex.ReleaseMutex(); $script:SingleInstanceMutex.Dispose() } catch {}
})

Write-HudLog "Gemini Skydive HUD v6.0 started. agy=$AgyExe deskdive=$DeskDiveExe"
$win.Add_ContentRendered({ $PromptBox.Focus() | Out-Null })
$win.ShowDialog() | Out-Null
