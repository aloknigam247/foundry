# Current status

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

## Reports

`POST /update` takes a JSON body such as `{"issue":13,"stage":"planning"}`. It saves just that issue's stage in
`tmp\foundry_status.json` without calling GitHub. Updates return 204 on success, 400 for invalid input or 500 on
storage failure. A failed report or no answer within 5 seconds only warns; the work continues.

## Refresh

`GET /status` refreshes titles and open issues using your `gh` sign-in. If `gh` fails or takes over 10 seconds,
the page uses the saved list, where a closed issue can still be in Backlog, and shows the error at the bottom.
Before the first successful refresh, issues have no titles, such as `#13 | planning`.

## Start and stop

The server stops when Copilot exits, even if PowerShell stays open.

If the dashboard cannot start, Foundry warns and still runs Copilot, and reports warn unless another dashboard is
listening. If only the browser fails to open, visit http://127.0.0.1:4317/status manually.

For a dashboard that stays available between sessions, run this in the launcher checkout:

```ps1
node .\dashboard.js
```

Open the printed URL yourself. Foundry neither opens nor stops an existing listener.
