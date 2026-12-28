package main

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

// Fixed scripts only. Speech text goes to stdin as data, never into PowerShell source.
const header = `
$ErrorActionPreference='Stop'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName System.Speech
`
const dictate = header + `
$installed = [System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers()
$culture = [System.Globalization.CultureInfo]::CurrentCulture
$info = $installed | Where-Object { $_.Culture.Name -eq $culture.Name } | Select-Object -First 1
if ($null -eq $info) {
    $info = $installed | Where-Object { $_.Culture.TwoLetterISOLanguageName -eq $culture.TwoLetterISOLanguageName } | Select-Object -First 1
}
if ($null -eq $info) { $info = $installed | Select-Object -First 1 }
if ($null -eq $info) { exit 1 }
$engine = [System.Speech.Recognition.SpeechRecognitionEngine]::new($info)
try {
    $engine.LoadGrammar([System.Speech.Recognition.DictationGrammar]::new())
    $engine.SetInputToDefaultAudioDevice()
    $result = $engine.Recognize([TimeSpan]::FromSeconds(7))
    if ($null -ne $result) { [Console]::Write($result.Text) }
} finally { $engine.Dispose() }
`
const readAloud = header + `
$synth = [System.Speech.Synthesis.SpeechSynthesizer]::new()
try {
    $synth.SetOutputToDefaultAudioDevice()
    $text = [Console]::In.ReadToEnd()
    $language = [System.Globalization.CultureInfo]::CurrentCulture.TwoLetterISOLanguageName
    if ($text -match '[\u0400-\u04ff]') { $language = 'ru' }
    elseif ($text -match '^[\x00-\x7f]+$') { $language = 'en' }
    $voice = $synth.GetInstalledVoices() | Where-Object { $_.Enabled -and $_.VoiceInfo.Culture.TwoLetterISOLanguageName -eq $language } | Select-Object -First 1
    if ($null -ne $voice) { $synth.SelectVoice($voice.VoiceInfo.Name) }
    $synth.Speak($text)
} finally { $synth.Dispose() }
`

func localSpeech(ctx context.Context, listen bool, text string) string {
	program := readAloud
	if listen {
		program = dictate
	}
	shell := filepath.Join(os.Getenv("SystemRoot"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
	cmd := exec.CommandContext(ctx, shell, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", program)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	cmd.Stdin = strings.NewReader(text)
	out, err := cmd.Output()
	if err != nil || len(out) > 2000 {
		return ""
	}
	return strings.TrimSpace(string(out))
}
