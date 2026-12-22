$ErrorActionPreference = "Stop"

$callerDirectory = (Get-Location).Path
$helper = Join-Path $PSScriptRoot "foundry_app.ps1"
$sessionId = [guid]::NewGuid().ToString()
$statusDirectory = Join-Path $PSScriptRoot "tmp"
$statusPath = Join-Path $statusDirectory "foundry_status.txt"
$statusLiteral = "'" + $statusPath.Replace("'", "''") + "'"

[void][IO.Directory]::CreateDirectory($statusDirectory)
Set-Content -LiteralPath $statusPath -Encoding utf8 -Value "launched"
try {
    & pwsh -NoProfile -NonInteractive -File $helper -Action Check -Worktree $callerDirectory | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Check the dotFoundry setup and the caller's origin."
    }
} catch {
    Set-Content -LiteralPath $statusPath -Encoding utf8 -Value "stopped: dotFoundry preflight failed"
    throw
}

$helperLiteral = "'" + $helper.Replace("'", "''") + "'"
$prompt = @(
    "Use the installed fix-issue skill in the caller's checkout."
    "Select an eligible issue if none is specified."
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

In session $sessionId, set `$wt to the absolute path of the active worktree for each operation, including on resume.
Use its current origin. Treat paths as literal data. Run this check on resume or when switching worktrees:
pwsh -NoProfile -NonInteractive -File $helperLiteral -Worktree `$wt -Action Check
Copy these helper instructions into the merge monitor. Before reuse match session, helper, PR and reporting rules;
pause with ask_user on any mismatch or uncertainty without creating another monitor.

Override the skill's direct commands: ONLY use this helper, replacing Check with the actions below, for every
commit, push, PR operation, CI/review fix and remote branch deletion. Never use personal fallback, read secrets,
or change shared settings. Stop on failure and explain the remedy. Keep the skill's approval and GitHub gates.
Commit -MessageFile <absolute-path> verifies dotfoundry[bot] author and committer before and after each commit.
Push -Branch <branch> -Head <verified-sha> (add -ExpectedTip <previous-remote-sha> only for an existing branch).
DeleteBranch -Branch <branch> -Head <confirmed-remote-sha> only at approved cleanup.
PullRequest -Operation List -Issue <issue> or Create -Branch <branch> -Head <sha> -Base <base> -Title <title>
-BodyFile <absolute-path>. Otherwise supply -Number <pr> -Branch <branch> -Head <sha> and -Operation View, Checks,
Feedback, DisableAuto, EnableAuto, Reply (-CommentId <id> -BodyFile <path>) or Resolve (-ThreadId <id>).
Use View for monitor status. Do not enable auto-merge until all required gates are confirmed.
"@

$directoryLiteral = "'" + $callerDirectory.Replace("'", "''") + "'"
$promptLiteral = "'" + $prompt.Replace("'", "''") + "'"
$sessionLiteral = "'" + $sessionId + "'"
$childCommand = "`$directory = $directoryLiteral; " +
    "`$sessionId = $sessionLiteral; " +
    "`$prompt = $promptLiteral; " +
    "& copilot -C `$directory --session-id `$sessionId --model auto --interactive `$prompt"
$encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($childCommand))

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
