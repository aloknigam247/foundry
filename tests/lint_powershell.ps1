#Requires -Modules PSScriptAnalyzer
$ErrorActionPreference = "Stop"

$root = Split-Path $PSScriptRoot -Parent
$settings = Join-Path $root "PSScriptAnalyzerSettings.psd1"

$files = @(git -C $root ls-files --cached --others --exclude-standard "*.ps1" "*.psd1")
if ($LASTEXITCODE -ne 0) {
    throw "git ls-files failed (exit code $LASTEXITCODE)."
}

$records = @($files | ForEach-Object { Invoke-ScriptAnalyzer -Path (Join-Path $root $_) -Settings $settings })
$records | Format-Table -AutoSize -Wrap
if ($records.Count) {
    Write-Output "PSScriptAnalyzer reported $($records.Count) record(s)."
    exit 1
}
Write-Output "PSScriptAnalyzer reported no records in $($files.Count) file(s)."
exit 0
