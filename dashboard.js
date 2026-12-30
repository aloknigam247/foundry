const { execFile } = require("node:child_process");
const { readFileSync } = require("node:fs");
const { createServer } = require("node:http");
const { join } = require("node:path");

const host = "127.0.0.1";
const openIssueArgs = [
    "api",
    "--paginate",
    "--jq",
    '.[] | select(.pull_request | not) | "#\\(.number) \\(.title)"',
    "repos/aloknigam247/foundry/issues?state=open&sort=created&direction=asc&per_page=100",
];
const port = 4317;
let lastStatus = "";
const statusFile = join(__dirname, "tmp", "foundry_status.txt");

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

    if (request.method !== "GET" && request.method !== "HEAD") {
        return response.writeHead(405, { Allow: "GET, HEAD" }).end();
    }
    if (request.url !== "/") {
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
server.listen(port, host, () => console.log(`http://${host}:${port}/`));
