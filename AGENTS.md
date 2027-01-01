# Foundry

## Code review

Complete the [code review](.github/agents/code-review.md) before reporting changes ready, opening a PR, or merging it.
Run it from the current session on the worktree containing the change, passing the accepted plan's path when there is
one. For an existing PR, review a clean checkout whose HEAD equals the PR's current head, against its merge base with
the freshly fetched target branch.
Stop and report if the review covered no changed files, covered the wrong diff, failed, was incomplete, or was
unavailable. Fix accepted findings within scope; ask the user before skipping one or expanding scope.
Rerun after any change to the diff, including review fixes. Proceed only when a complete review covers the final diff
and every accepted finding is fixed or explicitly waived by the user.

## Product

- **Purpose:** take a GitHub issue to a merged PR using Copilot CLI workers.
- **User:** a single user, on their own Windows PC, for their own GitHub repositories.
- **Human decisions:** never automate or skip the user's approval of the plan, fix or PR.

## Never needed

Do not add code, options or checks for:

- other users or operating systems
- Git hosts other than GitHub.com
- remote access or a hosted version
- backward compatibility with older versions of Foundry; change a script and its callers together

## How careful to be

Before adding a check, a fallback or protection, look up the part here. Do not add more than it needs.

| Part | Who uses it | Care needed |
|---|---|---|
| Dashboard page | The user, at a glance | A wrong or missing line is fine. |
| `tmp\foundry_status.json` | Only `dashboard.js` writes and reads it | It can be deleted at any time. Do not check its contents. |
| `POST /update` | Only Foundry itself | Reject an unknown stage or a missing issue number. A lost report is fine. |
| `config.json` | Written by the user | Say what is wrong and how to fix it. |
| `quality.db` | The `collector` writes it | Saved plans and answers cannot be rebuilt. Never lose or overwrite them. |
| App key, tokens, pushes and PRs | `foundry_app.ps1` | When in doubt, stop and explain. |

Do not add an output, such as a second format, that only a test reads.

## Boundaries

| Owner | Responsibility |
|---|---|
| `fix-issue` skill | Every step from planning to cleanup. The launch prompt may constrain a step; do not reimplement one here. |
| Foundry | Everything outside those steps, such as starting workers, their bot identity and their status. |
| GitHub | PR approval, merge rules and permissions. |

## Easy to get wrong

- Running workers keep the launch prompt they started with. A change to the arguments or output of `foundry_app.ps1`
  can break them once the checkout that launched them is updated.
- Only `foundry_app.ps1` handles the App key and tokens. Give tokens to child processes only through the environment,
  never in arguments or output.
- `quality.db` holds private repository text. Use made-up text in tests, issues, PRs and screenshots.
