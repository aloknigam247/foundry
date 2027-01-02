# foundry

Foundry takes a GitHub issue to a merged PR using Copilot CLI workers. It is for one person on their own Windows PC,
working on their own GitHub repositories. Workers can run while you are away, but you still approve the plan, the fix
and the PR. They push and open PRs as the dotFoundry GitHub App, so you can approve those PRs yourself.

## Start

Set up Foundry once, as described in [setup](docs/setup.md).

Workers start with `--allow-all`. They can run any command and access any path or URL without asking, subject to
enforced policies.

From the target repository or one of its linked worktrees, using your Foundry checkout path:

```ps1
pwsh -NoProfile -File "D:\foundry\foundry.ps1"
```

Run one issue at a time. The launcher prints the Copilot session ID after dispatch, not after the issue workflow or PR
completes.
Approve the plan and fix directly in the session and review the PR on GitHub.

## More

- [Setup](docs/setup.md): requirements, the dotFoundry App and `config.json`
- [Workers](docs/workers.md): worktrees, publishing, saved plans and answers, and recovery
- [Current status](docs/status.md): the dashboard of active and open Foundry issues
