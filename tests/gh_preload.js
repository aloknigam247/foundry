const childProcess = require("node:child_process");
const { appendFileSync, readFileSync } = require("node:fs");

childProcess.execFile = (file, args, options, callback) => {
    appendFileSync(process.env.FOUNDRY_TEST_GH_CALLS, `${JSON.stringify({ args, file, options })}\n`);

    const result = JSON.parse(readFileSync(process.env.FOUNDRY_TEST_GH, "utf8"));
    const { code, hold, message, stderr = "", stdout = "" } = result;
    const error = code ? Object.assign(new Error(message ?? `Command failed: ${file}`), { code }) : null;

    if (hold) {
        process.once("message", () => callback(error, stdout, stderr));
        process.send("held");
        return;
    }

    process.nextTick(callback, error, stdout, stderr);
};
