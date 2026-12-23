# foundry

## Issue-to-PR launcher

Requires PowerShell 7.3+, Windows Terminal, Git for Windows, GitHub CLI (`gh`) and Copilot CLI with `fix-issue`.
Keep your normal Copilot sign-in and configure Fusion Max in the caller's effective settings. Foundry uses
`--model auto`. Use a trusted checkout with a single matching GitHub.com HTTPS `origin` for fetch and push.

### One-time setup

Install dotFoundry on each target repository. Grant Contents and Pull requests read/write and Actions, Checks,
Commit statuses and Issues read. Keep the App PEM private to your Windows account, outside Git. Set `XDG_CONFIG_HOME`
to an absolute directory outside Git and create `foundry\config.json` under it:

```json
{
  "appId": 6136445,
  "privateKeyPath": "D:\\private\\dotfoundry.pem"
}
```

Use the App ID, not the installation ID. Replace the example path with your own. Never paste a key or token into
Copilot, a command or a Git remote. Use the launcher and helper from a trusted Foundry installation.

### Launch

From the target repository or one of its linked worktrees, using your Foundry checkout path:

```ps1
pwsh -NoProfile -File "D:\foundry\foundry.ps1"
```

Run one issue at a time. If the launcher cannot write `tmp\foundry_status.txt`, it stops before opening Windows
Terminal. It prints the Copilot session ID after dispatch, not after the issue workflow or PR completes.
Approve the plan and fix directly in the session and review the PR on GitHub.

The worker uses a separate `pwsh -NoProfile -File` process for `foundry_app.ps1`. It verifies `dotfoundry[bot]`
for commits and obtains fresh repository-scoped App access for publication. Its `Gh` action is a bounded `gh`
adapter: it runs only allowlisted commands for the active `origin`, not arbitrary commands in your account, and
returns their output and exit code. Helper refusals exit 64 with a `foundry:` message. Never dot-source the helper
or substitute personal authentication.

### Recovery

Resume with `copilot --resume <session-id>` from the intended worktree. Each operation uses the active worktree's
current `origin`. Switching worktrees or changing `origin` can redirect the next operation to a different repository.
To check the destination and bot identity from that worktree:

```ps1
pwsh -NoProfile -File "D:\foundry\foundry_app.ps1" -Worktree $PWD.Path -Action Check
```

Remove conflicting `GH_HOST` or `GH_REPO` overrides and use full Git history. For access failures check the JSON,
PEM, system clock, installation selection and approved permissions. After an interrupted write, verify the remote
state before retrying.

Confirm attribution independently: on GitHub check both commit identities and the PR author. In repository
activity match the push actor to the exact branch and commit SHA, not just the commit author.

## Current status

With Node.js installed, run this separately in the launcher checkout:

```ps1
node .\dashboard.js
```

Open http://127.0.0.1:4317/ and reload to see the latest stage, such as `#4 plan-approval`.
