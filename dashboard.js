const { execFile } = require("node:child_process");
const { mkdirSync, readFileSync, renameSync, writeFileSync } = require("node:fs");
const { createServer } = require("node:http");
const { dirname, join } = require("node:path");

const host = "127.0.0.1";
const issuePattern = /^#\d+ .+$/;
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
let lastStatus = "";
const stagePattern = new RegExp(`^(?:${stages.join("|")}|stopped: .+)$`);
const statusFile = join(__dirname, "tmp", "foundry_status.txt");
const temporaryStatusFile = `${statusFile}.tmp`;

function sendDashboard(response, status) {
    // A stop reason can itself contain " | ", so the stage is not simply the text after the last separator.
    const finished = status.endsWith(" | completed") || status.includes(" | stopped: ");
    const activeIssueMatch = finished ? null : /^#(\d+) .* \| /.exec(status);
    const activeIssuePrefix = activeIssueMatch && `#${activeIssueMatch[1]} `;
    const current = activeIssueMatch ? status : "No active issue";

    execFile("gh", openIssueArgs, { timeout: 10_000 }, (error, stdout, stderr) => {
        // On a failed page gh has already printed earlier pages, so any stdout would be a partial list.
        const backlog = error
            ? [`Cannot load open issues: ${stderr.trim() || error.message.trim()}`]
            : stdout.split("\n").filter(line => line && !(activeIssuePrefix && line.startsWith(activeIssuePrefix)));

        response.end(["Current", current, "", "Backlog", ...backlog].join("\n"));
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

    // An empty file can be mid-write. A missing file clears the previous status.
    try {
        lastStatus = readFileSync(statusFile, "utf8").trim() || lastStatus;
    } catch (error) {
        if (error.code !== "ENOENT") {
            return response.writeHead(500).end(`Cannot read Foundry status: ${error.code}`);
        }
        lastStatus = "";
    }

    sendDashboard(response, lastStatus);
}

// Returns the status line an update describes, or null when the update is invalid.
function readUpdate(body) {
    let update;
    try {
        update = JSON.parse(body);
    } catch {
        return null;
    }

    const { issue, stage } = update ?? {};
    if (typeof stage !== "string" || !stagePattern.test(stage)) return null;
    if (issue === undefined) return stage;
    if (typeof issue !== "string" || !issuePattern.test(issue)) return null;
    return `${issue} | ${stage}`;
}

function saveStatus(request, response) {
    const chunks = [];
    request.on("data", chunk => chunks.push(chunk));
    request.on("end", () => {
        const status = readUpdate(Buffer.concat(chunks).toString("utf8"));
        if (status === null) {
            return response.writeHead(400).end("Invalid Foundry status.");
        }

        // Saving through a temporary file keeps the previous status when a write fails.
        try {
            mkdirSync(dirname(statusFile), { recursive: true });
            writeFileSync(temporaryStatusFile, status);
            renameSync(temporaryStatusFile, statusFile);
        } catch (error) {
            return response.writeHead(500).end(`Cannot save Foundry status: ${error.code}`);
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
