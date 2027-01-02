# Setup

## Requirements

Requires PowerShell 7.3+, Windows Terminal, Git for Windows, GitHub CLI (`gh`), Bun 1.3.12 and Copilot CLI with
`fix-issue`. Keep your normal Copilot sign-in and configure Fusion Max in the caller's effective settings. Foundry uses
`--model auto`. Use a trusted checkout with a single matching GitHub.com HTTPS `origin` for fetch and push.

## One-time setup

Install dotFoundry on each target repository. Grant Contents, Pull requests and Workflows read/write and Actions,
Checks, Commit statuses and Issues read. Keep the App PEM private to your Windows account, outside Git. Set
`XDG_CONFIG_HOME` to an absolute directory outside Git and create `foundry\config.json` under it:

```json
{
  "appId": 6136445,
  "privateKeyPath": "D:\\private\\dotfoundry.pem"
}
```

Use the App ID, not the installation ID. Replace the example path with your own. Never paste a key or token into
Copilot, a command or a Git remote. Use the launcher and helper from a trusted Foundry installation.

Then [launch a worker](../README.md#start).
