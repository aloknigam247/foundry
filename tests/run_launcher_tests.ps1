$ErrorActionPreference = "Stop"
Import-Module Pester -MinimumVersion 5.0

$root = Split-Path $PSScriptRoot -Parent
$coveragePath = Join-Path ([IO.Path]::GetTempPath()) "foundry_coverage_$([guid]::NewGuid()).xml"

$configuration = New-PesterConfiguration
$configuration.CodeCoverage.Enabled = $true
$configuration.CodeCoverage.OutputPath = $coveragePath
$configuration.CodeCoverage.Path = Join-Path $root "foundry.ps1"
$configuration.Output.Verbosity = "Detailed"
$configuration.Run.Exit = $true
$configuration.Run.Path = Join-Path $PSScriptRoot "foundry.Tests.ps1"

try {
    Invoke-Pester -Configuration $configuration
    $line = ([xml](Get-Content -LiteralPath $coveragePath -Raw)).SelectNodes("//sourcefile") |
        Where-Object { (Split-Path $_.name -Leaf) -eq "foundry.ps1" } |
        ForEach-Object { $_.SelectSingleNode("counter[@type='LINE']") }
} finally {
    Remove-Item -LiteralPath $coveragePath -ErrorAction Ignore
}

if (@($line).Count -ne 1) {
    Write-Error "No line coverage was reported for foundry.ps1." -ErrorAction Continue
    exit 1
}
$covered = [int]$line.covered
$total = $covered + [int]$line.missed
$percent = [math]::Round(100 * $covered / $total, 1)

Write-Output "foundry.ps1 line coverage: $covered of $total lines ($percent%)"
if ($env:GITHUB_STEP_SUMMARY) {
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @(
        ""
        "| File | Covered lines | Total lines | Coverage |"
        "| --- | ---: | ---: | ---: |"
        "| foundry.ps1 | $covered | $total | $percent% |"
    )
}
