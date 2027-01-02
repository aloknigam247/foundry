import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { defineWorkflow, joinSession } from "@microsoft/copilot-sdk/extension";

const CRITIC_AGENTS = ["rubber-duck", "general-purpose"];
const FIX_ISSUE_PATH = path.join(homedir(), ".copilot", "skills", "fix-issue", "SKILL.md");
// Workflow-declared agents get no file or shell tools, so lenses run as a built-in catalog agent.
const LENS_AGENTS = ["rubber-duck", "general-purpose"];
const LOCAL_REVIEW_RULE =
  "Use only this repository's local diff and relevant source, tests, configuration, and documentation. " +
  `You may also read the installed fix-issue skill at ${FIX_ISSUE_PATH}. Follow code references only as needed ` +
  "to verify findings. Do not use web searches or fetches, remote GitHub lookups, " +
  "past sessions, other repositories, or network commands. If local evidence is insufficient, report that " +
  "limitation instead of researching externally.";
const GUIDES =
  "Before assessing conventions, read the root AGENTS.md and every AGENTS.md in a changed file's parent " +
  "directories. Check the actual implementation where the guide describes aspirational architecture.";
const LENSES = {
  smell: {
    heading: "Code smell",
    task:
      "Find duplication, unclear responsibilities, and unnecessary coupling that make the change hard to " +
      "maintain, and code written for no present need (speculative options, parameters, or abstractions). " +
      "Check that responsibilities stay with their owners in the Boundaries table of AGENTS.md.",
  },
  dead_code: {
    heading: "Dead code",
    task:
      "Find code the change adds that nothing uses, and existing code the change makes unused (removed " +
      "callers, unreachable branches, redundant conditions, or configuration no longer read). Search the whole " +
      "repository for indirect references before reporting: the launch prompt in foundry.ps1, helper " +
      "arguments and output of foundry_app.ps1, dashboard.js, extensions, agents, and instructions.",
  },
  design: {
    heading: "Logic and design",
    task:
      "First check that the implementation produces the intended result and preserves behavior callers still " +
      "rely on. Compare behavior before and after the change on success, at boundaries, and on failure. " +
      "Trace changed data across the launcher (foundry.ps1), the GitHub App helper (foundry_app.ps1), the " +
      "dashboard (dashboard.js), the launch prompt that running workers keep, and the fix-issue skill it " +
      "drives. Look for broken error handling, invalid state transitions, and violations of component " +
      "boundaries. For each defect, give a concrete input or state, the expected result, and what the changed " +
      "code does instead. Then consider departures from established patterns or a more maintainable design " +
      "that is no larger. For design suggestions, cite the existing pattern (file and line) to follow.",
  },
  performance: {
    heading: "Performance",
    task:
      "Find repeated work, wasted resources, and bottlenecks: launcher startup, GitHub API and git calls, " +
      "dashboard polling and serving, and child processes. Explain when the cost occurs and how it grows. " +
      "Ignore micro-optimisations and cold paths.",
  },
  simplification: {
    heading: "Simplification",
    task:
      "Question every changed hunk: is it needed for the change's goal? Find what makes the change larger " +
      "than the minimal complete change: extra source, extra tests, extra options, handling of cases that " +
      "cannot occur, or indirection where straightforward code would do. Name exactly what to remove or " +
      "replace.",
  },
  tests: {
    heading: "Tests",
    task:
      "Check that the change's behavior is covered by tests or validation whose assertions fail without the " +
      "change: each new or changed branch, boundary, error, and success case. Report missing behavioral " +
      "coverage, weak assertions, and tests that would still pass if the defect returned. Also report tests " +
      "that are redundant, cover unchanged code, or restate the implementation. Do not build or run tests.",
  },
};
const REPO_ROOT = fileURLToPath(new URL("../../../", import.meta.url));
const SEVERITY_ORDER = { high: 0, medium: 1, low: 2 };

const FINDINGS_SCHEMA = {
  type: "object",
  required: ["complete", "findings"],
  additionalProperties: false,
  properties: {
    complete: { type: "boolean" },
    findings: {
      type: "array",
      items: {
        type: "object",
        required: ["file", "line", "severity", "title", "evidence", "suggestion"],
        additionalProperties: false,
        properties: {
          file: { type: "string" },
          line: { type: "integer" },
          severity: { type: "string", enum: ["high", "medium", "low"] },
          title: { type: "string" },
          evidence: { type: "string" },
          suggestion: { type: "string" },
        },
      },
    },
  },
};
const VERDICTS_SCHEMA = {
  type: "object",
  required: ["verdicts"],
  additionalProperties: false,
  properties: {
    verdicts: {
      type: "array",
      items: {
        type: "object",
        required: ["id", "verdict", "reason"],
        additionalProperties: false,
        properties: {
          id: { type: "string" },
          verdict: { type: "string", enum: ["accept", "downvote", "reject"] },
          reason: { type: "string" },
          severity: { type: "string", enum: ["high", "medium", "low"] },
          suggestion: { type: "string" },
        },
      },
    },
  },
};
const REVIEWER_PROMPT = `You are one lens of a multi-lens code reviewer for Foundry, which takes a GitHub issue to a
merged PR using Copilot CLI workers: a PowerShell launcher, a GitHub App helper, and a Node status dashboard.
- Read-only: never edit files, stage, commit, push, or post to GitHub or anywhere else. Do not build or run tests.
- ${LOCAL_REVIEW_RULE}
- Report only issues within your lens, in the change or in code the change directly affects.
- Verify every finding in the source and cite its file and line (0 when no line applies). Explain the impact with
  source evidence. No speculation.
- ${GUIDES}
- Prefer fewer certain findings. Return an empty list when there are none.
- Set complete to false if you could not read the diff or any file you needed to review your lens.
- Severity: high = likely defect or lasting maintenance burden; medium = should fix before merge; low = optional.`;

function git(cwd, ...args) {
  return execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8" }).trim();
}

function lines(text) {
  return text.split(/\r?\n/).filter(Boolean);
}

function resolveWorktree(requestedWorktree) {
  if (typeof requestedWorktree !== "string" || !path.isAbsolute(requestedWorktree)) {
    throw new Error("worktree must be an absolute checkout root");
  }

  const worktree = path.resolve(git(requestedWorktree, "rev-parse", "--show-toplevel"));
  const commonDir = (dir) => git(dir, "rev-parse", "--path-format=absolute", "--git-common-dir");
  if (path.relative(worktree, requestedWorktree) || path.relative(commonDir(worktree), commonDir(REPO_ROOT))) {
    throw new Error(`${requestedWorktree} is not a worktree of ${REPO_ROOT}`);
  }

  return worktree;
}

function resolvePlan(requestedPlan) {
  if (requestedPlan === undefined) {
    return {};
  }
  if (typeof requestedPlan !== "string" || !path.isAbsolute(requestedPlan)) {
    throw new Error("plan must be an absolute file path");
  }

  return { plan: requestedPlan, planText: readFileSync(requestedPlan, "utf8") };
}

function resolveScope(requestedBase, requestedWorktree, requestedPlan) {
  let defaultRef = "origin/main";
  const worktree = resolveWorktree(requestedWorktree);
  const plan = resolvePlan(requestedPlan);

  try {
    defaultRef = git(worktree, "symbolic-ref", "--short", "refs/remotes/origin/HEAD");
  } catch {
    // origin/HEAD is unset in clones that never ran `git remote set-head`.
  }

  // Resolving to a commit keeps an option-like base out of the git diff arguments.
  const base = requestedBase
    ? git(worktree, "rev-parse", "--verify", "--end-of-options", `${requestedBase}^{commit}`)
    : git(worktree, "merge-base", "HEAD", defaultRef);

  const trackedChanges = lines(git(worktree, "diff", "--name-status", base));
  const untrackedFiles = lines(git(worktree, "ls-files", "--others", "--exclude-standard")).map((file) => `?\t${file}`);
  return { base, files: [...trackedChanges, ...untrackedFiles], worktree, ...plan };
}

function planBrief(scope) {
  return scope.planText === undefined
    ? ""
    : `\n\nThe accepted implementation plan (${scope.plan}) states the change's goal and the user's explicit ` +
        `decisions:\n<plan>\n${scope.planText}\n</plan>`;
}

function changeBrief(scope) {
  const quotedWorktree = `'${scope.worktree.replaceAll("'", "''")}'`;

  return (
    `Review only the worktree at ${scope.worktree}; relative paths in this prompt are relative to it. Your ` +
    `working directory may be another checkout: use absolute paths and limit reads and searches to that ` +
    `worktree. The only file you may read outside it is ${FIX_ISSUE_PATH}. Run git as \`git -C ${quotedWorktree}\`. ` +
    `The change is the diff between base ${scope.base} ` +
    `and that working tree: run \`git -C ${quotedWorktree} diff ${scope.base}\` and read untracked files ` +
    `(status ?). Changed files:\n${scope.files.join("\n")}`
  );
}

function lensPrompt(key, scope) {
  const lens = LENSES[key];
  const plan = key === "simplification" ? planBrief(scope) : "";

  return `${REVIEWER_PROMPT}

${changeBrief(scope)}${plan}

Your lens (${lens.heading}): ${lens.task}${plan && " Flag anything the plan does not call for."}`;
}

function criticPrompt(findings, scope) {
  return `You are the critic of a multi-lens code review. ${changeBrief(scope)}${planBrief(scope)}

${LOCAL_REVIEW_RULE}

Trace the affected code to verify each finding's claimed impact against the change's requirements and the user's
explicit decisions. Judge the defect separately from its suggested fix. Give exactly one verdict per id:
- accept: supported, actionable, and within scope. If the defect is real but the suggested fix is broader than
  needed, still accept it and put the smallest in-scope fix in "suggestion".
- downvote: valid, but the severity is overstated. Set "severity" to the lower severity. A low finding cannot be
  downvoted; accept or reject it.
- reject: incorrect, speculative, duplicate, or unrelated, a request to expand scope, or valid but not worth fixing:
  low value, subjective, over-engineered, or for a case that does not happen in normal use. Reject a finding that
  contradicts the user's explicit decision and cite that decision. For a duplicate, name the kept id.
Give a one or two sentence reason with evidence. If you cannot read the source needed to verify a finding, give it no
verdict. Read-only: never edit, stage, commit, push, build, or post.
${GUIDES}

Findings:
${JSON.stringify(findings, null, 2)}`;
}

async function critique(ctx, findings, scope) {
  for (const agent of CRITIC_AGENTS) {
    const result = await ctx.agent(criticPrompt(findings, scope), {
      agent,
      label: `critic:${agent}`,
      schema: VERDICTS_SCHEMA,
    });

    if (result) {
      return { critic: agent, verdicts: result.verdicts };
    }
    ctx.log(`Critic ${agent} failed`);
  }

  return { critic: "failed", verdicts: [] };
}

async function reviewLens(ctx, key, scope) {
  const findings = [];

  for (const agent of LENS_AGENTS) {
    const result = await ctx.agent(lensPrompt(key, scope), {
      agent,
      label: `review:${key}:${agent}`,
      schema: FINDINGS_SCHEMA,
    });

    if (result) {
      findings.push(...result.findings);
      if (result.complete) {
        return { complete: true, findings };
      }
    }

    ctx.log(`Review lens ${key} failed with ${agent}`);
  }

  return { complete: false, findings };
}

const codeReview = defineWorkflow({
  meta: {
    name: "code-review",
    description:
      "Review the current branch's change to Foundry with six lenses (code smell, dead code, logic and design, " +
      "performance, simplification, tests), then have a critic accept, downvote, or reject each finding. " +
      "args: { base?: string, plan?: string, worktree: string } — diff base, defaulting to the merge base with " +
      "the default branch; absolute path of the accepted implementation plan; absolute path of the worktree to " +
      "review.",
    phases: [{ title: "Scope" }, { title: "Review" }, { title: "Critique" }, { title: "Report" }],
    argsSchema: {
      type: "object",
      properties: { base: { type: "string" }, plan: { type: "string" }, worktree: { type: "string" } },
      required: ["worktree"],
    },
  },
  run: async (ctx) => {
    ctx.phase("Scope");
    const scope = await ctx.step("scope-v3", () => resolveScope(ctx.args.base, ctx.args.worktree, ctx.args.plan));
    const plan = scope.plan === undefined ? {} : { plan: scope.plan };
    if (!scope.files.length) {
      return { base: scope.base, status: "empty", worktree: scope.worktree, ...plan };
    }

    ctx.phase("Review");
    const lensKeys = Object.keys(LENSES);
    const lensResults = await ctx.parallel(lensKeys.map((key) => () => reviewLens(ctx, key, scope)));
    const failedLenses = lensKeys.filter((_, index) => !lensResults[index].complete);
    const findings = lensKeys.flatMap((key, index) =>
      lensResults[index].findings.map((finding, findingIndex) => ({
        id: `${key}-${findingIndex + 1}`,
        lens: key,
        ...finding,
      })),
    );

    ctx.phase("Critique");
    const { critic, verdicts } = findings.length
      ? await critique(ctx, findings, scope)
      : { critic: "skipped", verdicts: [] };

    ctx.phase("Report");
    const bucketByVerdict = { accept: "accepted", downvote: "downvoted", reject: "rejected" };
    const verdictById = new Map(verdicts.map((verdict) => [verdict.id, verdict]));

    const report = { accepted: [], downvoted: [], rejected: [], unreviewed: [] };
    for (const finding of findings) {
      const verdict = verdictById.get(finding.id);
      let bucket = bucketByVerdict[verdict?.verdict] ?? "unreviewed";

      // A valid downvote must move to a less severe rank, which has a larger number.
      if (bucket === "downvoted" && !(SEVERITY_ORDER[verdict.severity] > SEVERITY_ORDER[finding.severity])) {
        bucket = "unreviewed";
      }

      const entry = verdict
        ? {
            ...finding,
            reason: verdict.reason,
            ...(bucket === "downvoted" && { severity: verdict.severity }),
            ...(verdict.suggestion && { suggestion: verdict.suggestion }),
          }
        : finding;
      report[bucket].push(entry);
    }

    report.accepted.sort((a, b) => SEVERITY_ORDER[a.severity] - SEVERITY_ORDER[b.severity]);
    return {
      base: scope.base,
      fileCount: scope.files.length,
      critic,
      failedLenses,
      worktree: scope.worktree,
      ...plan,
      ...report,
    };
  },
});

await joinSession({ workflows: [codeReview] });
