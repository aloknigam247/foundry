# Workers

[Start](../README.md#start) shows how to launch a worker for an issue.

## Worktrees

Each issue is implemented and built only in its own worktree under the primary checkout's `.worktree`, even when you
launch from a linked worktree. The worker never works in place and stops if it cannot create the worktree.

## Publishing

The worker uses a separate `pwsh -NoProfile -File` process for `foundry_app.ps1`, with the active worktree as its
first argument. The helper runs `gh` and `git push` commands as dotFoundry for that worktree's `origin`, with fresh
repository-scoped App access, and returns their output and exit code. The worker uses it for push, PR, CI and review
commands and to delete remote branches. Issue commands stay on the skill's normal `gh` path. It refuses `gh auth` and
every other command; refusals exit 64 with a `foundry:` message. Never dot-source the helper or substitute personal
authentication.

## Plans and answers

Workers load the `collector` plugin from your Foundry checkout with `--plugin-dir`. After each `ask_user` answer and
chat message, it saves the session's `fix-issue` plan from the git-ignored `tmp` folder of the checkout you launched
from when its text changed, and what you wrote, to `quality.db` next to `config.json`. Once a session has a saved plan,
every message is kept, even after the plan file is deleted. Copilot's own notification prompts are skipped. Errors go
to `quality.log` in the same folder and never interrupt the session. `quality.db` holds private repository text, so
keep it out of Git.

## Recovery

Resume with `copilot --resume <session-id> --plugin-dir "D:\foundry\collector"` from the intended worktree; without
`--plugin-dir` the resumed session saves no plans or answers. A resumed session reports its stage only while a
dashboard is listening; start one as described under [Current status](status.md) to see it. Each
`foundry_app.ps1` operation uses the active worktree's current `origin`. Switching worktrees or changing `origin` can
redirect the next operation to a different repository.
To check the destination and bot identity from that worktree:

```ps1
pwsh -NoProfile -File "D:\foundry\foundry_app.ps1" $PWD.Path
```

Remove conflicting `GH_HOST` or `GH_REPO` overrides. For access failures check the JSON, PEM, system clock,
installation selection and approved permissions. After an interrupted write, verify the remote state before retrying.

Confirm attribution independently: on GitHub check both commit identities and the PR author. In repository
activity match the push actor to the exact branch and commit SHA, not just the commit author.
