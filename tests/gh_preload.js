const childProcess = require("node:child_process");
const { appendFileSync, readFileSync } = require("node:fs");

childProcess.execFile = (file, args, options, callback) => {
    appendFileSync(process.env.FOUNDRY_TEST_GH_CALLS, `${JSON.stringify({ args, file, options })}\n`);
    const { code, message, stderr = "", stdout = "" } = JSON.parse(readFileSync(process.env.FOUNDRY_TEST_GH, "utf8"));
    const error = code ? Object.assign(new Error(message ?? `Command failed: ${file}`), { code }) : null;
    process.nextTick(callback, error, stdout, stderr);
};
