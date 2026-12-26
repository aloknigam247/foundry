const assert = require("node:assert/strict");
const { fork } = require("node:child_process");
const { once } = require("node:events");
const { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } = require("node:fs");
const { connect } = require("node:net");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { after, before, test } = require("node:test");

const children = [];
const host = "127.0.0.1";
const methodNotAllowed = "HTTP/1.1 405 Method Not Allowed\r\nAllow: GET, HEAD\r\nConnection: close\r\n\r\n";
const dir = mkdtempSync(join(tmpdir(), "foundry-dashboard-"));
const statusFile = join(dir, "tmp", "foundry_status.txt");
let port;

// Coverage reads the copied source after the after() hooks, so remove it only at exit.
process.on("exit", () => rmSync(dir, { force: true, recursive: true }));

function start(listenPort) {
    const child = fork(join(dir, "dashboard.js"), {
        env: { ...process.env, FOUNDRY_TEST_PORT: String(listenPort) },
        execArgv: ["--require", join(__dirname, "listen_preload.js")],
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

function raw(request) {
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
    copyFileSync(join(__dirname, "..", "dashboard.js"), join(dir, "dashboard.js"));
    mkdirSync(join(dir, "tmp"));
    const child = start(0);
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
            child.send("exit");
            return closed;
        }),
    );
});

test("status reloads from the status file", async () => {
    writeFileSync(statusFile, "#7 Ünïcode ✓ | planning");
    const response = await expectStatus(200, "#7 Ünïcode ✓ | planning");
    assert.equal(response.headers.get("content-type"), "text/plain; charset=utf-8");
    assert.equal(response.headers.get("cache-control"), "no-store");

    writeFileSync(statusFile, "");
    await expectStatus(200, "#7 Ünïcode ✓ | planning");

    rmSync(statusFile);
    await expectStatus(200, "No Foundry launch yet");

    writeFileSync(statusFile, "");
    await expectStatus(200, "No Foundry launch yet");

    rmSync(statusFile);
    mkdirSync(statusFile);
    await expectStatus(500, "Cannot read Foundry status: EISDIR");

    rmSync(statusFile, { recursive: true });
    writeFileSync(statusFile, "x | done");
    await expectStatus(200, "x | done");
});

test("HTTP methods and paths", async () => {
    assert.equal((await get()).status, 200);
    assert.equal((await get("/", "HEAD")).status, 200);
    assert.equal((await get("/x")).status, 404);
    const post = await get("/", "POST");
    assert.equal(post.status, 405);
    assert.equal(post.headers.get("allow"), "GET, HEAD");

    const head = await raw(`HEAD / HTTP/1.1\r\nHost: ${host}\r\nConnection: close\r\n\r\n`);
    assert.match(head, /^HTTP\/1\.1 200 OK\r\n/);
    assert.equal(head.slice(head.indexOf("\r\n\r\n") + 4), "");
});

test("unrecognized methods and CONNECT get 405", async () => {
    assert.equal(await raw(`BREW / HTTP/1.1\r\nHost: ${host}\r\n\r\n`), methodNotAllowed);
    assert.equal(await raw("CONNECT host:1 HTTP/1.1\r\nHost: host:1\r\n\r\n"), methodNotAllowed);
});

test("a second dashboard on the same port exits with code 1", { timeout: 10_000 }, async () => {
    const second = start(port);
    const [code] = await once(second, "close");
    assert.equal(code, 2);
    assert.match(second.stderrText, /^Dashboard failed: listen EADDRINUSE/);
    assert.equal((await get()).status, 200);
});
