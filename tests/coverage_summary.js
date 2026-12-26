const { appendFileSync } = require("node:fs");

module.exports = async function* coverageSummary(source) {
    for await (const event of source) {
        if (event.type !== "test:coverage") continue;
        const file = event.data.summary.files.find(entry => entry.path.endsWith("dashboard.js"));
        if (!file) {
            console.error("No coverage for dashboard.js");
            process.exitCode = 1;
            continue;
        }
        const percent = file.coveredLinePercent.toFixed(2);
        console.log(`dashboard.js line coverage: ${file.coveredLineCount}/${file.totalLineCount} (${percent}%)`);
        if (process.env.GITHUB_STEP_SUMMARY) {
            appendFileSync(
                process.env.GITHUB_STEP_SUMMARY,
                "| File | Covered lines | Total lines | Line coverage |\n| --- | --: | --: | --: |\n" +
                    `| dashboard.js | ${file.coveredLineCount} | ${file.totalLineCount} | ${percent}% |\n`,
            );
        }
    }
};
