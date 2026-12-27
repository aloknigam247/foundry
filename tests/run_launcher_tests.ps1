$ErrorActionPreference = "Stop"
Import-Module Pester -MinimumVersion 5.0

$configuration = New-PesterConfiguration
$configuration.Output.Verbosity = "Detailed"
$configuration.Run.Exit = $true
$configuration.Run.Path = Join-Path $PSScriptRoot "foundry.Tests.ps1"

Invoke-Pester -Configuration $configuration
