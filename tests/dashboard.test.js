const assert = require("node:assert/strict");
const { fork } = require("node:child_process");
const { once } = require("node:events");
const { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } = require("node:fs");
const { connect } = require("node:net");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { after, before, test } = require("node:test");

const children = [];
const host = "127.0.0.1";
const methodNotAllowed = "HTTP/1.1 405 Method Not Allowed\r\nAllow: GET, HEAD\r\nConnection: close\r\n\r\n";
const openIssues = "#5 Five\n#7 Ünïcode | ✓\n#8 Eight\n";
const testFolder = mkdtempSync(join(tmpdir(), "foundry-dashboard-"));
const ghCalls = join(testFolder, "gh_calls.jsonl");
const ghResult = join(testFolder, "gh.json");
const statusFile = join(testFolder, "tmp", "foundry_status.txt");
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

function get(path = "/", method = "GET") {
    return fetch(`http://${host}:${port}${path}`, { method });
}

function mockGh(result) {
    const commandResult = typeof result === "string" ? { stdout: result } : result;
    writeFileSync(ghResult, JSON.stringify(commandResult));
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

before(async () => {
    copyFileSync(join(__dirname, "..", "dashboard.js"), join(testFolder, "dashboard.js"));
    mkdirSync(join(testFolder, "tmp"));
    mockGh(openIssues);

    const child = startDashboard(0);
    [{ port }] = await Promise.race([
        once(child, "message"),
        once(child, "exit").then(([code]) => Promise.reject(new Error(`Dashboard exited with ${code}`))),
    ]);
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

test("status reloads from the status file", async () => {
    mockGh("");
    writeFileSync(statusFile, "#7 Ünïcode ✓ | planning");
    const response = await expectStatus(200, "Current\n#7 Ünïcode ✓ | planning\n\nBacklog");
    assert.equal(response.headers.get("content-type"), "text/plain; charset=utf-8");
    assert.equal(response.headers.get("cache-control"), "no-store");

    writeFileSync(statusFile, "");
    await expectStatus(200, "Current\n#7 Ünïcode ✓ | planning\n\nBacklog");

    rmSync(statusFile);
    await expectStatus(200, "Current\nNo active issue\n\nBacklog");

    writeFileSync(statusFile, "");
    await expectStatus(200, "Current\nNo active issue\n\nBacklog");

    rmSync(statusFile);
    mkdirSync(statusFile);
    await expectStatus(500, "Cannot read Foundry status: EISDIR");

    rmSync(statusFile, { recursive: true });
    writeFileSync(statusFile, "#7 Ünïcode ✓ | planning");
    await expectStatus(200, "Current\n#7 Ünïcode ✓ | planning\n\nBacklog");
});

test("current shows the active issue's latest stage and backlog the other open issues", async () => {
    mockGh(openIssues);
    rmSync(ghCalls, { force: true });
    writeFileSync(statusFile, "#7 Ünïcode | ✓ | selecting");
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | selecting\n\nBacklog\n#5 Five\n#8 Eight");

    writeFileSync(statusFile, "#7 Ünïcode | ✓ | plan-approval");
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

    for (const status of [
        "launched",
        "selecting",
        "stopped: dotFoundry preflight failed",
        "#7 Ünïcode | ✓ | completed",
        "#7 Ünïcode | ✓ | stopped: plan | rejected",
    ]) {
        writeFileSync(statusFile, status);
        await expectStatus(200, expected);
    }
});

test("backlog drops only the active issue number and keeps gh's order", async () => {
    mockGh("#1 One\n#5 Five\n#7 Ünïcode | ✓\n#8 Eight\n#70 Seventy\n#120 Late\n");
    writeFileSync(statusFile, "#7 Ünïcode | ✓ | implementing");
    await expectStatus(
        200,
        "Current\n#7 Ünïcode | ✓ | implementing\n\nBacklog\n#1 One\n#5 Five\n#8 Eight\n#70 Seventy\n#120 Late",
    );
});

test("backlog shows a newly opened issue on the next reload", async () => {
    mockGh("#7 Ünïcode | ✓\n");
    writeFileSync(statusFile, "#7 Ünïcode | ✓ | implementing");
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | implementing\n\nBacklog");

    mockGh("#7 Ünïcode | ✓\n#9 Nine\n");
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | implementing\n\nBacklog\n#9 Nine");
});

test("a failed page shows an error instead of a partial backlog", async () => {
    mockGh({ code: 1, stderr: "gh: Server Error (HTTP 502)\n", stdout: '#5 Five\n{"message":"Server Error"}' });
    writeFileSync(statusFile, "#7 Ünïcode | ✓ | plan-approval");
    await expectStatus(
        200,
        "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\nCannot load open issues: gh: Server Error (HTTP 502)",
    );

    mockGh(openIssues);
    await expectStatus(200, "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\n#5 Five\n#8 Eight");
});

test("a missing or timed-out gh shows the Node error", async () => {
    mockGh({ code: 1, message: "spawn gh ENOENT" });
    writeFileSync(statusFile, "#7 Ünïcode | ✓ | plan-approval");
    await expectStatus(
        200,
        "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\nCannot load open issues: spawn gh ENOENT",
    );

    mockGh({ code: 1, message: "Command failed: gh api\n", stdout: "#5 Five\n" });
    await expectStatus(
        200,
        "Current\n#7 Ünïcode | ✓ | plan-approval\n\nBacklog\nCannot load open issues: Command failed: gh api",
    );
});

test("HTTP methods and paths", async () => {
    assert.equal((await get()).status, 200);
    assert.equal((await get("/", "HEAD")).status, 200);
    assert.equal((await get("/x")).status, 404);

    const post = await get("/", "POST");
    assert.equal(post.status, 405);
    assert.equal(post.headers.get("allow"), "GET, HEAD");

    const head = await sendRawRequest(`HEAD / HTTP/1.1\r\nHost: ${host}\r\nConnection: close\r\n\r\n`);
    assert.match(head, /^HTTP\/1\.1 200 OK\r\n/);
    assert.equal(head.slice(head.indexOf("\r\n\r\n") + 4), "");
});

test("unrecognized methods and CONNECT get 405", async () => {
    assert.equal(await sendRawRequest(`BREW / HTTP/1.1\r\nHost: ${host}\r\n\r\n`), methodNotAllowed);
    assert.equal(await sendRawRequest("CONNECT host:1 HTTP/1.1\r\nHost: host:1\r\n\r\n"), methodNotAllowed);
});

test("a second dashboard on the same port exits with code 1", { timeout: 10_000 }, async () => {
    const secondDashboard = startDashboard(port);
    const [code] = await once(secondDashboard, "close");

    assert.equal(code, 1);
    assert.match(secondDashboard.stderrText, /^Dashboard failed: listen EADDRINUSE/);
    assert.equal((await get()).status, 200);
});
