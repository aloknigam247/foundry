const { Database } = require("bun:sqlite");
const { afterEach, beforeEach, expect, test } = require("bun:test");
const {
    cpSync,
    existsSync,
    mkdirSync,
    mkdtempSync,
    readdirSync,
    readFileSync,
    rmSync,
    writeFileSync,
} = require("node:fs");
const { tmpdir } = require("node:os");
const { join } = require("node:path");

const plugin = join(__dirname, "..", "collector");
const question = "Approve the plan?";
const title = 'Made-up "title" é — ✓';
let config;
let database;
let logFile;
let project;
let root;

beforeEach(() => {
    root = mkdtempSync(join(tmpdir(), "foundry-collector-"));
    config = join(root, "config");
    database = join(config, "foundry", "quality.db");
    logFile = join(config, "foundry", "quality.log");
    project = join(root, "project");
    mkdirSync(join(config, "foundry"), { recursive: true });
    mkdirSync(project);
});

afterEach(() => {
    rmSync(root, { force: true, recursive: true });
});

function writePlan(issue, session, body = "Step one.") {
    const text =
        `---\nrepo: owner/name\nissue: "${title.replaceAll('"', '\\"')} #${issue}"\ntype: feat\nsession: ${session}\n` +
        `---\n\n# Made-up plan\n\n${body}\n`;

    mkdirSync(join(project, "tmp"), { recursive: true });
    writeFileSync(join(project, "tmp", `fix-issue-${issue}-plan.md`), text);

    return text;
}

function answer(sessionId, timestamp, response) {
    return {
        cwd: project,
        sessionId,
        timestamp,
        toolArgs: { message: question, requestedSchema: {} },
        toolName: "ask_user",
        toolResult: { resultType: "success", textResultForLlm: `User responded: ${response}` },
    };
}

function chat(sessionId, timestamp, prompt) {
    return { cwd: project, prompt, sessionId, timestamp };
}

function startCollector(event, configHome = config) {
    const env = { ...process.env, COPILOT_PROJECT_DIR: project, XDG_CONFIG_HOME: configHome };
    if (configHome === null) {
        delete env.XDG_CONFIG_HOME;
    }

    return Bun.spawn([process.execPath, join(plugin, "collector.js")], {
        cwd: root,
        env,
        stderr: "pipe",
        stdin: new Response(typeof event === "string" ? event : JSON.stringify(event)),
        stdout: "pipe",
    });
}

async function expectQuietExit(child) {
    const [exitCode, stdout, stderr] = await Promise.all([
        child.exited,
        new Response(child.stdout).text(),
        new Response(child.stderr).text(),
    ]);

    expect({ exitCode, stderr, stdout }).toEqual({ exitCode: 0, stderr: "", stdout: "" });
}

async function run(event, configHome) {
    const collector = startCollector(event, configHome);
    await expectQuietExit(collector);
}

function rows(sql) {
    const db = new Database(database, { readonly: true });
    try {
        return db.query(sql).all();
    } finally {
        db.close();
    }
}

function versions() {
    return rows("SELECT run, step, session, time, text FROM versions ORDER BY rowid");
}

function messages() {
    return rows("SELECT session, time, question, text FROM messages ORDER BY rowid");
}

test("saves each changed plan with the answers", async () => {
    const first = writePlan(7, "s1");
    await run(answer("s1", 1000, "change step one"));
    const second = writePlan(7, "s1", "Step one, changed.");
    await run(answer("s1", 2000, "accept"));

    expect(rows("SELECT id, repo, issue, title FROM runs")).toEqual([{ id: 1, issue: 7, repo: "owner/name", title }]);
    expect(versions()).toEqual([
        { run: 1, session: "s1", step: "plan", text: first, time: 1000 },
        { run: 1, session: "s1", step: "plan", text: second, time: 2000 },
    ]);
    expect(messages()).toEqual([
        { question, session: "s1", text: "change step one", time: 1000 },
        { question, session: "s1", text: "accept", time: 2000 },
    ]);

    await run(answer("s1", 3000, "ok"));
    expect(versions()).toHaveLength(2);
    expect(messages()).toHaveLength(3);

    writePlan(7, "s1");
    await run(answer("s1", 4000, "undo the change"));
    expect(versions().map(version => [version.time, version.text])).toEqual([
        [1000, first],
        [2000, second],
        [4000, first],
    ]);
    expect(existsSync(logFile)).toBe(false);
});

test("saves the chat explanation after a rejected plan is deleted", async () => {
    writePlan(7, "s1");
    await run(answer("s1", 1000, "reject"));
    rmSync(join(project, "tmp", "fix-issue-7-plan.md"));
    await run(chat("s1", 2000, "Made-up reason é — ✓"));

    expect(versions()).toHaveLength(1);
    expect(messages()).toEqual([
        { question, session: "s1", text: "reject", time: 1000 },
        { question: null, session: "s1", text: "Made-up reason é — ✓", time: 2000 },
    ]);
});

test("saves changed plans on chat messages", async () => {
    const first = writePlan(7, "s1");
    await run(chat("s1", 1000, "Made-up first chat"));
    const second = writePlan(7, "s1", "Changed through the shell.").replaceAll("\n", "\r\n");
    writeFileSync(join(project, "tmp", "fix-issue-7-plan.md"), second);
    await run(chat("s1", 2000, "Made-up second chat"));

    expect(versions().map(version => [version.time, version.text])).toEqual([
        [1000, first],
        [2000, second],
    ]);
    expect(messages()).toEqual([
        { question: null, session: "s1", text: "Made-up first chat", time: 1000 },
        { question: null, session: "s1", text: "Made-up second chat", time: 2000 },
    ]);
});

test("saves nothing for a session without a plan", async () => {
    await run(chat("s1", 1000, "Made-up chat"));

    expect(rows("SELECT * FROM runs")).toEqual([]);
    expect(versions()).toEqual([]);
    expect(messages()).toEqual([]);

    writePlan(7, "s2");
    await run(answer("s2", 2000, "accept"));
    await run(chat("s1", 3000, "Made-up chat again"));

    expect(versions().map(version => version.session)).toEqual(["s2"]);
    expect(messages().map(message => message.session)).toEqual(["s2"]);
});

test("skips Copilot notification prompts", async () => {
    writePlan(7, "s1");
    await run(answer("s1", 1000, "accept"));
    writePlan(7, "s1", "Changed while a subagent ran.");
    await run(chat("s1", 2000, '<system_notification>\nAgent "x" has finished.\n</system_notification>'));

    expect(versions()).toHaveLength(1);
    expect(messages()).toHaveLength(1);
});

test("saves both sessions after waiting for another writer", async () => {
    const plans = { s1: writePlan(7, "s1"), s2: writePlan(8, "s2") };

    // COMMIT must wait while a starting child briefly reads the schema.
    const lockHolder = new Database(database);
    lockHolder.run("PRAGMA busy_timeout = 10000");
    lockHolder.run("BEGIN IMMEDIATE");

    const children = [startCollector(answer("s1", 1000, "one")), startCollector(answer("s2", 1000, "two"))];
    try {
        await Bun.sleep(6000);
        expect(children.map(child => child.exitCode)).toEqual([null, null]);
    } finally {
        lockHolder.run("COMMIT");
        lockHolder.close();
    }
    await Promise.all(children.map(expectQuietExit));

    expect(
        rows("SELECT v.session, r.issue, v.text FROM versions v JOIN runs r ON r.id = v.run ORDER BY v.session"),
    ).toEqual([
        { issue: 7, session: "s1", text: plans.s1 },
        { issue: 8, session: "s2", text: plans.s2 },
    ]);
    expect(rows("SELECT session, text FROM messages ORDER BY session")).toEqual([
        { session: "s1", text: "one" },
        { session: "s2", text: "two" },
    ]);
    expect(existsSync(logFile)).toBe(false);
});

test("keeps one run for an issue across sessions", async () => {
    writePlan(7, "s1");
    await run(answer("s1", 1000, "reject"));
    writePlan(7, "s2", "A new attempt.");
    await run(answer("s2", 2000, "accept"));

    expect(rows("SELECT id FROM runs")).toEqual([{ id: 1 }]);
    expect(rows("SELECT run, session FROM versions ORDER BY rowid")).toEqual([
        { run: 1, session: "s1" },
        { run: 1, session: "s2" },
    ]);
});

test("logs and skips plans it cannot parse or save", async () => {
    const text = writePlan(7, "s1");
    writeFileSync(join(project, "tmp", "fix-issue-9-plan.md"), "---\nissue: [unclosed\n---\n");
    writeFileSync(join(project, "tmp", "fix-issue-10-plan.md"), '---\nissue: "Made-up #10"\nsession: s1\n---\n');
    await run(answer("s1", 1000, "accept"));

    expect(versions().map(version => version.text)).toEqual([text]);
    expect(messages()).toHaveLength(1);
    const log = readFileSync(logFile, "utf8");
    expect(log).toContain("fix-issue-9-plan.md");
    expect(log).toContain("fix-issue-10-plan.md: Error: The plan has no repo.");
});

test("logs hook input it cannot parse", async () => {
    writePlan(7, "s1");
    await run("{made-up broken input");

    expect(existsSync(database)).toBe(false);
    expect(readFileSync(logFile, "utf8")).toContain("SyntaxError");
});

test("logs a database error", async () => {
    writePlan(7, "s1");
    mkdirSync(database);
    await run(answer("s1", 1000, "accept"));

    expect(readFileSync(logFile, "utf8")).toMatch(/^\d{4}-\d{2}-\d{2}T.* SQLiteError/);
});

test("exits quietly when the log cannot be written either", async () => {
    writePlan(7, "s1");
    mkdirSync(database);
    mkdirSync(logFile);
    await run(answer("s1", 1000, "accept"));
});

test("rolls back the plan version when the message cannot be saved", async () => {
    writePlan(7, "s1");
    await run(answer("s1", 1000, "accept"));

    const db = new Database(database);
    db.run("CREATE TRIGGER fail BEFORE INSERT ON messages BEGIN SELECT RAISE(ABORT, 'made-up failure'); END");
    db.close();

    writePlan(7, "s1", "Changed before a failed save.");
    await run(answer("s1", 2000, "accept again"));

    expect(versions()).toHaveLength(1);
    expect(messages()).toHaveLength(1);
    expect(readFileSync(logFile, "utf8")).toContain("made-up failure");
});

test("runs the collector through the plugin's hook commands", async () => {
    const { hooks } = JSON.parse(readFileSync(join(plugin, "hooks.json"), "utf8"));
    const pluginRoot = join(root, "plug in");

    expect(JSON.parse(readFileSync(join(plugin, "plugin.json"), "utf8")).name).toBe("collector");
    expect(Object.keys(hooks).sort()).toEqual(["postToolUse", "userPromptSubmitted"]);
    expect(hooks.postToolUse.map(hook => [hook.type, hook.matcher])).toEqual([["command", "ask_user"]]);
    expect(hooks.userPromptSubmitted.map(hook => [hook.type, hook.matcher])).toEqual([["command", undefined]]);

    cpSync(plugin, pluginRoot, { recursive: true });
    writePlan(7, "s1");

    const events = { postToolUse: answer("s1", 1000, "accept"), userPromptSubmitted: chat("s1", 2000, "Made-up chat") };
    for (const hookName of ["postToolUse", "userPromptSubmitted"]) {
        const command = hooks[hookName][0].powershell;
        const child = Bun.spawn(["pwsh", "-NoProfile", "-NoLogo", "-Command", command], {
            cwd: pluginRoot,
            env: {
                ...process.env,
                COPILOT_PLUGIN_ROOT: pluginRoot,
                COPILOT_PROJECT_DIR: project,
                XDG_CONFIG_HOME: config,
            },
            stderr: "pipe",
            stdin: new Response(JSON.stringify(events[hookName])),
            stdout: "pipe",
        });
        await expectQuietExit(child);
    }

    expect(messages().map(message => message.text)).toEqual(["accept", "Made-up chat"]);
});

test("writes nothing without a fully qualified config folder", async () => {
    writePlan(7, "s1");
    mkdirSync(join(root, "relative", "foundry"), { recursive: true });
    // Without its drive letter the real config folder is drive-root-relative but still resolves on the same drive.
    for (const configHome of [null, "relative", config.slice(2)]) {
        await run(answer("s1", 1000, "accept"), configHome);
    }

    expect(readdirSync(join(root, "relative", "foundry"))).toEqual([]);
    expect(readdirSync(join(config, "foundry"))).toEqual([]);
    expect(existsSync(join(plugin, "foundry"))).toBe(false);
    expect(existsSync(join(plugin, "quality.db"))).toBe(false);
});

test("accepts a config folder that starts with two forward slashes", async () => {
    writePlan(7, "s1");
    await run(answer("s1", 1000, "accept"), `//./${config.replaceAll("\\", "/")}`);

    expect(messages()).toHaveLength(1);
});
