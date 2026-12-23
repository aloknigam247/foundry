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
$resolveQuery = 'mutation($threadId:ID!){resolveReviewThread(input:{threadId:$threadId}){thread{isResolved}}}'
$settingQuery = 'query($owner:String!,$name:String!){repository(owner:$owner,name:$name){autoMergeAllowed}}'
$threadsQuery = 'query($owner:String!,$name:String!,$number:Int!,$endCursor:String){repository(owner:$owner,' +
    'name:$name){pullRequest(number:$number){reviewThreads(first:100,after:$endCursor){nodes{id isResolved ' +
    'isOutdated comments(first:1){nodes{databaseId path}}}pageInfo{hasNextPage endCursor}}}}}'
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
Gh -GhArguments '<JSON array of strings>' runs one allowlisted gh command as dotfoundry[bot] for the active origin
and returns gh's output and exit code, e.g. -GhArguments '["pr","view","25","--json","state,url"]'. Add
-Head <expected-head-sha> for pr create, replies, thread resolution and enabling auto-merge. Valid parameters:
-Action, -Branch, -ExpectedTip, -GhArguments, -Head, -MessageFile, -Worktree; PowerShell parameter errors exit 1
before gh runs. Exit 64 with a foundry: message is a helper refusal, not a gh result. Never pass --repo or -R.
<origin> is the owner/repo from Check; <owner> and <repo> are its parts. Allowed gh arguments, in this order:
pr list --state open --search "<issue> in:body" --json number,title,url,headRefName,headRefOid
pr create --base <default-branch> --head <branch> --title <title> --body-file <absolute-path>
pr view <pr> --json <distinct subset of autoMergeRequest,baseRefName,headRefName,headRefOid,mergeCommit,mergedAt,
reviewDecision,state,statusCheckRollup,url>
pr checks <pr> --watch --interval 30
run list --commit <sha> --json attempt,conclusion,databaseId,event,headBranch,headSha,name,status,url,workflowName
run list --branch <default-branch> --limit 5 --json <the same run fields>
run view <run-id> --log-failed
api --paginate --slurp repos/<origin>/issues/<pr>/comments, and the same for pulls/<pr>/comments and pulls/<pr>/reviews
api --paginate repos/<origin>/rules/branches/<default-branch>
api repos/<origin>/branches/<default-branch>
api --method POST repos/<origin>/pulls/<pr>/comments/<comment-id>/replies -F body=@<absolute-path>
pr merge <pr> --disable-auto
pr merge <pr> --auto --squash --match-head-commit <head-sha>
Review threads: api graphql --paginate --slurp -f query=<threads> -f owner=<owner> -f name=<repo> -F number=<pr>
Resolve a thread: api graphql -f query=<resolve> -f threadId=<thread-id>
Auto-merge setting: api graphql -f query=<setting> -f owner=<owner> -f name=<repo>
Each query=<name> argument is query= followed by this exact text:
threads: $threadsQuery
resolve: $resolveQuery
setting: $settingQuery
Read workflow trigger files locally from .github/workflows in the worktree and origin/<default-branch>.
Classic branch protection is unreadable, so keep auto-merge off unless the setting query returns
autoMergeAllowed true and rulesets prove required human approval and conversation resolution.
Use pr view for monitor status.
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
