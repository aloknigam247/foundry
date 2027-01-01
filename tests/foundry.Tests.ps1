BeforeAll {
    $script:launcher = Join-Path (Split-Path $PSScriptRoot -Parent) "foundry.ps1"
    $script:reportingCommand = @'
try { $null = Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:4317/update' -ContentType 'application/json; charset=utf-8' -TimeoutSec 5 -Body (ConvertTo-Json -Compress @{ issue = 5; stage = 'selecting' }) } catch { Write-Warning ('Foundry status not saved: ' + $_) }
'@
    $script:stages = @(
        "awaiting-merge"
        "code-review"
        "completed"
        "fix-approval"
        "implementing"
        "plan-approval"
        "plan-rejected"
        "plan-review"
        "planning"
        "post-merge"
        "pr-raised"
        "selecting"
        "validating"
    )

    # Unmocked calls must never open Windows Terminal or run the dotFoundry helper.
    function pwsh { throw "Unmocked pwsh call." }
    function wt.exe { throw "Unmocked wt.exe call." }

    # Runs a script in a child shell whose Invoke-RestMethod records each call instead of sending it and whose
    # Start-Process prints its target instead of opening it, so tests never reach a real dashboard or browser.
    # Warnings are returned with the output.
    function Invoke-WithRestStub($Script, $CallsFile, [bool]$Fail = $false, $Path = $env:PATH) {
        $callsLiteral = "'" + $CallsFile.Replace("'", "''") + "'"
        $stub = @"
function Invoke-RestMethod(`$Method, `$Uri, `$ContentType, `$TimeoutSec, `$Body) {
    [ordered]@{
        Body = `$Body; ContentType = `$ContentType; Method = `$Method; TimeoutSec = `$TimeoutSec; Uri = `$Uri
    } | ConvertTo-Json -Compress | Add-Content -LiteralPath $callsLiteral -Encoding utf8
    if (`$$Fail) { throw 'No connection.' }
    ''
}
function Start-Process(`$FilePath) { "Start-Process `$FilePath" }
"@
        $encodedCommand = [Convert]::ToBase64String(
            [Text.Encoding]::Unicode.GetBytes("$stub`n& {`n$Script`n} 3>&1 | ForEach-Object { `"`$_`" }")
        )

        # Only the given PATH should be visible to the child shell.
        $originalPath = $env:PATH
        try {
            $env:PATH = $Path
            & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -EncodedCommand $encodedCommand 2>&1 | ForEach-Object { "$_" }
        } finally {
            $env:PATH = $originalPath
        }
    }

    function Read-RestCallLog($CallsFile) {
        @(Get-Content -LiteralPath $CallsFile -Encoding utf8 | ConvertFrom-Json)
    }
}

Describe "foundry.ps1" {
    BeforeEach {
        $script:botEmail = "123+foundry-test[bot]@users.noreply.github.com"
        $script:botName = "foundry-test[bot]"
        $script:mockHelperCalls = [Collections.Generic.List[object]]::new()
        $script:mockHelperExitCode = 0
        $script:mockHelperLines = @("name: $script:botName", "email: $script:botEmail")
        $script:mockWtCalls = [Collections.Generic.List[object]]::new()
        $script:mockWtExitCode = 0

        # Mock bodies run in foundry.ps1's script scope, so they reach test state by unqualified dynamic lookup.
        Mock Invoke-RestMethod {}
        Mock pwsh {
            $mockHelperCalls.Add(@($args))
            $global:LASTEXITCODE = $mockHelperExitCode
            $mockHelperLines
        }
        Mock Set-Content {}
        Mock wt.exe {
            $mockWtCalls.Add(@($args))
            $global:LASTEXITCODE = $mockWtExitCode
        }
    }

    It "launches the Copilot session through Windows Terminal (<Case>)" -TestCases @(
        @{ Case = "dashboard started"; Dashboard = $true }
        @{ Case = "no dashboard"; Dashboard = $false }
    ) {
        # TestDrive is shared by every test in this Describe block.
        $testFolder = Join-Path $TestDrive ([guid]::NewGuid())
        $callerPath = Join-Path $testFolder "a b; c'd"
        $foundryPath = Join-Path $testFolder "found'ry"
        $launcherCopy = Join-Path $foundryPath "foundry.ps1"
        $stubDirectory = Join-Path $testFolder "bin"
        $stubArgsFile = Join-Path $testFolder "copilot_args.json"
        $callsFile = Join-Path $testFolder "rest_calls.jsonl"

        [void](New-Item -ItemType Directory -Path $callerPath, $foundryPath, $stubDirectory)
        Copy-Item -LiteralPath $script:launcher, (Join-Path (Split-Path $script:launcher -Parent) "dashboard.js") `
            -Destination $foundryPath
        Copy-Item -LiteralPath (Join-Path (Split-Path $script:launcher -Parent) "collector") -Destination $foundryPath `
            -Recurse
        [IO.File]::WriteAllText(
            (Join-Path $stubDirectory "copilot.ps1"),
            "ConvertTo-Json -InputObject @(`$args) | Out-File -LiteralPath '$stubArgsFile' -Encoding utf8"
        )

        Push-Location -LiteralPath $callerPath
        try {
            $output = @(& $launcherCopy)
        } finally {
            Pop-Location
        }

        $output.Count | Should -Be 1
        $sessionId = $output[0]
        $sessionId | Should -Match "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$"
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
        Should -Invoke Set-Content -Times 0 -Exactly
        Join-Path $foundryPath "tmp" | Should -Not -Exist

        Should -Invoke pwsh -Times 1 -Exactly
        $script:mockHelperCalls[0] | Should -BeExactly @(
            "-NoProfile", "-NonInteractive", "-File", (Join-Path $foundryPath "foundry_app.ps1"), $callerPath
        )
        Should -Invoke wt.exe -Times 1 -Exactly
        $terminalArgs = $script:mockWtCalls[0]
        $terminalArgs | Should -HaveCount 7
        $terminalArgs[0..5] | Should -BeExactly @("-w", "new", "pwsh", "-NoProfile", "-NoExit", "-EncodedCommand")

        $childCommand = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($terminalArgs[6]))
        $childPath = $stubDirectory
        if ($Dashboard) {
            # The preload moves the dashboard to a free port, so the test never binds 4317. NODE_OPTIONS treats a
            # backslash inside quotes as an escape.
            $preloadPath = (Join-Path $PSScriptRoot "listen_preload.js").Replace("\", "\\")
            $nodeOptions = "--require `"$preloadPath`""
            $childCommand = @(
                "`$env:FOUNDRY_TEST_PORT = '0'"
                "`$env:NODE_OPTIONS = '$($nodeOptions.Replace("'", "''"))'"
                $childCommand
            ) -join "`n"
            $childPath += ";" + (Split-Path (Get-Command node.exe -CommandType Application).Source)
        }

        $childOutput = @(Invoke-WithRestStub $childCommand $callsFile -Path $childPath)
        $callsFile | Should -Not -Exist
        @($childOutput -match "^Cannot start the Foundry dashboard: ") | Should -HaveCount ([int]!$Dashboard)
        @($childOutput -ceq "Start-Process http://127.0.0.1:4317/status") | Should -HaveCount ([int]$Dashboard)

        $copilotArgs = @(Get-Content -LiteralPath $stubArgsFile -Raw | ConvertFrom-Json)
        $copilotArgs | Should -HaveCount 13
        $copilotArgs[0..11] | Should -BeExactly @(
            "-C", $callerPath, "--plugin-dir", (Join-Path $foundryPath "collector"),
            "--session-id", $sessionId, "--model", "auto", "--allow-all", "--mode", "interactive", "--interactive"
        )
        Join-Path $copilotArgs[3] "hooks.json" | Should -Exist

        $prompt = $copilotArgs[12]
        $prompt | Should -Match ([regex]::Escape("approve the plan before editing and the fix before opening a PR"))
        $prompt | Should -Match ([regex]::Escape("In session $sessionId,"))
        $prompt | Should -Match ([regex]::Escape("Use name $script:botName and email $script:botEmail as the bot"))
        $singleLinePrompt = $prompt -replace "\s+", " "
        @(
            "except the branch-location question and slow-build fallback replaced below."
            "never offer or use in-place implementation."
            "the first entry of git worktree list --porcelain."
            "reuse the worktree under that .worktree that already has its branch checked out;"
            "stop and explain without switching to in-place work."
            "the dedicated-worktree rule"
            "plan-rejected: as soon as the user rejects the plan, which does not end the work; keep this stage while answering questions until the user asks for a change or ends the work"
            "stopped: <reason> on any early exit after selection, including abandonment or PR closed unmerged"
            "where 5 stands for its number. Do not report anything before that:"
            "Copy this reporting command, numeric issue number, stage timings and failure rule into the merge-monitor prompt."
            "Before reuse verify the same reporting command, issue number and reporting rules"
            "A warning means the report was not saved; continue issue work without retrying, pausing, asking about it or writing the status file."
            "Routine ticks preserve the current stage; report only actual transitions."
            "a monitor that writes the status file directly is incompatible"
        ) | ForEach-Object { $singleLinePrompt | Should -Match ([regex]::Escape($_)) }
        @("Set-Content", "foundry_status\.txt", "pause issue work") | ForEach-Object { $prompt | Should -Not -Match $_ }

        $promptLines = $prompt -split "\r?\n"
        @($promptLines | Where-Object { $_ -ceq $script:reportingCommand }) | Should -HaveCount 1
        $promptStages = @($promptLines | ForEach-Object { if ($_ -cmatch "^([a-z-]+): ") { $Matches[1] } })
        ($promptStages | Sort-Object) | Should -BeExactly (($script:stages + "stopped") | Sort-Object)
    }

    It "sends a numeric issue and a literal stage from the prompt (<Case>)" -TestCases @(
        @{ Case = "saved"; Fail = $false }
        @{ Case = "unavailable"; Fail = $true }
    ) {
        $callsFile = Join-Path $TestDrive "rest_calls_$([guid]::NewGuid()).jsonl"
        $stage = "stopped: user's `"reason`" | Caf`u{00E9}"
        $entries = "@{ issue = 5; stage = @'`n$stage`n'@ }"
        $command = $script:reportingCommand.Replace("@{ issue = 5; stage = 'selecting' }", $entries)

        $childOutput = @(Invoke-WithRestStub "$command`n'continued'" $callsFile $Fail)

        $LASTEXITCODE | Should -Be 0
        $childOutput[-1] | Should -BeExactly "continued"
        @($childOutput -match "Foundry status not saved: No connection\.") | Should -HaveCount ([int]$Fail)
        $calls = Read-RestCallLog $callsFile
        $calls | Should -HaveCount 1
        $body = $calls[0].Body | ConvertFrom-Json
        $body.issue | Should -BeOfType [long]
        $body.issue | Should -Be 5
        $body.stage | Should -BeExactly $stage
    }

    It "stops when the dotFoundry preflight fails (<Case>)" -TestCases @(
        @{
            Case = "helper exit code 1"
            ExitCode = 1
            Lines = @("name: foundry-test[bot]", "email: 123+foundry-test[bot]@users.noreply.github.com")
        }
        @{ Case = "no email line"; ExitCode = 0; Lines = @("name: foundry-test[bot]") }
    ) {
        $output = [Collections.Generic.List[object]]::new()
        $script:mockHelperExitCode = $ExitCode
        $script:mockHelperLines = $Lines

        { & $script:launcher | ForEach-Object { $output.Add($_) } } |
            Should -Throw -ExpectedMessage "Check the dotFoundry setup and the caller's origin."

        $output | Should -HaveCount 0
        Should -Invoke Set-Content -Times 0 -Exactly
        Should -Invoke wt.exe -Times 0 -Exactly
    }

    It "stops when Windows Terminal fails to launch" {
        $output = [Collections.Generic.List[object]]::new()
        $script:mockWtExitCode = 3

        { & $script:launcher | ForEach-Object { $output.Add($_) } } |
            Should -Throw -ExpectedMessage "Windows Terminal failed to launch the Copilot session (exit code 3)."

        $output | Should -HaveCount 0
        Should -Invoke Set-Content -Times 0 -Exactly
        Should -Invoke wt.exe -Times 1 -Exactly
    }
}
