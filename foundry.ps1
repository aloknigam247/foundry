$ErrorActionPreference = "Stop"

$prompt = @(
    "Use the installed fix-issue skill in this Foundry checkout. Select an eligible issue if none is specified."
    "For this standalone run, ask me directly with ask_user to approve the plan before editing and the fix before"
    "opening a PR; do not route these gates through a coordinator. Follow the skill's remaining workflow."
) -join " "

$callerDirectory = (Get-Location).Path
$sessionId = [guid]::NewGuid().ToString()

$directoryLiteral = "'" + $callerDirectory.Replace("'", "''") + "'"
$promptLiteral = "'" + $prompt.Replace("'", "''") + "'"
$sessionLiteral = "'" + $sessionId + "'"
$childCommand = "`$directory = $directoryLiteral; " +
    "`$sessionId = $sessionLiteral; " +
    "`$prompt = $promptLiteral; " +
    "& copilot -C `$directory --session-id `$sessionId --model auto --interactive `$prompt"
$encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($childCommand))

wt.exe -w new pwsh -NoProfile -NoExit -EncodedCommand $encodedCommand | Out-Host
$dispatchExitCode = $LASTEXITCODE
if ($dispatchExitCode -ne 0) {
    throw "Windows Terminal failed to launch the Copilot session (exit code $dispatchExitCode)."
}

Write-Output $sessionId
