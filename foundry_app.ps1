#requires -Version 7.2
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)]
    [ValidateSet("Bind", "Check", "Commit", "DeleteBranch", "PullRequest", "Push")]
    [string]$Action,
    [string]$Base,
    [string]$BodyFile,
    [string]$Branch,
    [long]$CommentId,
    [string]$CommonDirectory,
    [ValidatePattern("^[0-9a-f]{40}$")]
    [string]$ExpectedTip,
    [ValidatePattern("^[0-9a-f]{40}$")]
    [string]$Head,
    [int]$Issue,
    [string]$MessageFile,
    [int]$Number,
    [ValidateSet("Checks", "Create", "DisableAuto", "EnableAuto", "Feedback", "List", "Reply", "Resolve", "View")]
    [string]$Operation,
    [string]$Repository,
    [long]$RepositoryId,
    [string]$ThreadId,
    [string]$Title,
    [Parameter(Mandatory)]
    [string]$Worktree
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

function Invoke-LocalGit {
    $result = & git.exe -C $Worktree @args 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Git $($args[0]) failed. Check the worktree, refs, staged changes and hooks."
    }
    $result
}

function Get-Origin {
    $urls = @(
        Invoke-LocalGit remote get-url --all origin
        Invoke-LocalGit remote get-url --push --all origin
    )
    if ($urls.Count -ne 2 -or $urls[0] -ine $urls[1] -or
        $urls[0] -notmatch '^https://github\.com/([a-z0-9-]+/[a-z0-9_.-]+?)(?:\.git)?$') {
        throw "Use one matching HTTPS github.com origin for fetch and push, without embedded credentials."
    }
    $name = $Matches[1]
    if ((Invoke-LocalGit ls-remote --get-url "https://github.com/$name.git") -cne "https://github.com/$name.git") {
        throw "Remove URL rewrites for the target HTTPS repository."
    }
    if (($env:GH_HOST -and $env:GH_HOST -ne "github.com") -or
        ($env:GH_REPO -and $env:GH_REPO -ne $name -and $env:GH_REPO -ne "github.com/$name")) {
        throw "Remove conflicting GH_HOST or GH_REPO settings before running Foundry."
    }
    $name
}

function ConvertTo-Base64Url([byte[]]$Bytes) {
    [Convert]::ToBase64String($Bytes).TrimEnd("=").Replace("+", "-").Replace("/", "_")
}

function New-AppJwt {
    if (!$env:XDG_CONFIG_HOME -or ![IO.Path]::IsPathFullyQualified($env:XDG_CONFIG_HOME)) {
        throw "Set XDG_CONFIG_HOME to an absolute directory outside Git."
    }
    $file = Join-Path $env:XDG_CONFIG_HOME "foundry\config.json"
    try {
        $config = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    } catch {
        throw "Create a valid XDG_CONFIG_HOME\foundry\config.json with appId and privateKeyPath."
    }
    if ($config.appId -notmatch '^[1-9][0-9]*$' -or !$config.privateKeyPath -or
        ![IO.Path]::IsPathFullyQualified($config.privateKeyPath)) {
        throw "Set appId and the absolute GitHub App PEM privateKeyPath in XDG_CONFIG_HOME\foundry\config.json."
    }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $claims = @{ exp = $now + 540; iat = $now - 60; iss = "$($config.appId)" } | ConvertTo-Json -Compress
    $header = ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes('{"alg":"RS256","typ":"JWT"}'))
    $payload = ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes($claims))
    $data = [Text.Encoding]::ASCII.GetBytes("$header.$payload")
    $rsa = [Security.Cryptography.RSA]::Create()
    try {
        $rsa.ImportFromPem([IO.File]::ReadAllText($config.privateKeyPath))
        $signature = $rsa.SignData($data, [Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        "$header.$payload.$(ConvertTo-Base64Url $signature)"
    } catch {
        throw "Check that privateKeyPath points to the readable dotFoundry RSA private key in PEM format."
    } finally {
        $rsa.Dispose()
    }
}

function Invoke-GitHub([string]$Path, [string]$Access, [hashtable]$Data) {
    $request = @{
        Headers = @{
            Accept = "application/vnd.github+json"
            Authorization = "Bearer $Access"
            "X-GitHub-Api-Version" = "2022-11-28"
        }
        MaximumRedirection = 0
        Uri = "https://api.github.com/$Path"
    }
    if ($Data) {
        $request.Body = $Data | ConvertTo-Json -Compress -Depth 8
        $request.ContentType = "application/json"
        $request.Method = "POST"
    }
    try {
        Invoke-RestMethod @request -Verbose:$false -Debug:$false
    } catch {
        $status = [int]$_.Exception.Response.StatusCode
        throw "GitHub request failed (HTTP $status). Check App ID, PEM, installation, permissions and target."
    }
}

function New-RepositoryAccess([hashtable]$Permissions) {
    $Permissions.metadata = "read"
    foreach ($entry in $Permissions.GetEnumerator()) {
        $grant = $installation.permissions.($entry.Key)
        if ($grant -ne "write" -and $grant -ne $entry.Value) {
            throw "Grant dotFoundry $($entry.Key): $($entry.Value) access on the target installation."
        }
    }
    $body = @{ permissions = $Permissions }
    if ($Action -eq "Bind") {
        $body.repositories = @($origin.Split("/")[1])
    } else {
        $body.repository_ids = @($RepositoryId)
    }
    $access = Invoke-GitHub "app/installations/$($installation.id)/access_tokens" $jwt $body
    if (!$access.token -or !$access.expires_at -or [DateTimeOffset]$access.expires_at -le [DateTimeOffset]::UtcNow -or
        $access.repositories.Count -ne 1 -or $access.repositories[0].full_name -ne $origin -or
        !$access.repositories[0].id -or ($Action -ne "Bind" -and $access.repositories[0].id -ne $RepositoryId)) {
        throw "App access is expired or does not match the original repository. Check the installation and origin."
    }
    foreach ($key in @($Permissions.Keys) + @($access.permissions.PSObject.Properties.Name)) {
        if (!$Permissions[$key] -or $access.permissions.$key -ne $Permissions[$key]) {
            throw "Unexpected App access. Check the installation's repository permissions."
        }
    }
    $access
}

function Assert-Branch([string]$Name) {
    if (!$Name -or $Name.StartsWith("-") -or $Name.Contains(":")) {
        throw "Supply an explicit local branch name."
    }
    Invoke-LocalGit check-ref-format "refs/heads/$Name"
}

function Assert-Identity([string[]]$Range) {
    $actual = @(Invoke-LocalGit log --no-show-signature "--format=%an <%ae>%n%cn <%ce>" @Range)
    if (!$actual.Count -or @($actual | Where-Object { $_ -cne $identity }).Count) {
        throw "Commit attribution mismatch. Inspect author and committer before pushing; do not rewrite automatically."
    }
}

function New-BotCommit {
    if (!$MessageFile -or ![IO.Path]::IsPathFullyQualified($MessageFile) -or ![IO.File]::Exists($MessageFile)) {
        throw "Provide an absolute commit message file."
    }
    $env:GIT_AUTHOR_EMAIL = $env:GIT_COMMITTER_EMAIL = $email
    $env:GIT_AUTHOR_NAME = $env:GIT_COMMITTER_NAME = $login
    foreach ($field in "GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT") {
        $value = Invoke-LocalGit var $field
        if (!$value.StartsWith("$identity ", [StringComparison]::Ordinal)) {
            throw "Git $field does not match the verified bot. Check Git identity overrides."
        }
        Write-Output "$field $value"
    }
    Invoke-LocalGit commit -F $MessageFile
    Invoke-LocalGit show -s --format=fuller HEAD
    Assert-Identity "HEAD^!"
}

function Invoke-Gh([string[]]$Arguments, [string]$Access) {
    $info = [Diagnostics.ProcessStartInfo]::new("gh.exe")
    $info.UseShellExecute = $false
    $info.WorkingDirectory = $Worktree
    $info.RedirectStandardError = $true
    $info.RedirectStandardOutput = $true
    foreach ($arg in $Arguments) { $info.ArgumentList.Add($arg) }
    $info.Environment["GH_PROMPT_DISABLED"] = "1"
    $info.Environment["GH_TOKEN"] = $Access
    $info.Environment["GH_CONFIG_DIR"] = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
    $child = [Diagnostics.Process]::Start($info)
    try {
        $errors = $child.StandardError.ReadToEndAsync()
        $output = $child.StandardOutput.ReadToEndAsync()
        $child.WaitForExit()
        if ($child.ExitCode -ne 0 -or $output.Result.Contains($Access)) {
            throw "GitHub CLI failed. Check App grants, branch protection, PR head and checks before retrying."
        }
        $output.Result.TrimEnd()
    } finally {
        $child.Dispose()
    }
}

function Invoke-PullRequest {
    $permissions = @{ pull_requests = "read" }
    if ($Operation -eq "List") {
        if ($Issue -lt 1) { throw "Specify a positive issue number." }
        $arguments = "pr", "list", "--state", "open", "--search", "$Issue in:body", "--json",
            "number,title,url,headRefName,headRefOid"
    } else {
        Assert-Branch $Branch
        if (!$Head -or !$Operation) { throw "Specify the expected PR head SHA and operation." }
        if ($Operation -eq "Create") {
            Assert-Branch $Base
            if (!$Title -or ![IO.Path]::IsPathFullyQualified($BodyFile) -or ![IO.File]::Exists($BodyFile)) {
                throw "Supply a PR title and absolute body file."
            }
            $permissions.contents = "read"
            $permissions.pull_requests = "write"
            $arguments = "pr", "create", "--base", $Base, "--head", $Branch, "--title", $Title, "--body-file", $BodyFile
        } elseif ($Number -lt 1) {
            throw "Specify a positive PR number."
        }
    }
    switch ($Operation) {
        "Checks" {
            $permissions.checks = "read"
            $permissions.statuses = "read"
            $arguments = "pr", "checks", "$Number", "--watch", "--interval", "30"
        }
        { $_ -in "DisableAuto", "EnableAuto" } {
            $permissions.contents = "write"
            $permissions.pull_requests = "write"
            $arguments = "pr", "merge", "$Number"
            if ($Operation -eq "DisableAuto") {
                $arguments += "--disable-auto"
            } else {
                $arguments += "--auto", "--squash", "--match-head-commit", $Head
            }
        }
        "Feedback" { $permissions.issues = "read" }
        { $_ -in "Reply", "Resolve" } { $permissions.pull_requests = "write" }
        "View" {
            $permissions.checks = "read"
            $permissions.statuses = "read"
            $fields = "autoMergeRequest,headRefOid,mergeCommit,mergedAt,reviewDecision,state,statusCheckRollup,url"
            $arguments = "pr", "view", "$Number", "--json", $fields
        }
    }
    $access = (New-RepositoryAccess $permissions).token
    if ($Operation -eq "Create") {
        if ((Invoke-GitHub "repos/$origin/git/ref/heads/$Branch" $access).object.sha -ne $Head) {
            throw "Remote branch changed. Verify the accepted head before creating the PR."
        }
    } elseif ($Operation -ne "List") {
        $pr = Invoke-GitHub "repos/$origin/pulls/$Number" $access
        if ($pr.head.repo.id -ne $RepositoryId -or $pr.head.ref -cne $Branch -or $pr.base.repo.id -ne $RepositoryId) {
            throw "PR repository or branch mismatch. Check the original PR binding."
        }
        if ($Operation -notin "DisableAuto", "View" -and ($pr.head.sha -ne $Head -or $pr.state -ne "open")) {
            throw "PR closed or head changed. Read View and resolve the change before continuing."
        }
    }
    if ($Operation -eq "Reply") {
        if ($CommentId -lt 1 -or ![IO.Path]::IsPathFullyQualified($BodyFile)) {
            throw "Provide the review comment ID and absolute reply file."
        }
        $comment = Invoke-GitHub "repos/$origin/pulls/comments/$CommentId" $access
        if ($comment.pull_request_url -ne $pr.url) { throw "Review comment belongs to another PR." }
        $body = @{ body = [IO.File]::ReadAllText($BodyFile) }
        (Invoke-GitHub "repos/$origin/pulls/$Number/comments/$CommentId/replies" $access $body).html_url
        return
    }
    if ($Operation -in "Feedback", "Resolve") {
        $query = @'
query($id:ID!, $cursor:String) {
  node(id:$id) { ... on PullRequest {
    reviewThreads(first:100, after:$cursor) {
      nodes { id isResolved isOutdated comments(first:1) { nodes { databaseId path } } }
      pageInfo { hasNextPage endCursor }
    }
  } }
}
'@
        $threads = @()
        $variables = @{ id = $pr.node_id }
        do {
            $response = Invoke-GitHub graphql $access @{ query = $query; variables = $variables }
            $page = $response.data.node.reviewThreads
            if ($response.errors -or !$page) { throw "Cannot verify PR review threads. Check App permissions." }
            $threads += $page.nodes
            $variables.cursor = $page.pageInfo.endCursor
        } while ($page.pageInfo.hasNextPage)
        if ($Operation -eq "Resolve") {
            if (!$ThreadId -or $ThreadId -cnotin $threads.id) { throw "Unknown thread for this PR." }
            $mutation = 'mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}'
            $result = Invoke-GitHub graphql $access @{ query = $mutation; variables = @{ id = $ThreadId } }
            if ($result.errors -or !$result.data.resolveReviewThread.thread.isResolved) {
                throw "Thread not resolved. Check App permissions and the PR."
            }
            return "Resolved $ThreadId"
        }
        $feedback = @{ threads = $threads }
        foreach ($path in "issues/$Number/comments", "pulls/$Number/comments", "pulls/$Number/reviews") {
            $json = Invoke-Gh @("api", "--paginate", "--slurp", "repos/$origin/$path") $access
            $feedback[$path] = $json | ConvertFrom-Json -NoEnumerate
        }
        return $feedback | ConvertTo-Json -Depth 32
    }
    Invoke-Gh ($arguments + @("--repo", $origin)) $access
}

function Send-GitRef([string]$RefSpec, [string]$Lease, [string]$Access) {
    # Git invokes its credential helper separately. Keep the token out of Git's arguments and hook environment.
    $client = @'
& {
    param($operation)
    if ($operation -ne "get") { return }
    $request = [Console]::In.ReadToEnd() -split "\r?\n"
    if ("protocol=https" -notin $request -or "host=github.com" -notin $request -or
        "path=$env:FOUNDRY_GIT_PATH" -notin $request) { exit 1 }
    $pipe = [IO.Pipes.NamedPipeClientStream]::new(".", $env:FOUNDRY_GIT_PIPE, "In")
    try {
        $pipe.Connect(5000)
        [Console]::WriteLine("username=x-access-token")
        [Console]::WriteLine("password=" + [IO.StreamReader]::new($pipe).ReadLine())
    } finally {
        $pipe.Dispose()
    }
}
'@
    $env:FOUNDRY_GIT_PATH = "$origin.git"
    $env:FOUNDRY_GIT_PIPE = [guid]::NewGuid().ToString()
    $env:GIT_TERMINAL_PROMPT = "0"
    $helper = "!pwsh.exe -NoProfile -NonInteractive -Command '$client'"
    $options = [IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly
    $server = [IO.Pipes.NamedPipeServerStream]::new($env:FOUNDRY_GIT_PIPE, "Out", 1, "Byte", $options)
    $info = [Diagnostics.ProcessStartInfo]::new("git.exe")
    $info.UseShellExecute = $false
    $info.WorkingDirectory = $Worktree
    $info.RedirectStandardError = $true
    $info.RedirectStandardOutput = $true
    $arguments = @(
        "-c", "credential.helper=", "-c", "credential.helper=$helper", "-c", "credential.useHttpPath=true",
        "-c", "credential.interactive=false", "-c", "core.askPass=", "-c", "http.extraHeader=",
        "-c", "http.followRedirects=false", "-c", "push.followTags=false", "-c", "push.recurseSubmodules=no",
        "push", "--force-with-lease=$Lease", "--", "https://github.com/$origin.git", $RefSpec
    )
    foreach ($arg in $arguments) { $info.ArgumentList.Add($arg) }
    try {
        $connected = $server.WaitForConnectionAsync()
        $child = [Diagnostics.Process]::Start($info)
        $errors = $child.StandardError.ReadToEndAsync()
        $output = $child.StandardOutput.ReadToEndAsync()
        $exit = $child.WaitForExitAsync()
        if ([Threading.Tasks.Task]::WaitAny($connected, $exit) -eq 0) {
            $bytes = [Text.Encoding]::UTF8.GetBytes("$Access`n")
            $server.Write($bytes, 0, $bytes.Length)
            $server.Dispose()
        }
        $child.WaitForExit()
        if (!$connected.IsCompletedSuccessfully -or $child.ExitCode -ne 0) {
            throw "Push failed. Check the remote head, Git hooks, App grants and branch rules before retrying."
        }
        "Published $RefSpec to $origin"
    } finally {
        $server.Dispose()
        if ($child) { $child.Dispose() }
    }
}

function Publish-Branch {
    Assert-Branch $Branch
    if (!$Head -or $Branch -eq $repo.default_branch) { throw "Require an explicit issue branch and head SHA." }
    $access = (New-RepositoryAccess @{ contents = "write" }).token
    $ref = "refs/heads/$Branch"
    $refs = Invoke-GitHub "repos/$origin/git/matching-refs/heads/$Branch" $access
    $tip = ($refs | Where-Object ref -CEQ $ref).object.sha
    if ($Action -eq "DeleteBranch") {
        if ($tip -ne $Head) { throw "Remote head changed. Check the merged branch before deletion." }
        Send-GitRef ":$ref" "${ref}:$Head" $access
        return
    }
    if ([string]$tip -ne $ExpectedTip -or (Invoke-LocalGit symbolic-ref HEAD) -cne $ref -or
        (Invoke-LocalGit rev-parse HEAD) -ne $Head -or
        (Invoke-LocalGit rev-parse --is-shallow-repository) -ne "false") {
        throw "Check the branch, expected tip and reviewed HEAD. Fetch full history before pushing."
    }
    $default = (Invoke-GitHub "repos/$origin/git/ref/heads/$($repo.default_branch)" $access).object.sha
    if ($default -notmatch '^[0-9a-f]{40}$') { throw "Cannot verify the default branch tip." }
    $null = Invoke-LocalGit merge-base $default $Head
    $range = $Head, "--not", $default
    if ($ExpectedTip) {
        Invoke-LocalGit merge-base --is-ancestor $ExpectedTip $Head
        $range += $ExpectedTip
    }
    Assert-Identity $range
    Send-GitRef "${Head}:$ref" "${ref}:$ExpectedTip" $access
}

$commandLine = [Environment]::GetCommandLineArgs()
$fileIndex = [Array]::IndexOf([string[]]($commandLine.ToLowerInvariant()), "-file")
if ($fileIndex -lt 0 -or $MyInvocation.InvocationName -eq "." -or
    [IO.Path]::GetFullPath($commandLine[$fileIndex + 1], $PWD.Path) -ne $PSCommandPath -or
    ![IO.Path]::IsPathFullyQualified($Worktree)) {
    throw "Run with pwsh -NoProfile -File in a separate process and provide an absolute worktree path."
}
$overrides = '^(GH_|GITHUB_|GIT_(ASKPASS|CURL_VERBOSE|TRACE|DIR|WORK_TREE|COMMON_DIR|INDEX_FILE|CONFIG))'
foreach ($item in Get-ChildItem Env:) {
    if ($item.Name -match $overrides -and $item.Name -notin "GH_HOST", "GH_REPO") {
        Remove-Item -LiteralPath "Env:$($item.Name)"
    }
}
$env:GIT_NO_REPLACE_OBJECTS = "1"
$common = Invoke-LocalGit rev-parse --path-format=absolute --git-common-dir
$common = [IO.Path]::GetFullPath($common)
$origin = Get-Origin
if ((Invoke-LocalGit rev-parse --is-inside-work-tree) -ne "true" -or
    ($Action -ne "Bind" -and ($common -ne $CommonDirectory -or $origin -ne $Repository -or $RepositoryId -le 0))) {
    throw "Use the original repository and clone or one of its linked worktrees. Do not rebind a resumed session."
}
$jwt = New-AppJwt
$app = Invoke-GitHub "app" $jwt
$installation = Invoke-GitHub "repos/$origin/installation" $jwt
if ($app.slug -cne "dotfoundry" -or !$app.id -or $installation.app_id -ne $app.id -or
    !$installation.id -or $installation.account.login -ne $origin.Split("/")[0] -or $installation.suspended_at) {
    throw "Verify the dotFoundry App and enable its installation for the caller's repository."
}
$metadata = New-RepositoryAccess @{}
$repo = Invoke-GitHub "repos/$origin" $metadata.token
if ($repo.id -ne $metadata.repositories[0].id -or $repo.full_name -ne $origin -or !$repo.default_branch) {
    throw "Repository identity changed. Check origin and the App installation."
}
$login = "dotfoundry[bot]"
$bot = Invoke-GitHub "users/dotfoundry%5Bbot%5D" $metadata.token
if ($bot.type -ne "Bot" -or $bot.login -cne $login -or $bot.id -le 0) {
    throw "Cannot verify the dotFoundry bot account. Check the App registration."
}
$email = "$($bot.id)+$login@users.noreply.github.com"
$identity = "$login <$email>"
if ($installation.permissions.contents -ne "write" -or $installation.permissions.pull_requests -ne "write") {
    throw "Grant dotFoundry Contents and Pull requests write permissions for this repository."
}
switch ($Action) {
    "Bind" {
        @{ commonDirectory = $common; repository = $repo.full_name; repositoryId = $repo.id } | ConvertTo-Json -Compress
    }
    "Check" { "Verified $identity for $origin ($RepositoryId)" }
    "Commit" { New-BotCommit }
    "DeleteBranch" { Publish-Branch }
    "PullRequest" { Invoke-PullRequest }
    "Push" { Publish-Branch }
}
