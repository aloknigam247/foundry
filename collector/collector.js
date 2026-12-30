const { Database } = require("bun:sqlite");
const { appendFileSync, existsSync, readdirSync, readFileSync } = require("node:fs");
const { join } = require("node:path");

const configHome = process.env.XDG_CONFIG_HOME;

function readPlans(sessionId, logError) {
    const plans = [];
    const planFolder = join(process.env.COPILOT_PROJECT_DIR, "tmp");

    if (!existsSync(planFolder)) {
        return plans;
    }

    for (const fileName of readdirSync(planFolder)) {
        if (!/^fix-issue-\d+-plan\.md$/.test(fileName)) {
            continue;
        }

        // Workers share the caller's checkout, so another worker's bad plan must not block this session's saves.
        try {
            // Only the header between the first two "---" lines is YAML.
            const text = readFileSync(join(planFolder, fileName), "utf8");
            const plan = Bun.YAML.parse(/^---\r?\n([\s\S]*?)\r?\n---/.exec(text)[1]);

            if (plan.session !== sessionId) {
                continue;
            }

            // The issue field ends with the issue number, as in "Title #41".
            const [, title, issueNumber] = /^(.*) #(\d+)$/.exec(plan.issue);
            if (typeof plan.repo !== "string") {
                throw new Error("The plan has no repo.");
            }
            plans.push({ issue: Number(issueNumber), repo: plan.repo, text, title });
        } catch (error) {
            logError(`${fileName}: ${error.stack}`);
        }
    }

    return plans;
}

function saveChangedPlan(db, event, plan) {
    const { id: runId } = db
        .query(
            "INSERT INTO runs (repo, issue, title) VALUES (?, ?, ?) " +
                "ON CONFLICT (repo, issue) DO UPDATE SET title = excluded.title RETURNING id",
        )
        .get(plan.repo, plan.issue, plan.title);

    const lastVersion = db
        .query(
            "SELECT text FROM versions WHERE run = ? AND session = ? AND step = 'plan' " +
                "ORDER BY rowid DESC LIMIT 1",
        )
        .get(runId, event.sessionId);

    if (lastVersion?.text !== plan.text) {
        db.run("INSERT INTO versions (run, step, session, time, text) VALUES (?, 'plan', ?, ?, ?)", [
            runId,
            event.sessionId,
            event.timestamp,
            plan.text,
        ]);
    }
}

function save(event, plans, databasePath) {
    const isAnswer = event.toolResult !== undefined;
    const question = isAnswer ? event.toolArgs.message : null;
    const text = isAnswer ? event.toolResult.textResultForLlm.replace(/^User responded: /, "") : event.prompt;

    const db = new Database(databasePath);
    try {
        // Keep the default journal: with WAL, concurrent first writers failed.
        db.run("PRAGMA busy_timeout = 10000");

        db.transaction(() => {
            db.run(
                "CREATE TABLE IF NOT EXISTS runs (id INTEGER PRIMARY KEY, repo TEXT NOT NULL, issue INTEGER NOT NULL, " +
                    "title TEXT NOT NULL, UNIQUE (repo, issue))",
            );
            db.run(
                "CREATE TABLE IF NOT EXISTS versions (run INTEGER NOT NULL, step TEXT NOT NULL, session TEXT NOT NULL, " +
                    "time INTEGER NOT NULL, text TEXT NOT NULL)",
            );
            db.run(
                "CREATE TABLE IF NOT EXISTS messages (session TEXT NOT NULL, time INTEGER NOT NULL, question TEXT, " +
                    "text TEXT NOT NULL)",
            );

            // Save versions before the message so a session's first answer already has a version.
            for (const plan of plans) {
                saveChangedPlan(db, event, plan);
            }

            // A session can still receive feedback after its plan file is deleted.
            const sessionHasPlan = db.query("SELECT 1 FROM versions WHERE session = ?").get(event.sessionId);
            if (sessionHasPlan) {
                db.run("INSERT INTO messages (session, time, question, text) VALUES (?, ?, ?, ?)", [
                    event.sessionId,
                    event.timestamp,
                    question,
                    text,
                ]);
            }
        }).immediate();
    } finally {
        db.close();
    }
}

// Match foundry_app.ps1: only a fully qualified path, since a relative one would put private text near the plugin.
if (/^([a-z]:[\\/]|[\\/][\\/?])/i.test(configHome ?? "")) {
    const directory = join(configHome, "foundry");
    const logFile = join(directory, "quality.log");
    const logError = text => {
        try {
            appendFileSync(logFile, `${new Date().toISOString()} ${text}\n`);
        } catch {
            // Nothing is left to report to, and the hook must still exit quietly.
        }
    };

    try {
        const event = JSON.parse(readFileSync(0, "utf8"));

        // Copilot's own notifications arrive as prompts but are not user messages.
        if (!event.prompt?.startsWith("<system_notification>")) {
            const plans = readPlans(event.sessionId, logError);
            save(event, plans, join(directory, "quality.db"));
        }
    } catch (error) {
        logError(error.stack);
    }
}
