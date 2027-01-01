const { execFile } = require("node:child_process");
const { mkdirSync, readFileSync, renameSync, writeFileSync } = require("node:fs");
const { createServer } = require("node:http");
const { dirname, join } = require("node:path");

const host = "127.0.0.1";
const openIssueArgs = [
    "api",
    "--paginate",
    "--jq",
    '.[] | select(.pull_request | not) | "#\\(.number) \\(.title)"',
    "repos/aloknigam247/foundry/issues?state=open&sort=created&direction=asc&per_page=100",
];
const port = 4317;
const stages = [
    "awaiting-merge",
    "code-review",
    "completed",
    "fix-approval",
    "implementing",
    "launched",
    "plan-approval",
    "plan-rejected",
    "plan-review",
    "planning",
    "post-merge",
    "pr-raised",
    "selecting",
    "validating",
];
let pendingRefresh;
const stagePattern = new RegExp(`^(?:${stages.join("|")}|stopped: .+)$`);
const statusFile = join(__dirname, "tmp", "foundry_status.json");
const temporaryStatusFile = `${statusFile}.tmp`;

function isValidIssueNumber(number) {
    return Number.isSafeInteger(number) && number > 0;
}

function isValidStage(stage) {
    return typeof stage === "string" && stagePattern.test(stage);
}

function validateSavedIssue(key, issue) {
    const number = Number(key);
    if (!isValidIssueNumber(number) || String(number) !== key) {
        throw new Error("Invalid issue number");
    }

    if (typeof issue?.open !== "boolean") {
        throw new Error("Invalid issue membership");
    }

    // Until an issue is loaded from GitHub, it has no title and is not open.
    const hasTitle = typeof issue.title === "string" && issue.title.length > 0;
    const isLoaded = issue.open || issue.title !== null;
    if (!hasTitle && isLoaded) {
        throw new Error("Invalid issue title");
    }

    if (issue.status !== null && !isValidStage(issue.status)) {
        throw new Error("Invalid issue status");
    }
}

function readIssues() {
    let issues;
    try {
        issues = JSON.parse(readFileSync(statusFile, "utf8"));
    } catch (error) {
        if (error.code === "ENOENT") return {};
        throw error;
    }

    if (!issues || typeof issues !== "object" || Array.isArray(issues)) {
        throw new Error("Invalid issue list");
    }

    for (const [key, issue] of Object.entries(issues)) {
        validateSavedIssue(key, issue);
    }

    return issues;
}

function saveIssues(issues) {
    mkdirSync(dirname(statusFile), { recursive: true });

    // Replace the previous status only after the entire file has been written.
    writeFileSync(temporaryStatusFile, JSON.stringify(issues));
    renameSync(temporaryStatusFile, statusFile);
}

function parseOpenIssues(stdout) {
    const titles = new Map();

    for (const line of stdout.split(/\r?\n/)) {
        if (!line) continue;

        const match = /^#([1-9]\d*) (.+)$/.exec(line);
        if (!match || !isValidIssueNumber(Number(match[1]))) {
            return null;
        }

        const [, number, title] = match;
        titles.set(number, title);
    }

    return titles;
}

function mergeOpenIssues(issues, titles) {
    // Keep closed issues only when a worker has reported progress on them.
    for (const [number, issue] of Object.entries(issues)) {
        if (titles.has(number)) continue;

        if (issue.status === null) {
            delete issues[number];
        } else {
            issue.open = false;
        }
    }

    for (const [number, title] of titles) {
        issues[number] = { open: true, status: issues[number]?.status ?? null, title };
    }
}

function renderDashboard(issues, error) {
    const backlog = [];
    const current = [];

    for (const [number, { open, status, title }] of Object.entries(issues)) {
        const label = title ? `#${number} ${title}` : `#${number}`;
        const isActive = status && status !== "completed" && !status.startsWith("stopped: ");
        if (isActive) {
            current.push(`${label} | ${status}`);
        } else if (open) {
            backlog.push(label);
        }
    }

    if (!current.length) {
        current.push("No active issue");
    }

    const lines = ["Current", ...current, "", "Backlog", ...backlog];
    if (error) {
        lines.push("", error);
    }

    return lines.join("\n");
}

function sendDashboard(response, json) {
    // Requests that arrive during a GitHub fetch share its result.
    if (pendingRefresh) {
        pendingRefresh.push({ json, response });
        return;
    }

    pendingRefresh = [{ json, response }];
    execFile("gh", openIssueArgs, { timeout: 10_000 }, (error, stdout, stderr) => {
        const requests = pendingRefresh;
        const titles = error ? null : parseOpenIssues(stdout);
        pendingRefresh = undefined;

        // Read after gh returns so reports received during the fetch survive the merge.
        let issues;
        try {
            issues = readIssues();

            if (titles) {
                mergeOpenIssues(issues, titles);
                saveIssues(issues);
            }
        } catch (failure) {
            const message = `Cannot ${issues ? "save" : "read"} Foundry status: ${failure.code ?? failure.message}`;
            for (const { response } of requests) {
                response.writeHead(500).end(message);
            }

            return;
        }

        const reason = error ? stderr.trim() || error.message.trim() : "Invalid GitHub issue list";
        const warning = titles ? null : `Cannot load open issues: ${reason}`;

        for (const { json, response } of requests) {
            if (json) {
                response.setHeader("Content-Type", "application/json; charset=utf-8");
                response.end(JSON.stringify({ issues, error: warning }));
            } else {
                response.end(renderDashboard(issues, warning));
            }
        }
    });
}

function respond(request, response) {
    response.setHeader("Cache-Control", "no-store");
    response.setHeader("Content-Type", "text/plain; charset=utf-8");

    if (request.method === "POST" && request.url === "/update") {
        return saveStatus(request, response);
    }
    if (request.method !== "GET" && request.method !== "HEAD") {
        return response.writeHead(405, { Allow: "GET, HEAD" }).end();
    }
    if (request.url !== "/status") {
        return response.writeHead(404).end();
    }

    sendDashboard(response, request.headers.accept === "application/json");
}

function readUpdate(body) {
    let update;
    try {
        update = JSON.parse(body);
    } catch {
        return null;
    }

    const { issue, stage } = update ?? {};
    if (!isValidStage(stage) || (issue !== undefined && !isValidIssueNumber(issue))) {
        return null;
    }

    return { issue, stage };
}

function saveStatus(request, response) {
    const chunks = [];
    request.on("data", chunk => chunks.push(chunk));
    request.on("end", () => {
        const update = readUpdate(Buffer.concat(chunks).toString("utf8"));
        if (!update) {
            return response.writeHead(400).end("Invalid Foundry status.");
        }

        // A worker can report its stage before it has selected an issue.
        if (update.issue === undefined) {
            return response.writeHead(204).end();
        }

        let issues;
        try {
            issues = readIssues();
            issues[update.issue] ??= { open: false, status: null, title: null };
            issues[update.issue].status = update.stage;
            saveIssues(issues);
        } catch (error) {
            const message = `Cannot ${issues ? "save" : "read"} Foundry status: ${error.code ?? error.message}`;
            return response.writeHead(500).end(message);
        }

        response.writeHead(204).end();
    });
}

// CONNECT and unrecognized methods bypass Node's request handler.
function rejectMethod(socket) {
    socket.end("HTTP/1.1 405 Method Not Allowed\r\nAllow: GET, HEAD\r\nConnection: close\r\n\r\n");
}

const server = createServer(respond);
server.on("checkExpectation", respond);
server.on("clientError", (error, socket) => {
    if (!socket.writable) return;
    if (error.code === "HPE_INVALID_METHOD") return rejectMethod(socket);
    socket.end("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n");
});
server.on("connect", (_, socket) => rejectMethod(socket));
server.on("error", error => {
    console.error(`Dashboard failed: ${error.message}`);
    process.exitCode = 1;
});
server.listen(port, host, () => console.log(`http://${host}:${port}/status`));
