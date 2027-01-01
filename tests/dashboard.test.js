const assert = require("node:assert/strict");
const { fork } = require("node:child_process");
const { once } = require("node:events");
const { chmodSync, copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } = require("node:fs");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { after, before, beforeEach, test } = require("node:test");

const children = [];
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

    children.push(child);
    return child;
}

function mockGh(result) {
    writeFileSync(ghResult, JSON.stringify(result));
}

function saveIssues(issues) {
    mkdirSync(statusFolder, { recursive: true });
    writeFileSync(statusFile, JSON.stringify(issues));
}

function readSavedIssues() {
    return JSON.parse(readFileSync(statusFile, "utf8"));
}

function loadPage() {
    return fetch(`http://127.0.0.1:${port}/status`);
}

async function expectPage(current, backlog, error) {
    const lines = ["Current", ...current, "", "Backlog", ...backlog, ...(error ? ["", error] : [])];
    const response = await loadPage();

    assert.equal(await response.text(), lines.join("\n"));
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("content-type"), "text/plain; charset=utf-8");
}

async function expectUpdate(update, code, text = "") {
    const body = typeof update === "string" ? update : JSON.stringify(update);
    const response = await fetch(`http://127.0.0.1:${port}/update`, { body, method: "POST" });

    assert.equal(response.status, code, body);
    assert.equal(await response.text(), text);
}

before(
    async () => {
        copyFileSync(join(__dirname, "..", "dashboard.js"), join(testFolder, "dashboard.js"));
        dashboard = startDashboard(0);
        [{ port }] = await once(dashboard, "message");
    },
    { timeout: 10_000 },
);

beforeEach(() => {
    rmSync(statusFolder, { force: true, recursive: true });
    writeFileSync(ghCalls, "");
    mockGh({ stdout: "#5 Five\n#7 Ünïcode | ✓\n#12 Twelve\n" });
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

test("an update changes only its own issue and does not call gh", async () => {
    await expectUpdate({ issue: 5, stage: "planning" }, 204);
    await expectUpdate({ issue: 7, stage: "plan-approval" }, 204);
    await expectUpdate({ issue: 5, stage: "validating" }, 204);

    assert.deepEqual(readSavedIssues(), {
        5: { status: "validating", title: null },
        7: { status: "plan-approval", title: null },
    });
    assert.equal(readFileSync(ghCalls, "utf8"), "");

    await expectPage(["#5 Five | validating", "#7 Ünïcode | ✓ | plan-approval"], ["#12 Twelve"]);
});

test("every stage in the launcher's prompt is accepted", async () => {
    const launcher = readFileSync(join(__dirname, "..", "foundry.ps1"), "utf8");
    const stages = Array.from(launcher.matchAll(/^([a-z-]+): /gm), ([, stage]) => stage);
    assert.ok(stages.includes("planning"));

    for (const stage of stages) {
        await expectUpdate({ issue: 7, stage: stage === "stopped" ? "stopped: plan | rejected" : stage }, 204);
    }
});

test("an invalid update is refused and changes nothing", async () => {
    await expectUpdate({ issue: 7, stage: "planning" }, 204);

    for (const update of [{ issue: 7, stage: "reviewing" }, { stage: "planning" }, "planning"]) {
        await expectUpdate(update, 400, "Invalid Foundry status.");
    }

    assert.deepEqual(readSavedIssues(), { 7: { status: "planning", title: null } });
});

test("a page load fills titles and lists the other open issues in the backlog", async () => {
    await expectPage(["No active issue"], ["#5 Five", "#7 Ünïcode | ✓", "#12 Twelve"]);

    await expectUpdate({ issue: 7, stage: "implementing" }, 204);
    mockGh({ stdout: "#5 Renamed\n#7 Ünïcode | ✓\n#9 Nine\n" });
    await expectPage(["#7 Ünïcode | ✓ | implementing"], ["#5 Renamed", "#9 Nine"]);

    const { args, file, options } = JSON.parse(readFileSync(ghCalls, "utf8").split("\n")[0]);
    assert.deepEqual([file, options], ["gh", { timeout: 10_000 }]);
    assert.deepEqual(args, [
        "api",
        "--paginate",
        "--jq",
        '.[] | select(.pull_request | not) | "#\\(.number) \\(.title)"',
        "repos/aloknigam247/foundry/issues?state=open&sort=created&direction=asc&per_page=100",
    ]);
});

test("a finished issue moves to the backlog and leaves once it is closed", async () => {
    await expectUpdate({ issue: 5, stage: "completed" }, 204);
    await expectUpdate({ issue: 7, stage: "post-merge" }, 204);
    await expectUpdate({ issue: 12, stage: "stopped: cancelled" }, 204);
    await expectPage(["#7 Ünïcode | ✓ | post-merge"], ["#5 Five", "#12 Twelve"]);

    // Issue 7 is closed too, but its worker is still cleaning up.
    mockGh({ stdout: "" });
    await expectPage(["#7 Ünïcode | ✓ | post-merge"], []);
});

test("without titles yet, a gh failure shows issue numbers and the error", async () => {
    await expectUpdate({ issue: 7, stage: "planning" }, 204);
    mockGh({ code: 1, stderr: "gh: Server Error (HTTP 502)\n", stdout: "#5 Five\n" });

    await expectPage(["#7 | planning"], [], "Cannot load open issues: gh: Server Error (HTTP 502)");
});

test("a later gh failure shows the saved issues and the error", async () => {
    saveIssues({ 5: { status: null, title: "Five" }, 7: { status: "planning", title: "Seven" } });
    await expectUpdate({ issue: 7, stage: "implementing" }, 204);
    mockGh({ code: 1, message: "spawn gh ENOENT" });

    await expectPage(["#7 Seven | implementing"], ["#5 Five"], "Cannot load open issues: spawn gh ENOENT");
});

test("an update that arrives while gh runs is kept", { timeout: 10_000 }, async () => {
    saveIssues({ 5: { status: "planning", title: "Five" } });
    mockGh({ hold: true, stdout: "#5 Five\n" });

    const ghStarted = once(dashboard, "message");
    const pendingPage = loadPage();
    await ghStarted;

    try {
        await expectUpdate({ issue: 5, stage: "implementing" }, 204);
    } finally {
        dashboard.send("release");
    }

    assert.equal(await (await pendingPage).text(), "Current\n#5 Five | implementing\n\nBacklog");
    assert.equal(readSavedIssues()[5].status, "implementing");
});

test("a saved list that cannot be read is reported and not overwritten", async () => {
    mkdirSync(statusFolder);
    writeFileSync(statusFile, "{");

    const page = await loadPage();
    const message = await page.text();
    assert.equal(page.status, 500);
    assert.match(message, /^Cannot read Foundry status: /);

    await expectUpdate({ issue: 7, stage: "planning" }, 500, message);
    assert.equal(readFileSync(statusFile, "utf8"), "{");
});

test("a failed save is reported and keeps the previous list", async () => {
    await expectUpdate({ issue: 7, stage: "planning" }, 204);

    chmodSync(statusFile, 0o444);
    try {
        await expectUpdate({ issue: 7, stage: "implementing" }, 500, "Cannot save Foundry status: EPERM");
    } finally {
        chmodSync(statusFile, 0o666);
    }

    assert.equal(readSavedIssues()[7].status, "planning");
});

test("a second dashboard on the same port stops and keeps the saved list", { timeout: 10_000 }, async () => {
    await expectUpdate({ issue: 7, stage: "planning" }, 204);

    const secondDashboard = startDashboard(port);
    const chunks = [];
    secondDashboard.stderr.on("data", chunk => chunks.push(chunk));
    const [code] = await once(secondDashboard, "close");

    assert.equal(code, 1);
    assert.match(Buffer.concat(chunks).toString(), /^Dashboard failed: listen EADDRINUSE/);
    assert.equal(readSavedIssues()[7].status, "planning");
});
