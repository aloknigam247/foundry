# foundry

Foundry turns a GitHub issue into a reviewed pull request while you do other things. A Copilot CLI worker plans,
fixes, tests and opens the PR; you still approve the plan, the fix and the PR. It is for one person on their own
Windows PC, working on their own GitHub repositories.

## Features

- **You stay in charge:** the worker asks you to approve the plan before it edits and the fix before it opens a PR.
- **Plans show extra work:** each plan lists what it adds beyond your request, and you can cross items out.
- **Reviewed before you see it:** each plan is reviewed before you get it, and code too if the repository requires it.
- **Work continues while you are away:** workers run unattended and pause for your approvals and questions.
- **A bot opens the PRs:** the dotFoundry GitHub App pushes and opens them, so you can approve them yourself.
- **See what each issue is doing:** for Foundry's own issues, a local page shows each active issue's stage.
- **Plans and answers are saved:** your plans and replies are kept in a private local database.
- **Your checkout stays clean:** each issue gets its own worktree, removed after the merge once you confirm.

## Start

Set up Foundry once, as described in [setup](docs/setup.md).

Workers start with `--allow-all`. They can run any command and access any path or URL without asking, subject to
enforced policies.

From the target repository or one of its linked worktrees, using your Foundry checkout path:

```ps1
pwsh -NoProfile -File "D:\foundry\foundry.ps1"
```

A new Windows Terminal window opens with the worker, and the launcher prints its session ID. Keep that ID to continue
later. Run one issue at a time.

## Usage

### Choose the issue

The worker lists the open issues that are not blocked and recommends one. Pick it or another from the list, or tell
the worker the issue number instead.

### Review the plan

Before it changes anything, the worker opens its plan and asks you in its window to accept, edit or reject it. Check
the list of what it adds beyond your request and cross out what you do not want.

### Approve the fix

After tests pass, the worker shows what changed and how it checked the fix. Answer in its window to accept and open
the PR, or ask for changes. Then review and approve the PR on GitHub.

### Watch progress

With Node.js installed, the launcher starts a dashboard and opens http://127.0.0.1:4317/status; if one was already
running, open that page yourself. Reload it to see each active issue's stage, such as `planning` or `fix-approval`.
Use it only for Foundry's own issues, because it cannot tell repositories apart. See [current status](docs/status.md).

### Continue an interrupted session

From the intended worktree, resume the worker with the session ID the launcher printed:

```ps1
copilot --resume <session-id> --plugin-dir "D:\foundry\collector"
```

Use your own Foundry checkout path. See [recovery](docs/workers.md#recovery) before continuing.

## More

- [Setup](docs/setup.md): requirements, the dotFoundry App and `config.json`
- [Workers](docs/workers.md): worktrees, publishing, saved plans and answers, and recovery
- [Current status](docs/status.md): the dashboard, its reports and how to keep it running
