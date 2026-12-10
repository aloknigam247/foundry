# foundry

## Issue-to-PR launcher

Run from the Foundry checkout:

```ps1
pwsh -NoProfile -File .\foundry.ps1
```

Requires PowerShell 7, Windows Terminal, Git, GitHub CLI (`gh`), and Copilot CLI with the `fix-issue` skill installed.
Run from a valid GitHub checkout without a conflicting `GH_REPO`. Configure Fusion Max in the caller's effective
settings; the launcher uses `--model auto`. Prepare authentication for the Foundry GitHub App in the caller's
environment. The expected App bot login is `dotfoundry[bot]`.

The launcher opens a new Windows Terminal window and prints the Copilot session ID after dispatch. This does not mean
the issue workflow or a PR has completed.
