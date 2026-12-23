#requires -Version 7.3
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$Action,
    [string]$Branch,
    [string]$ExpectedTip,
    [string]$GhArguments,
    [string]$Head,
    [string]$MessageFile,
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

function New-RepositoryAccess([hashtable]$Permissions, [long]$Id) {
    $Permissions.metadata = "read"
    foreach ($entry in $Permissions.GetEnumerator()) {
        $grant = $installation.permissions.($entry.Key)
        if ($grant -ne "write" -and $grant -ne $entry.Value) {
            throw "Grant dotFoundry $($entry.Key): $($entry.Value) access on the target installation."
        }
    }
    $body = @{ permissions = $Permissions }
    if ($Id) {
        $body.repository_ids = @($Id)
    } else {
        $body.repositories = @($origin.Split("/")[1])
    }
    $access = Invoke-GitHub "app/installations/$($installation.id)/access_tokens" $jwt $body
    if (!$access.token -or !$access.expires_at -or [DateTimeOffset]$access.expires_at -le [DateTimeOffset]::UtcNow -or
        $access.repositories.Count -ne 1 -or $access.repositories[0].full_name -ne $origin -or
        $access.repositories[0].id -le 0 -or ($Id -and $access.repositories[0].id -ne $Id)) {
        throw "App access is expired or does not match the worktree. Check the installation and origin."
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
    $gh = Get-Command gh.exe -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if (!$gh) { throw "Install GitHub CLI (gh) and add it to PATH." }
    $info = [Diagnostics.ProcessStartInfo]::new($gh.Source)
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
        [Console]::Out.Write($output.Result.Replace($Access, "[REDACTED]"))
        [Console]::Error.Write($errors.Result.Replace($Access, "[REDACTED]"))
        $child.ExitCode
    } finally {
        $child.Dispose()
    }
}

function Read-GhArguments {
    $usage = "Pass -GhArguments as a nonempty JSON array of strings."
    try {
        $document = [Text.Json.JsonDocument]::Parse($GhArguments)
    } catch {
        throw $usage
    }
    try {
        $root = $document.RootElement
        if ($root.ValueKind -ne [Text.Json.JsonValueKind]::Array -or $root.GetArrayLength() -eq 0) { throw $usage }
        $values = [Collections.Generic.List[string]]::new()
        foreach ($item in $root.EnumerateArray()) {
            if ($item.ValueKind -ne [Text.Json.JsonValueKind]::String) { throw $usage }
            $values.Add($item.GetString())
        }
        , $values.ToArray()
    } finally {
        $document.Dispose()
    }
}

function Get-PullRequest([string]$Number, [string]$Access, [switch]$Open) {
    $pr = Invoke-GitHub "repos/$origin/pulls/$Number" $Access
    if ($pr.head.repo.id -ne $repo.id -or $pr.base.repo.id -ne $repo.id) {
        throw "PR repository mismatch. Check the worktree's origin and PR number."
    }
    if ($Open -and ($pr.state -ne "open" -or $pr.head.sha -ne $Head)) {
        throw "PR closed or head changed. Read the PR state and resolve the change before continuing."
    }
    $pr
}

function Invoke-GhCommand {
    $arguments = Read-GhArguments
    $fields = "autoMergeRequest", "baseRefName", "headRefName", "headRefOid", "mergeCommit", "mergedAt",
        "reviewDecision", "state", "statusCheckRollup", "url"
    $lookup = 'query($id:ID!){node(id:$id){... on PullRequestReviewThread{repository{databaseId} pullRequest{number}}}}'
    $number = "[1-9][0-9]{0,18}"
    $resolve = 'mutation($threadId:ID!){resolveReviewThread(input:{threadId:$threadId}){thread{isResolved}}}'
    $runJson = "--json", "attempt,conclusion,databaseId,event,headBranch,headSha,name,status,url,workflowName"
    $setting = 'query($owner:String!,$name:String!){repository(owner:$owner,name:$name){autoMergeAllowed}}'
    $threads = 'query($owner:String!,$name:String!,$number:Int!,$endCursor:String){repository(owner:$owner,' +
        'name:$name){pullRequest(number:$number){reviewThreads(first:100,after:$endCursor){nodes{id isResolved ' +
        'isOutdated comments(first:1){nodes{databaseId path}}}pageInfo{hasNextPage endCursor}}}}}'
    $base = [regex]::Escape($repo.default_branch)
    $owner, $name = $origin.Split("/") | ForEach-Object { [regex]::Escape($_) }
    $path = "repos/$([regex]::Escape($origin))"
    $pr = "(?<n>$number)"
    $merge = @{ contents = "write"; pull_requests = "write" }
    $view = @{ checks = "read"; pull_requests = "read"; statuses = "read" }
    $shapes = @(
        @{ Access = @{ pull_requests = "read" }; Vector = "pr", "list", "--state", "open", "--search",
            "$number in:body", "--json", "number,title,url,headRefName,headRefOid" }
        @{ Access = @{ contents = "read"; pull_requests = "write" }; Guard = "Create"; Vector = "pr", "create",
            "--base", $base, "--head", "(?<branch>[^:]+)", "--title", "(?<title>.+)", "--body-file", "(?<file>.+)" }
        @{ Access = $view; Guard = "Fields"; Vector = "pr", "view", $pr, "--json", "(?<fields>[A-Za-z,]+)" }
        @{ Access = $view; Vector = "pr", "checks", $pr, "--watch", "--interval", "30" }
        @{ Access = @{ actions = "read" }; Vector = @("run", "list", "--commit", "[0-9a-f]{40}") + $runJson }
        @{ Access = @{ actions = "read" }; Vector = @("run", "list", "--branch", $base, "--limit", "5") + $runJson }
        @{ Access = @{ actions = "read" }; Vector = "run", "view", $number, "--log-failed" }
        @{ Access = @{ issues = "read" }; Vector = "api", "--paginate", "--slurp", "$path/issues/$number/comments" }
        @{ Access = @{ pull_requests = "read" }; Vector = "api", "--paginate", "--slurp",
            "$path/pulls/$number/(comments|reviews)" }
        @{ Access = @{}; Vector = "api", "--paginate", "$path/rules/branches/$base" }
        @{ Access = @{ contents = "read" }; Vector = "api", "$path/branches/$base" }
        @{ Access = @{ pull_requests = "read" }; Vector = "api", "graphql", "--paginate", "--slurp", "-f",
            "query=$([regex]::Escape($threads))", "-f", "owner=$owner", "-f", "name=$name", "-F", "number=$number" }
        @{ Access = @{}; Vector = "api", "graphql", "-f", "query=$([regex]::Escape($setting))", "-f", "owner=$owner",
            "-f", "name=$name" }
        @{ Access = @{ pull_requests = "write" }; Guard = "Reply"; Vector = "api", "--method", "POST",
            "$path/pulls/$pr/comments/(?<comment>$number)/replies", "-F", "body=@(?<file>.+)" }
        @{ Access = @{ pull_requests = "write" }; Guard = "Resolve"; Vector = "api", "graphql", "-f",
            "query=$([regex]::Escape($resolve))", "-f", "threadId=(?<thread>[A-Za-z0-9+/=_-]+)" }
        @{ Access = $merge; Guard = "Disable"; Vector = "pr", "merge", $pr, "--disable-auto" }
        @{ Access = $merge; Guard = "Enable"; Vector = "pr", "merge", $pr, "--auto", "--squash",
            "--match-head-commit", "(?<sha>[0-9a-f]{40})" }
    )
    $shape = $null
    foreach ($candidate in $shapes) {
        if ($arguments.Count -ne $candidate.Vector.Count) { continue }
        $values = @{}
        for ($i = 0; $i -lt $arguments.Count; $i++) {
            if ($arguments[$i] -cnotmatch "^(?:$($candidate.Vector[$i]))\z") { break }
            foreach ($key in $Matches.Keys) { $values[$key] = $Matches[$key] }
        }
        if ($i -eq $arguments.Count) {
            $shape = $candidate
            break
        }
    }
    if (!$shape) { throw "Unsupported gh arguments. Use an allowlisted command shape for the active origin." }
    if ($values.file -and (![IO.Path]::IsPathFullyQualified($values.file) -or ![IO.File]::Exists($values.file))) {
        throw "Provide an existing absolute file path."
    }
    if ($shape.Guard -eq "Fields") {
        $requested = $values.fields.Split(",")
        if (@($requested | Select-Object -Unique).Count -ne $requested.Count -or
            @($requested | Where-Object { $_ -cnotin $fields }).Count) {
            throw "Request only distinct allowlisted pr view JSON fields."
        }
    }
    if ($shape.Guard -in "Create", "Enable", "Reply", "Resolve" -and !$Head) {
        throw "Supply -Head with the expected PR head SHA."
    }
    $access = (New-RepositoryAccess $shape.Access.Clone() $repo.id).token
    switch ($shape.Guard) {
        "Create" {
            $null = Assert-Branch $values.branch
            if ((Invoke-GitHub "repos/$origin/git/ref/heads/$($values.branch)" $access).object.sha -ne $Head) {
                throw "Remote branch changed. Verify the accepted head before creating the PR."
            }
        }
        "Disable" { $null = Get-PullRequest $values.n $access }
        "Enable" {
            $null = Get-PullRequest $values.n $access -Open
            if ($values.sha -ne $Head) { throw "Match the auto-merge head commit to -Head." }
        }
        "Reply" {
            $target = Get-PullRequest $values.n $access -Open
            if ((Invoke-GitHub "repos/$origin/pulls/comments/$($values.comment)" $access).pull_request_url -ne
                $target.url) {
                throw "Review comment belongs to another PR."
            }
        }
        "Resolve" {
            $node = Invoke-GitHub graphql $access @{ query = $lookup; variables = @{ id = $values.thread } }
            $thread = $node.data.node
            if ($node.errors -or !$thread.pullRequest.number -or $thread.repository.databaseId -ne $repo.id) {
                throw "Review thread belongs to another repository. Check the thread ID."
            }
            $null = Get-PullRequest $thread.pullRequest.number $access -Open
        }
    }
    if ($arguments[0] -in "pr", "run") { $arguments += "--repo", $origin }
    Invoke-Gh $arguments $access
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
    $access = (New-RepositoryAccess @{ contents = "write" } $repo.id).token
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

try {
    $commandLine = [Environment]::GetCommandLineArgs()
    $fileIndex = [Array]::IndexOf([string[]]($commandLine.ToLowerInvariant()), "-file")
    if ($fileIndex -lt 0 -or $MyInvocation.InvocationName -eq "." -or
        [IO.Path]::GetFullPath($commandLine[$fileIndex + 1], $PWD.Path) -ne $PSCommandPath -or
        ![IO.Path]::IsPathFullyQualified($Worktree)) {
        throw "Run with pwsh -NoProfile -File in a separate process and provide an absolute worktree path."
    }
    if ($Action -notin "Check", "Commit", "DeleteBranch", "Gh", "Push") {
        throw "Use -Action Check, Commit, DeleteBranch, Gh or Push."
    }
    if (@($ExpectedTip, $Head | Where-Object { $_ -and $_ -notmatch '^[0-9a-f]{40}\z' }).Count) {
        throw "Use full 40-character hex SHAs for -Head and -ExpectedTip."
    }
    $overrides = '^(GH_|GITHUB_|GIT_(ASKPASS|CURL_VERBOSE|TRACE|DIR|WORK_TREE|COMMON_DIR|INDEX_FILE|CONFIG))'
    foreach ($item in Get-ChildItem Env:) {
        if ($item.Name -match $overrides -and $item.Name -notin "GH_HOST", "GH_REPO") {
            Remove-Item -LiteralPath "Env:$($item.Name)"
        }
    }
    $env:GIT_NO_REPLACE_OBJECTS = "1"
    if ((Invoke-LocalGit rev-parse --is-inside-work-tree) -ne "true") {
        throw "Run Foundry from a non-bare Git worktree."
    }
    $origin = Get-Origin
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
        "Check" { "Verified $identity for $origin ($($repo.id))" }
        "Commit" { New-BotCommit }
        "DeleteBranch" { Publish-Branch }
        "Gh" { $ghExit = Invoke-GhCommand }
        "Push" { Publish-Branch }
    }
} catch {
    [Console]::Error.WriteLine("foundry: $($_.Exception.Message)")
    exit 64
}
if ($Action -eq "Gh") { exit $ghExit }
