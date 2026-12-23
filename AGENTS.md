# Foundry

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
