# Worker progress

## Why can a closed issue still be in Current?

GitHub knows when an issue closes, not when its worker finishes cleanup. A refresh corrects the titles of open issues
and the Backlog, but it cannot clear an active stage. If the final report is lost, the issue stays in Current until a
`completed` or `stopped:` report for that number. Check the worker session before assuming work is still running.

Follow the [worker and monitor instructions](../../foundry.ps1) for when to report `completed` or `stopped:`.
Compare the [status page](../status.md) with the [closed-while-active case](../../tests/dashboard.test.js).
