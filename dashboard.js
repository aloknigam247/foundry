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
    "plan-approval",
    "plan-rejected",
    "plan-review",
    "planning",
    "post-merge",
    "pr-raised",
    "selecting",
    "validating",
];
const stagePattern = new RegExp(`^(?:${stages.join("|")}|stopped: .+)$`);
const statusFile = join(__dirname, "tmp", "foundry_status.json");
const temporaryStatusFile = `${statusFile}.tmp`;

function isValidStage(stage) {
    return typeof stage === "string" && stagePattern.test(stage);
}

function isActive(issue) {
    return issue.status && issue.status !== "completed" && !issue.status.startsWith("stopped: ");
}

function readIssues() {
    try {
        return JSON.parse(readFileSync(statusFile, "utf8"));
    } catch (error) {
        if (error.code === "ENOENT") return {};
        throw error;
    }
}

function saveIssues(issues) {
    mkdirSync(dirname(statusFile), { recursive: true });

    // Replace the previous status only after the entire file has been written.
    writeFileSync(temporaryStatusFile, JSON.stringify(issues));
    renameSync(temporaryStatusFile, statusFile);
}

function parseOpenIssues(stdout) {
    const titles = new Map();

    for (const line of stdout.split("\n")) {
        if (!line) continue;

        // Each line is "#<number> <title>".
        const separator = line.indexOf(" ");
        titles.set(line.slice(1, separator), line.slice(separator + 1));
    }

    return titles;
}

function mergeOpenIssues(issues, titles) {
    // A worker still cleans up after its issue is closed, so keep active issues.
    for (const [number, issue] of Object.entries(issues)) {
        if (!titles.has(number) && !isActive(issue)) {
            delete issues[number];
        }
    }

    for (const [number, title] of titles) {
        issues[number] = { status: issues[number]?.status ?? null, title };
    }
}

function renderDashboard(issues, error) {
    const backlog = [];
    const current = [];

    for (const [number, issue] of Object.entries(issues)) {
        const label = issue.title ? `#${number} ${issue.title}` : `#${number}`;
        if (isActive(issue)) {
            current.push(`${label} | ${issue.status}`);
        } else {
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

function sendDashboard(response) {
    execFile("gh", openIssueArgs, { timeout: 10_000 }, (error, stdout, stderr) => {
        // Read after gh returns so reports received during the fetch survive the merge.
        let issues;
        try {
            issues = readIssues();

            if (!error) {
                mergeOpenIssues(issues, parseOpenIssues(stdout));
                saveIssues(issues);
            }
        } catch (failure) {
            const message = `Cannot ${issues ? "save" : "read"} Foundry status: ${failure.code ?? failure.message}`;
            return response.writeHead(500).end(message);
        }

        const warning = error && `Cannot load open issues: ${stderr.trim() || error.message.trim()}`;
        response.end(renderDashboard(issues, warning));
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

    sendDashboard(response);
}

function readUpdate(body) {
    let update;
    try {
        update = JSON.parse(body);
    } catch {
        return null;
    }

    const { issue, stage } = update ?? {};
    if (!Number.isInteger(issue) || !isValidStage(stage)) {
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

        let issues;
        try {
            issues = readIssues();
            issues[update.issue] ??= { status: null, title: null };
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
