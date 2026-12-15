$ErrorActionPreference = "Stop"

$statusDirectory = Join-Path $PSScriptRoot "tmp"
$statusPath = Join-Path $statusDirectory "foundry_status.txt"
$statusLiteral = "'" + $statusPath.Replace("'", "''") + "'"

$prompt = @(
    "Use the installed fix-issue skill in this Foundry checkout. Select an eligible issue if none is specified."
    "For this standalone run, ask me directly with ask_user to approve the plan before editing and the fix before"
    "opening a PR; do not route these gates through a coordinator. Follow the skill's remaining workflow."
) -join " "

$prompt += @"

Your first action is to report selecting with this exact PowerShell command:
Set-Content -LiteralPath $statusLiteral -Encoding utf8 -ErrorAction Stop -Value 'selecting'
Reuse this command, replacing only the value with one line. Prefix the stage with #<issue> as soon as known
(also update selecting), e.g. #4 plan-approval. Escape apostrophes by doubling them.
Report before each stage's first action, including on re-entry, and before asking for approval.
Never skip, answer, reorder or reroute an ask_user gate.

launched: already written by the launcher
selecting: choosing the issue and pulling its details and dependencies
planning: reproducing, researching and drafting the plan
plan-review: every plan review run, including after edits
plan-approval: presenting the plan and waiting for acceptance
implementing: branch setup and code changes, including requested changes
validating: running tests, verifying the fix and committing
code-review: each required repository code review except the empty-branch probe; return to the active stage afterward
fix-approval: presenting the fix and waiting for acceptance
pr-raised: immediately after gh pr create or before checks on a continued PR; fixing checks and review feedback
awaiting-merge: handing off and waiting for merge, not monitor registration
post-merge: syncing, re-verifying and cleanup, including the cleanup confirmation wait
completed: after cleanup
stopped: <reason> on any early exit, including no issue, rejection, abandonment or PR closed unmerged

If any report fails, pause issue work and use ask_user to show the error and offer retry or stop.
Resume only after the retried report succeeds. On stop, cancel this run's active monitor by ID if present and end work.
Copy this reporting command with its absolute path, line format, stage timings and failure rule into the merge-monitor
prompt. Routine ticks preserve the current stage; report only actual transitions. Before reusing a monitor verify
the same path and reporting rules; if incompatible or unverifiable, pause and ask_user without creating a duplicate.
"@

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

[void][IO.Directory]::CreateDirectory($statusDirectory)
Set-Content -LiteralPath $statusPath -Encoding utf8 -Value "launched"
try {
    wt.exe -w new pwsh -NoProfile -NoExit -EncodedCommand $encodedCommand | Out-Host
    $dispatchExitCode = $LASTEXITCODE
    if ($dispatchExitCode -ne 0) {
        throw "Windows Terminal failed to launch the Copilot session (exit code $dispatchExitCode)."
    }
} catch {
    try {
        Set-Content -LiteralPath $statusPath -Encoding utf8 -Value "stopped: Windows Terminal failed to launch"
    } catch {
        Write-Warning "Cannot report launch failure: $_"
    }
    throw
}

Write-Output $sessionId
