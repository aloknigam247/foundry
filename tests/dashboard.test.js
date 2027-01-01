const assert = require("node:assert/strict");
const { fork } = require("node:child_process");
const { once } = require("node:events");
const { chmodSync, copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } = require("node:fs");
const { connect } = require("node:net");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { after, before, beforeEach, test } = require("node:test");

const children = [];
const host = "127.0.0.1";
const methodNotAllowed = "HTTP/1.1 405 Method Not Allowed\r\nAllow: GET, HEAD\r\nConnection: close\r\n\r\n";
const openIssues = "#5 Five\n#7 Ünïcode | ✓\n#8 Eight\n";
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
const testFolder = mkdtempSync(join(tmpdir(), "foundry-dashboard-"));
const ghCalls = join(testFolder, "gh_calls.jsonl");
const ghResult = join(testFolder, "gh.json");
const statusFolder = join(testFolder, "tmp");
const statusFile = join(statusFolder, "foundry_status.json");
let dashboard;
let port;

function startDashboard(listenPort) {
    const child = fork(join(testFolder, "dashboard.js"), {
        env: {
            ...process.env,
            FOUNDRY_TEST_GH: ghResult,
            FOUNDRY_TEST_GH_CALLS: ghCalls,
            FOUNDRY_TEST_PORT: String(listenPort),
        },
        execArgv: ["--require", join(__dirname, "listen_preload.js"), "--require", join(__dirname, "gh_preload.js")],
        stdio: ["ignore", "ignore", "pipe", "ipc"],
    });

    child.stderrText = "";
    child.stderr.setEncoding("utf8").on("data", text => {
        child.stderrText += text;
    });

    children.push(child);
    return child;
}

function get(path = "/status", method = "GET") {
    return fetch(`http://${host}:${port}${path}`, { method });
}

function mockGh(result) {
    const commandResult = typeof result === "string" ? { stdout: result } : result;
    writeFileSync(ghResult, JSON.stringify(commandResult));
}

// Sends an object as JSON, or a string as the raw body.
function update(body) {
    const text = typeof body === "string" ? body : JSON.stringify(body);
    return fetch(`http://${host}:${port}/update`, { body: text, method: "POST" });
}

async function expectUpdate(body, code, text = "") {
    const response = await update(body);
    assert.equal(response.status, code, JSON.stringify(body));
    assert.equal(await response.text(), text);
}

function sendRawRequest(request) {
    return new Promise((resolve, reject) => {
        const chunks = [];
        const socket = connect(port, host, () => socket.write(request));
        socket.on("data", chunk => chunks.push(chunk));
        socket.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
        socket.on("error", reject);
    });
}

async function expectStatus(code, body) {
    const response = await get();
    assert.equal(response.status, code);
    assert.equal(await response.text(), body);
    return response;
}

function readSavedIssues() {
    return JSON.parse(readFileSync(statusFile, "utf8"));
}

async function fetchDashboardJson() {
    const response = await fetch(`http://${host}:${port}/status`, { headers: { Accept: "application/json" } });
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("content-type"), "application/json; charset=utf-8");

    return response.json();
}

async function launchDashboard() {
    dashboard = startDashboard(0);
    [{ port }] = await Promise.race([
        once(dashboard, "message"),
        once(dashboard, "exit").then(([code]) => Promise.reject(new Error(`Dashboard exited with ${code}`))),
    ]);
}

async function restartDashboard() {
    const closed = once(dashboard, "close");
    dashboard.kill();
    await closed;

    await launchDashboard();
}

before(async () => {
    copyFileSync(join(__dirname, "..", "dashboard.js"), join(testFolder, "dashboard.js"));
    mkdirSync(statusFolder);
    await launchDashboard();
});

beforeEach(() => {
    rmSync(statusFile, { force: true });
    mockGh(openIssues);
});

after(async () => {
    const running = children.filter(child => child.exitCode === null && child.signalCode === null);
    await Promise.all(
        running.map(child => {
            const closed = once(child, "close");
            child.kill();
            return closed;
        }),
    );

    rmSync(testFolder, { force: true, recursive: true });
});

test("unreadable and malformed issue lists are not overwritten", async () => {
    mkdirSync(statusFile);
    await expectStatus(500, "Cannot read Foundry status: EISDIR");
    rmSync(statusFile, { recursive: true });

    for (const invalidList of ["", "[]", "null", '{"5":null}', '{"5":{"open":true,"title":null,"status":null}}']) {
        writeFileSync(statusFile, invalidList);

        assert.equal((await get()).status, 500);
        assert.equal((await update({ issue: 5, stage: "planning" })).status, 500);
        assert.equal(readFileSync(statusFile, "utf8"), invalidList);
    }
});

test("current shows the active issue's latest stage and backlog the other open issues", async () => {
    mockGh(openIssues);
    rmSync(ghCalls, { force: true });

    await expectUpdate({ issue: 7, stage: "selecting" }, 204);
    const response = await expectStatus(200, "Current\n#7 Ünïcode | ✓ | selecting\n\nBacklog\n#5 Five\n#8 Eight");
    assert.equal(response.headers.get("content-type"), "text/plain; charset=utf-8");
    assert.equal(response.headers.get("cache-control"), "no-store");

    await expectUpdate({ issue: 7, stage: "plan-approval" }, 204);
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\n#5 Five\n#8 Eight");

    const expectedCall = {
        args: [
            "api",
            "--paginate",
            "--jq",
            '.[] | select(.pull_request | not) | "#\\(.number) \\(.title)"',
            "repos/aloknigam247/foundry/issues?state=open&sort=created&direction=asc&per_page=100",
        ],
        file: "gh",
        options: { timeout: 10000 },
    };
    const callLines = readFileSync(ghCalls, "utf8").trim().split("\n");
    const actualCalls = callLines.map(line => JSON.parse(line));
    assert.deepEqual(actualCalls, [expectedCall, expectedCall]);
});

test("without an active issue every open issue is in the backlog", async () => {
    mockGh(openIssues);
    const expected = "Current\nNo active issue\n\nBacklog\n#5 Five\n#7 Ünïcode | ✓\n#8 Eight";
    rmSync(statusFile, { force: true });
    await expectStatus(200, expected);

    for (const stage of ["completed", "stopped: plan | rejected"]) {
        await expectUpdate({ issue: 7, stage }, 204);
        await expectStatus(200, expected);
        assert.deepEqual((await fetchDashboardJson()).issues[7], { open: true, status: stage, title: "Ünïcode | ✓" });
    }
});

test("backlog drops only the active issue number and keeps gh's order", async () => {
    mockGh("#1 One\n#5 Five\n#7 Ünïcode | ✓\n#8 Eight\n#70 Seventy\n#120 Late\n");
    await expectUpdate({ issue: 7, stage: "implementing" }, 204);
    await expectStatus(
        200,
        "Current\n#7 Ünïcode | ✓ | implementing\n\nBacklog\n#1 One\n#5 Five\n#8 Eight\n#70 Seventy\n#120 Late",
    );
});

test("backlog shows a newly opened issue on the next reload", async () => {
    mockGh("#7 Ünïcode | ✓\n");
    await expectUpdate({ issue: 7, stage: "implementing" }, 204);
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | implementing\n\nBacklog");

    mockGh("#7 Ünïcode | ✓\n#9 Nine\n");
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | implementing\n\nBacklog\n#9 Nine");
});

test("a failed first fetch shows active numbers without titles or a partial backlog", async () => {
    mockGh({ code: 1, stderr: "gh: Server Error (HTTP 502)\n", stdout: '#5 Five\n{"message":"Server Error"}' });
    await expectUpdate({ issue: 7, stage: "plan-approval" }, 204);
    await expectUpdate({ issue: 8, stage: "completed" }, 204);
    const savedStatus = readFileSync(statusFile, "utf8");

    await expectStatus(
        200,
        "Current\n#7 | plan-approval\n\nBacklog\n\nCannot load open issues: gh: Server Error (HTTP 502)",
    );
    assert.equal(readFileSync(statusFile, "utf8"), savedStatus);

    mockGh(openIssues);
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\n#5 Five\n#8 Eight");
});

test("a missing or timed-out gh keeps the latest reports and cached titles across restarts", async () => {
    await expectUpdate({ issue: 7, stage: "planning" }, 204);
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | planning\n\nBacklog\n#5 Five\n#8 Eight");
    await restartDashboard();

    await expectUpdate({ issue: 7, stage: "plan-approval" }, 204);
    const pageWithError =
        "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\n#5 Five\n#8 Eight\n\nCannot load open issues: ";
    const savedStatus = readFileSync(statusFile, "utf8");

    mockGh({ code: 1, message: "spawn gh ENOENT" });
    await expectStatus(200, `${pageWithError}spawn gh ENOENT`);
    assert.equal(readFileSync(statusFile, "utf8"), savedStatus);

    mockGh({ code: 1, message: "Command failed: gh api\n", stdout: "#5 Five\n" });
    await expectStatus(200, `${pageWithError}Command failed: gh api`);
    assert.equal(readFileSync(statusFile, "utf8"), savedStatus);

    mockGh("#5 Five\ninvalid\n");
    await expectStatus(200, `${pageWithError}Invalid GitHub issue list`);
    assert.equal(readFileSync(statusFile, "utf8"), savedStatus);

    mockGh("#7 Renamed | stopped: example\n#9 Nine\n");
    await expectStatus(200, "Current\n#7 Renamed | stopped: example | plan-approval\n\nBacklog\n#9 Nine");
    mockGh("");
    await expectStatus(200, "Current\n#7 Renamed | stopped: example | plan-approval\n\nBacklog");
});

test("updates create the status file and reload shows the latest stage", async () => {
    mockGh(openIssues);
    rmSync(statusFolder, { force: true, recursive: true });
    await expectUpdate({ stage: "launched" }, 204);
    assert.throws(() => readFileSync(statusFile), { code: "ENOENT" });

    for (const stage of ["selecting", "plan-approval", "plan-rejected", "planning", "plan-approval"]) {
        await expectUpdate({ issue: 7, stage }, 204);
        assert.deepEqual(readSavedIssues(), { 7: { open: false, status: stage, title: null } });
    }

    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\n#5 Five\n#8 Eight");
});

test("every stage is accepted with and without an issue", async () => {
    for (const stage of [...stages, "stopped: plan | rejected"]) {
        await expectUpdate({ issue: 7, stage }, 204);
        const savedStatus = readFileSync(statusFile, "utf8");

        await expectUpdate({ stage }, 204);
        assert.equal(readFileSync(statusFile, "utf8"), savedStatus);
        assert.equal(readSavedIssues()[7].status, stage);
    }
});

test("interleaved progress, completion and retries change only the reported issue", async () => {
    writeFileSync(ghCalls, "");
    await expectUpdate({ issue: 5, stage: "planning" }, 204);
    await expectUpdate({ issue: 7, stage: "plan-approval" }, 204);
    await expectUpdate({ issue: 5, stage: "awaiting-merge" }, 204);
    assert.equal(readFileSync(ghCalls, "utf8"), "");

    const bothActive = "Current\n#5 Five | awaiting-merge\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\n#8 Eight";
    const issueAwaitingApproval = { open: true, status: "plan-approval", title: "Ünïcode | ✓" };
    await expectStatus(200, bothActive);
    assert.deepEqual(await fetchDashboardJson(), {
        error: null,
        issues: {
            5: { open: true, status: "awaiting-merge", title: "Five" },
            7: issueAwaitingApproval,
            8: { open: true, status: null, title: "Eight" },
        },
    });

    for (const stage of ["completed", "stopped: cancelled"]) {
        await expectUpdate({ issue: 5, stage }, 204);
        assert.deepEqual(readSavedIssues()[7], issueAwaitingApproval);
        await expectStatus(200, "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\n#5 Five\n#8 Eight");

        const { issues } = await fetchDashboardJson();
        assert.equal(issues[5].status, stage);
        assert.deepEqual(issues[7], issueAwaitingApproval);

        await expectUpdate({ issue: 5, stage: "awaiting-merge" }, 204);
        await expectStatus(200, bothActive);
    }
});

test("closed issues keep their outcomes without returning to the cached backlog", async () => {
    await expectUpdate({ issue: 5, stage: "post-merge" }, 204);
    await expectUpdate({ issue: 8, stage: "stopped: cancelled" }, 204);
    await expectStatus(200, "Current\n#5 Five | post-merge\n\nBacklog\n#7 Ünïcode | ✓\n#8 Eight");

    mockGh("#7 Seven\n");
    await expectStatus(200, "Current\n#5 Five | post-merge\n\nBacklog\n#7 Seven");
    await expectUpdate({ issue: 5, stage: "completed" }, 204);

    mockGh({ code: 1, stderr: "offline" });
    await restartDashboard();
    await expectStatus(200, "Current\nNo active issue\n\nBacklog\n#7 Seven\n\nCannot load open issues: offline");
    assert.deepEqual(await fetchDashboardJson(), {
        error: "Cannot load open issues: offline",
        issues: {
            5: { open: false, status: "completed", title: "Five" },
            7: { open: true, status: null, title: "Seven" },
            8: { open: false, status: "stopped: cancelled", title: "Eight" },
        },
    });
});

test("overlapping page loads share a fetch without losing a concurrent update", { timeout: 10000 }, async () => {
    writeFileSync(ghCalls, "");
    mockGh({ hold: true, stdout: openIssues });

    // Send both requests on one connection before releasing the GitHub response.
    const request = "GET /status HTTP/1.1\r\nHost: localhost\r\n";
    const fetchStarted = once(dashboard, "message");
    const pendingPages = sendRawRequest(`${request}\r\n${request}Connection: close\r\n\r\n`);
    await fetchStarted;

    try {
        await expectUpdate({ issue: 5, stage: "planning" }, 204);
    } finally {
        dashboard.send("release");
    }

    const expected = "Current\n#5 Five | planning\n\nBacklog\n#7 Ünïcode | ✓\n#8 Eight";
    const responses = (await pendingPages).split("HTTP/1.1 200 OK").slice(1);
    assert.equal(responses.length, 2);
    for (const response of responses) {
        assert.ok(response.includes(expected));
    }
    assert.deepEqual(readSavedIssues()[5], { open: true, status: "planning", title: "Five" });
    assert.equal(readFileSync(ghCalls, "utf8").trim().split("\n").length, 1);

    mockGh("#5 Renamed\n");
    await expectStatus(200, "Current\n#5 Renamed | planning\n\nBacklog");
});

test("invalid updates and page writes leave the status unchanged", async () => {
    await expectUpdate({ issue: 7, stage: "planning" }, 204);
    const saved = readFileSync(statusFile, "utf8");

    for (const body of [
        {},
        { issue: 7 },
        { stage: 7 },
        { issue: 0, stage: "planning" },
        { issue: -1, stage: "planning" },
        { issue: 1.2, stage: "planning" },
        { issue: Number.MAX_SAFE_INTEGER + 1, stage: "planning" },
        { issue: "7", stage: "planning" },
        { issue: null, stage: "planning" },
        "null",
        "[]",
        '"planning"',
        "planning",
        "",
        { issue: "", stage: "planning" },
        { issue: "#7 Title", stage: "planning" },
        { issue: 7, stage: "reviewing" },
        { stage: "selecting\nplanning" },
        { stage: "planning\r\n" },
        { stage: "stopped: " },
    ]) {
        await expectUpdate(body, 400, "Invalid Foundry status.");
    }

    const pageWrite = await get("/status", "POST");
    assert.equal(pageWrite.status, 405);
    assert.equal(pageWrite.headers.get("allow"), "GET, HEAD");
    assert.equal((await get("/update")).status, 404);
    assert.equal((await get("/")).status, 404);

    assert.equal(readFileSync(statusFile, "utf8"), saved);
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | planning\n\nBacklog\n#5 Five\n#8 Eight");
});

test("an update split inside a UTF-8 character is saved intact", async () => {
    await expectUpdate({ stage: "selecting" }, 204);
    const body = Buffer.from(JSON.stringify({ issue: 7, stage: "stopped: Ünïcode | ✓" }));
    const split = body.indexOf(Buffer.from("Ü")) + 1;
    const chunk = part => Buffer.concat([Buffer.from(`${part.length.toString(16)}\r\n`), part, Buffer.from("\r\n")]);

    const response = await sendRawRequest(
        Buffer.concat([
            Buffer.from(
                `POST /update HTTP/1.1\r\nHost: ${host}\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n`,
            ),
            chunk(body.subarray(0, split)),
            chunk(body.subarray(split)),
            Buffer.from("0\r\n\r\n"),
        ]),
    );

    assert.match(response, /^HTTP\/1\.1 204 No Content\r\n/);
    assert.equal(readSavedIssues()[7].status, "stopped: Ünïcode | ✓");
});

test("a failed save keeps the previous status", async () => {
    mockGh(openIssues);
    await expectUpdate({ issue: 7, stage: "planning" }, 204);
    const saved = readFileSync(statusFile, "utf8");

    chmodSync(statusFile, 0o444);
    try {
        await expectUpdate({ issue: 7, stage: "implementing" }, 500, "Cannot save Foundry status: EPERM");
        await expectStatus(500, "Cannot save Foundry status: EPERM");
        assert.equal(readFileSync(statusFile, "utf8"), saved);
    } finally {
        chmodSync(statusFile, 0o666);
    }

    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | planning\n\nBacklog\n#5 Five\n#8 Eight");
    await expectUpdate({ issue: 7, stage: "implementing" }, 204);
    assert.equal(readSavedIssues()[7].status, "implementing");
});

test("HTTP methods and paths", async () => {
    assert.equal((await get()).status, 200);
    assert.equal((await get("/status", "HEAD")).status, 200);
    assert.equal((await get("/x")).status, 404);

    await expectUpdate({ issue: 7, stage: "planning" }, 204);
    const put = await fetch(`http://${host}:${port}/update`, {
        body: JSON.stringify({ issue: 7, stage: "completed" }),
        method: "PUT",
    });
    assert.equal(put.status, 405);
    assert.equal(put.headers.get("allow"), "GET, HEAD");
    assert.equal(readSavedIssues()[7].status, "planning");

    const head = await sendRawRequest(`HEAD /status HTTP/1.1\r\nHost: ${host}\r\nConnection: close\r\n\r\n`);
    assert.match(head, /^HTTP\/1\.1 200 OK\r\n/);
    assert.equal(head.slice(head.indexOf("\r\n\r\n") + 4), "");
});

test("unrecognized methods and CONNECT get 405", async () => {
    assert.equal(await sendRawRequest(`BREW / HTTP/1.1\r\nHost: ${host}\r\n\r\n`), methodNotAllowed);
    assert.equal(await sendRawRequest("CONNECT host:1 HTTP/1.1\r\nHost: host:1\r\n\r\n"), methodNotAllowed);
});

test("a second dashboard on the same port exits with code 1", { timeout: 10_000 }, async () => {
    await expectUpdate({ issue: 7, stage: "planning" }, 204);
    const secondDashboard = startDashboard(port);
    const [code] = await once(secondDashboard, "close");

    assert.equal(code, 1);
    assert.match(secondDashboard.stderrText, /^Dashboard failed: listen EADDRINUSE/);
    assert.equal(readSavedIssues()[7].status, "planning");
    assert.equal((await get()).status, 200);

    await expectUpdate({ issue: 7, stage: "implementing" }, 204);
    assert.equal(readSavedIssues()[7].status, "implementing");
});
