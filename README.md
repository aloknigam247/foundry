# foundry

## Issue-to-PR launcher

Requires PowerShell 7.3+, Windows Terminal, Git for Windows, GitHub CLI (`gh`), Bun 1.3.12 and Copilot CLI with
`fix-issue`. Keep your normal Copilot sign-in and configure Fusion Max in the caller's effective settings. Foundry uses
`--model auto`. Use a trusted checkout with a single matching GitHub.com HTTPS `origin` for fetch and push.

### One-time setup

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

### Launch

Workers start with `--allow-all`. They can run any command and access any path or URL without asking, subject to
enforced policies.

From the target repository or one of its linked worktrees, using your Foundry checkout path:

```ps1
pwsh -NoProfile -File "D:\foundry\foundry.ps1"
```

Run one issue at a time. The launcher prints the Copilot session ID after dispatch, not after the issue workflow or PR
completes.
Approve the plan and fix directly in the session and review the PR on GitHub.

Each issue is implemented and built only in its own worktree under the primary checkout's `.worktree`, even when you
launch from a linked worktree. The worker never works in place and stops if it cannot create the worktree.

The worker uses a separate `pwsh -NoProfile -File` process for `foundry_app.ps1`, with the active worktree as its
first argument. The helper runs `gh` and `git push` commands as dotFoundry for that worktree's `origin`, with fresh
repository-scoped App access, and returns their output and exit code. The worker uses it for push, PR, CI and review
commands. It refuses `gh auth` and every other command; refusals exit 64 with a `foundry:` message. Never dot-source
the helper or substitute personal authentication.

### Plans and answers

Workers load the `collector` plugin from your Foundry checkout with `--plugin-dir`. After each `ask_user` answer and
chat message, it saves the session's `fix-issue` plan from the checkout's git-ignored `tmp` folder when its text
changed, and what you wrote, to `quality.db` next to `config.json`. Once a session has a saved plan, every message is
kept, even after the plan file is deleted. Copilot's own notification prompts are skipped. Errors go to `quality.log`
in the same folder and never interrupt the session. `quality.db` holds private repository text, so keep it out of Git.

### Recovery

Resume with `copilot --resume <session-id> --plugin-dir "D:\foundry\collector"` from the intended worktree; without
`--plugin-dir` the resumed session saves no plans or answers. A resumed session reports its stage only while a
dashboard is listening; start one as described under [Current status](#current-status) to see it. Each operation uses
the active worktree's current `origin`. Switching worktrees or changing `origin` can redirect the next operation to a
different repository.
To check the destination and bot identity from that worktree:

```ps1
pwsh -NoProfile -File "D:\foundry\foundry_app.ps1" $PWD.Path
```

Remove conflicting `GH_HOST` or `GH_REPO` overrides. For access failures check the JSON, PEM, system clock,
installation selection and approved permissions. After an interrupted write, verify the remote state before retrying.

Confirm attribution independently: on GitHub check both commit identities and the PR author. In repository
activity match the push actor to the exact branch and commit SHA, not just the commit author.

## Current status

With Node.js installed, Foundry starts the dashboard and opens http://127.0.0.1:4317/status in your default browser.
Reload to see active issues and the remaining open `aloknigam247/foundry` issues, ordered by issue number:

```text
Current
#9 feat(dashboard): show current work and open issues | plan-approval
#13 feat(dashboard): accept status updates through a local API | planning

Backlog
#10 feat(dashboard): group open issues by repository
```

The dashboard tracks issue numbers, not sessions or repositories. Use it for Foundry issues only. The last report
for a number wins. Completed and stopped issues leave Current and appear in Backlog only if still open. With no
active issues, Current shows `No active issue`.

`POST /update` takes a JSON body such as `{"issue":13,"stage":"planning"}`. It saves just that issue's stage in
`tmp\foundry_status.json` without calling GitHub. A valid stage without an issue changes nothing. Updates return
204 on success, 400 for invalid input or 500 on storage failure. A failed report or no answer within 5 seconds
only warns; the work continues.

`GET /status` refreshes titles and open issues using your `gh` sign-in. If `gh` fails or takes over 10 seconds,
the page uses the saved list and shows the error at the bottom. Before the first successful refresh, Current
shows numbers and stages without titles, such as `#13 | planning`.

Send `Accept: application/json` to `/status` to read `issues` keyed by number, including finished reports, and
`error` (null on success). Each issue has `status`, `title` and `open`. Unknown titles and unreported stages are
null. `open` is true only for issues in the last successful GitHub listing.

The server stops when Copilot exits, even if PowerShell stays open.

If the dashboard cannot start, Foundry warns and still runs Copilot, and reports warn unless another dashboard is
listening. If only the browser fails to open, visit http://127.0.0.1:4317/status manually.

For a dashboard that stays available between sessions, run this in the launcher checkout:

```ps1
node .\dashboard.js
```

Open the printed URL yourself. Foundry neither opens nor stops an existing listener.

## Checks

Pull requests to `main` run these checks in GitHub Actions. Each check runs only when its files change, and `pr-gate`
fails if any of them fails. To run them locally, install Bun 1.3.12, Node.js 24+, Pester 5 and PSScriptAnalyzer,
then run `bun install` once in the Foundry checkout:

```ps1
pwsh -NoProfile -File tests/lint_powershell.ps1
pwsh -NoProfile -File tests/run_launcher_tests.ps1
bun run lint
bun run test:dashboard
bun run test:collector
```

The checks use temporary files and ports. They need no App credentials, running dashboard, GitHub writes or AI calls.
