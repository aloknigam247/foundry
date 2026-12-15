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

Git must ignore `tmp/` (for example, add `tmp/` to `.git\info\exclude`). Run one issue at a time. If the launcher
cannot write `tmp\foundry_status.txt`, it stops before opening Windows Terminal. It prints the Copilot session ID
after dispatch, not after the issue workflow or PR completes.

## Current status

With Node.js installed, run this separately in the launcher checkout:

```ps1
node .\dashboard.js
```

Open http://127.0.0.1:4317/ and reload to see the latest stage, such as `#4 plan-approval`.
