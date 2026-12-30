#requires -Version 7.3

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

function Invoke-LocalGit {
    $result = & git.exe -C $worktree @args 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Git $($args[0]) failed. Check the worktree and its Git config."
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

    $repoSlug = $Matches[1]
    if ((Invoke-LocalGit ls-remote --get-url "https://github.com/$repoSlug.git") -cne "https://github.com/$repoSlug.git") {
        throw "Remove URL rewrites for the target HTTPS repository."
    }

    if (($env:GH_HOST -and $env:GH_HOST -ne "github.com") -or
        ($env:GH_REPO -and $env:GH_REPO -ne $repoSlug -and $env:GH_REPO -ne "github.com/$repoSlug")) {
        throw "Remove conflicting GH_HOST or GH_REPO settings before running Foundry."
    }

    $repoSlug
}

function ConvertTo-Base64Url([byte[]]$Bytes) {
    [Convert]::ToBase64String($Bytes).TrimEnd("=").Replace("+", "-").Replace("/", "_")
}

function New-AppJwt {
    if (!$env:XDG_CONFIG_HOME -or ![IO.Path]::IsPathFullyQualified($env:XDG_CONFIG_HOME)) {
        throw "Set XDG_CONFIG_HOME to an absolute directory outside Git."
    }

    $configPath = Join-Path $env:XDG_CONFIG_HOME "foundry\config.json"
    try {
        $config = [IO.File]::ReadAllText($configPath) | ConvertFrom-Json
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
    $signingInput = [Text.Encoding]::ASCII.GetBytes("$header.$payload")

    $rsa = [Security.Cryptography.RSA]::Create()
    try {
        $rsa.ImportFromPem([IO.File]::ReadAllText($config.privateKeyPath))
        $signature = $rsa.SignData($signingInput, [Security.Cryptography.HashAlgorithmName]::SHA256,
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

function New-RepositoryToken {
    $body = @{ repositories = @($origin.Split("/")[1]) }
    $access = Invoke-GitHub "app/installations/$($installation.id)/access_tokens" $jwt $body

    if (!$access.token -or !$access.expires_at -or [DateTimeOffset]$access.expires_at -le [DateTimeOffset]::UtcNow -or
        $access.repositories.Count -ne 1 -or $access.repositories[0].full_name -ne $origin -or
        $access.repositories[0].id -le 0) {
        throw "App access is expired or does not match the worktree. Check the installation and origin."
    }

    $access.token
}

function Invoke-Tool([string]$File, [string[]]$Arguments, [hashtable]$Environment, [string[]]$Secrets) {
    $startInfo = [Diagnostics.ProcessStartInfo]::new($File)
    $startInfo.RedirectStandardError = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.UseShellExecute = $false
    $startInfo.WorkingDirectory = $worktree
    foreach ($arg in $Arguments) { $startInfo.ArgumentList.Add($arg) }
    foreach ($entry in $Environment.GetEnumerator()) { $startInfo.Environment[$entry.Key] = $entry.Value }

    $child = [Diagnostics.Process]::Start($startInfo)
    try {
        # Drain both pipes before waiting so a full pipe cannot block the child.
        $stderrTask = $child.StandardError.ReadToEndAsync()
        $stdoutTask = $child.StandardOutput.ReadToEndAsync()
        $child.WaitForExit()

        $stderr = $stderrTask.Result
        $stdout = $stdoutTask.Result
        foreach ($secret in $Secrets) {
            $stderr = $stderr.Replace($secret, "[REDACTED]")
            $stdout = $stdout.Replace($secret, "[REDACTED]")
        }

        [Console]::Out.Write($stdout)
        [Console]::Error.Write($stderr)
        $child.ExitCode
    } finally {
        $child.Dispose()
    }
}

try {
    $commandLine = [Environment]::GetCommandLineArgs()
    $fileIndex = [Array]::IndexOf([string[]]($commandLine.ToLowerInvariant()), "-file")
    if ($fileIndex -lt 0 -or $MyInvocation.InvocationName -eq "." -or
        [IO.Path]::GetFullPath($commandLine[$fileIndex + 1], $PWD.Path) -ne $PSCommandPath) {
        throw "Run with pwsh -NoProfile -File in a separate process."
    }

    $scriptArguments = @($commandLine | Select-Object -Skip ($fileIndex + 2))
    $command = @($scriptArguments | Select-Object -Skip 1)
    $worktree = $scriptArguments[0]
    if (!$worktree -or ![IO.Path]::IsPathFullyQualified($worktree) -or ![IO.Directory]::Exists($worktree)) {
        throw "Pass the absolute path of an existing worktree as the first argument."
    }

    $mode = if (!$command.Count) {
        "check"
    } elseif ($command[0] -ceq "gh" -and $command.Count -gt 1 -and $command[1] -notmatch '^(-|auth$)') {
        "gh"
    } elseif ($command[0] -ceq "git" -and $command[1] -ceq "push") {
        "push"
    }
    if (!$mode) {
        throw "Run gh <command> or git push after the worktree; gh auth and other commands are refused."
    }

    # Keep GH_HOST and GH_REPO for Get-Origin to check against the worktree.
    $overridePattern = '^(GH_|GITHUB_|GIT_(ASKPASS|CURL_VERBOSE|TRACE|DIR|WORK_TREE|COMMON_DIR|INDEX_FILE|CONFIG))'
    foreach ($item in Get-ChildItem Env:) {
        if ($item.Name -match $overridePattern -and $item.Name -notin "GH_HOST", "GH_REPO") {
            Remove-Item -LiteralPath "Env:$($item.Name)"
        }
    }
    $env:GIT_NO_REPLACE_OBJECTS = "1"

    if ((Invoke-LocalGit rev-parse --is-inside-work-tree) -ne "true") {
        throw "Run Foundry from a non-bare Git worktree."
    }
    $origin = Get-Origin

    if ($mode -eq "gh") {
        $gh = Get-Command gh.exe -CommandType Application -ErrorAction Ignore | Select-Object -First 1
        if (!$gh) { throw "Install GitHub CLI (gh) and add it to PATH." }
    }
    if ($mode -eq "push") {
        $git = (Get-Command git.exe -CommandType Application | Select-Object -First 1).Source
    }

    $jwt = New-AppJwt
    $installation = Invoke-GitHub "repos/$origin/installation" $jwt
    if ($installation.app_slug -cne "dotfoundry" -or !$installation.id -or
        $installation.account.login -ne $origin.Split("/")[0] -or $installation.suspended_at) {
        throw "Verify the dotFoundry App and enable its installation for the caller's repository."
    }
    if ($installation.permissions.contents -ne "write" -or $installation.permissions.pull_requests -ne "write") {
        throw "Grant dotFoundry Contents and Pull requests write permissions for this repository."
    }
    $token = New-RepositoryToken

    switch ($mode) {
        "check" {
            $login = "dotfoundry[bot]"
            $bot = Invoke-GitHub "users/dotfoundry%5Bbot%5D" $token
            if ($bot.type -ne "Bot" -or $bot.login -cne $login -or $bot.id -le 0) {
                throw "Cannot verify the dotFoundry bot account. Check the App registration."
            }
            "name: $login"
            "email: $($bot.id)+$login@users.noreply.github.com"
            "origin: $origin"
        }
        "gh" {
            $environment = @{
                GH_CONFIG_DIR = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
                GH_PROMPT_DISABLED = "1"
                GH_REPO = $origin
                GH_TOKEN = $token
            }
            $exitCode = Invoke-Tool $gh.Source @($command | Select-Object -Skip 1) $environment $token
        }
        "push" {
            # Git reads the authorization header from the environment, not the command line.
            $header = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("x-access-token:$token"))
            $arguments = @(
                "-c", "credential.helper=", "-c", "core.askPass=", "-c", "http.extraHeader=",
                "-c", "http.https://github.com/.extraHeader=", "-c", "credential.interactive=false",
                "-c", "http.followRedirects=false",
                "--config-env=http.https://github.com/.extraHeader=FOUNDRY_GIT_AUTH", "push"
            ) + @($command | Select-Object -Skip 2)
            $environment = @{
                FOUNDRY_GIT_AUTH = "AUTHORIZATION: basic $header"
                GIT_ALLOW_PROTOCOL = "https"
                GIT_TERMINAL_PROMPT = "0"
            }
            $exitCode = Invoke-Tool $git $arguments $environment $token, $header
        }
    }
} catch {
    [Console]::Error.WriteLine("foundry: $($_.Exception.Message)")
    exit 64
}
exit $exitCode
