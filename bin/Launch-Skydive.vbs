' Launch-Skydive.vbs: Launches Gemini Skydive HUD silently without flashing a PowerShell console window
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
hudPath = fso.BuildPath(scriptDir, "skydive-hud.ps1")
cmd = "powershell.exe -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & hudPath & """"
sh.Run cmd, 0, False
