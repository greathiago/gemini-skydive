<#
.SYNOPSIS
  Zero-footprint Windows SAPI text-to-speech helper (System.Speech).
  Speaks short status updates using the system's installed voice.
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Text,
    [int]$Rate = 1
)

Add-Type -AssemblyName System.Speech
$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
$synth.Rate = $Rate
$synth.Speak($Text)
$synth.Dispose()
