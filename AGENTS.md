# Foundry

## Purpose

- **Purpose:** take a GitHub issue to a merged PR using Copilot CLI workers.
- **User:** a single user, on their own Windows PC, for their own GitHub repositories.

Workers can run while the user is away. Publishing under the wrong identity or to the wrong repository matters even
when the code is right. See [recovery](docs/workers.md#recovery).

## Boundaries

- **Human decisions:** never automate or skip the user's approval of the plan, fix or PR.
- Only `foundry_app.ps1` handles the App key and tokens. Give tokens to child processes only through the environment,
  never in arguments or output.
- `quality.db` holds private repository text. Use made-up text in tests, issues, PRs and screenshots.
- A successful personal read or a bot name on a commit doesn't establish that the App can publish.

| Owner | Responsibility |
|---|---|
| `fix-issue` skill | Every step from planning to cleanup. The launch prompt may constrain a step; do not reimplement one here. |
| Foundry | Everything outside those steps, such as starting workers, their bot identity and their status. |
| GitHub | PR approval, merge rules and permissions. |

### Never needed

Do not add code, options or checks for:

- other users or operating systems
- Git hosts other than GitHub.com
- remote access or a hosted version
- backward compatibility with older versions of Foundry; change a script and its callers together

## Decisions

- Keep workers interactive, not in autopilot. They can run tools unattended, but autopilot answers questions instead
  of waiting for the user ([#30](https://github.com/aloknigam247/foundry/issues/30)).
- `foundry_app.ps1` works on the active worktree's origin, not a repository pinned at launch.

## Where to look

- [Start](README.md#start), [setup](docs/setup.md), [workers and recovery](docs/workers.md) and
  [current status](docs/status.md)
- [Publishing](docs/workers.md#publishing) through `foundry_app.ps1` and the workers' [launch prompt](foundry.ps1)
- [Plans and answers](docs/workers.md#plans-and-answers) and [collector](collector/collector.js)
- [Why a closed issue can stay in Current](docs/knowledge/worker_progress.md)

## Rules for changes

### Easy to get wrong

- Running workers keep the launch prompt they started with. A change to the arguments or output of `foundry_app.ps1`
  can break them once the checkout that launched them is updated.

### Code review

Complete the [code review](.github/agents/code-review.md) before reporting changes ready, opening a PR, or merging it.
Run it from the current session on the worktree containing the change, passing the accepted plan's path when there is
one. For an existing PR, review a clean checkout whose HEAD equals the PR's current head, against its merge base with
the freshly fetched target branch.
Stop and report if the review covered no changed files, covered the wrong diff, failed, was incomplete, or was
unavailable. Fix accepted findings within scope; ask the user before skipping one or expanding scope.
Rerun after any change to the diff, including review fixes. Proceed only when a complete review covers the final diff
and every accepted finding is fixed or explicitly waived by the user.

### Checks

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
