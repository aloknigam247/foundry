BeforeAll {
    $script:launcher = Join-Path (Split-Path $PSScriptRoot -Parent) "foundry.ps1"
    $script:mockStatusFile = Join-Path $TestDrive "foundry_status.txt"

    # Unmocked calls must never open Windows Terminal or run the dotFoundry helper.
    function pwsh { throw "Unmocked pwsh call." }
    function wt.exe { throw "Unmocked wt.exe call." }

    function Get-Status {
        [IO.File]::ReadAllText($script:mockStatusFile)
    }

    function Invoke-CopilotStub($EncodedCommand, $StubDirectory) {
        # Only the stub should be visible to the child shell.
        $originalPath = $env:PATH
        try {
            $env:PATH = $StubDirectory
            & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -EncodedCommand $EncodedCommand
        } finally {
            $env:PATH = $originalPath
        }
    }
}

Describe "foundry.ps1" {
    BeforeEach {
        $script:botEmail = "123+foundry-test[bot]@users.noreply.github.com"
        $script:botName = "foundry-test[bot]"
        $script:mockHelperCalls = [Collections.Generic.List[object]]::new()
        $script:mockHelperExitCode = 0
        $script:mockHelperLines = @("name: $script:botName", "email: $script:botEmail")
        $script:mockStatusPaths = [Collections.Generic.List[string]]::new()
        $script:mockWtCalls = [Collections.Generic.List[object]]::new()
        $script:mockWtExitCode = 0
        Remove-Item -LiteralPath $script:mockStatusFile -ErrorAction Ignore

        # Mock bodies run in foundry.ps1's script scope, so they reach test state by unqualified dynamic lookup.
        Mock Set-Content {
            $mockStatusPaths.Add($LiteralPath)
            [IO.File]::WriteAllText($mockStatusFile, $Value)
        }
        Mock pwsh {
            $mockHelperCalls.Add(@($args))
            $global:LASTEXITCODE = $mockHelperExitCode
            $mockHelperLines
        }
        Mock wt.exe {
            $mockWtCalls.Add(@($args))
            $global:LASTEXITCODE = $mockWtExitCode
        }
    }

    It "launches the Copilot session through Windows Terminal" {
        $callerPath = Join-Path $TestDrive "a b; c'd"
        $foundryPath = Join-Path $TestDrive "found'ry"
        $launcherCopy = Join-Path $foundryPath "foundry.ps1"
        $stubDirectory = Join-Path $TestDrive "bin"
        $stubArgsFile = Join-Path $TestDrive "copilot_args.json"

        [void](New-Item -ItemType Directory -Path $callerPath, $foundryPath, $stubDirectory)
        Copy-Item -LiteralPath $script:launcher -Destination $foundryPath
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
        Get-Status | Should -BeExactly "launched"
        $script:mockStatusPaths | Should -HaveCount 1
        $script:mockStatusPaths[0] | Should -BeExactly (Join-Path $foundryPath "tmp\foundry_status.txt")

        Should -Invoke pwsh -Times 1 -Exactly
        $script:mockHelperCalls[0] | Should -BeExactly @(
            "-NoProfile", "-NonInteractive", "-File", (Join-Path $foundryPath "foundry_app.ps1"), $callerPath
        )
        Should -Invoke wt.exe -Times 1 -Exactly
        $terminalArgs = $script:mockWtCalls[0]
        $terminalArgs | Should -HaveCount 7
        $terminalArgs[0..5] | Should -BeExactly @("-w", "new", "pwsh", "-NoProfile", "-NoExit", "-EncodedCommand")

        Invoke-CopilotStub $terminalArgs[6] $stubDirectory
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
            "stopped: <reason> on any early exit, including no issue, abandonment or PR closed unmerged"
        ) | ForEach-Object { $singleLinePrompt | Should -Match ([regex]::Escape($_)) }
    }

    It "propagates a status write failure" {
        $output = [Collections.Generic.List[object]]::new()
        Mock Set-Content { throw "Status write failed." }

        { & $script:launcher | ForEach-Object { $output.Add($_) } } |
            Should -Throw -ExpectedMessage "Status write failed."

        $output | Should -HaveCount 0
        Should -Invoke pwsh -Times 0 -Exactly
        Should -Invoke wt.exe -Times 0 -Exactly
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
        Get-Status | Should -BeExactly "stopped: dotFoundry preflight failed"
        Should -Invoke wt.exe -Times 0 -Exactly
    }

    It "stops when Windows Terminal fails to launch" {
        $output = [Collections.Generic.List[object]]::new()
        $script:mockWtExitCode = 3

        { & $script:launcher | ForEach-Object { $output.Add($_) } } |
            Should -Throw -ExpectedMessage "Windows Terminal failed to launch the Copilot session (exit code 3)."

        $output | Should -HaveCount 0
        Get-Status | Should -BeExactly "stopped: Windows Terminal failed to launch"
        Should -Invoke wt.exe -Times 1 -Exactly
    }
}
