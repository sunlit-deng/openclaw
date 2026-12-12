#!/usr/bin/env bash
set -euo pipefail

repo="$(pwd)"
script="$repo/.openclaw-proof-live.ts"
trap 'rm -f "$script"' EXIT

cat > "$script" <<'TS'
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { resolveNodeExecEligibilityAsync } from "./src/agents/exec-defaults.js";
import { prepareInstalledSkillCatalog } from "./src/agents/installed-skill-runtime.js";
import { registerAgentWorkspaceAccess } from "./src/agents/workspace-access.js";
import { stripRuntimeOnlySessionSkillsFields } from "./src/config/sessions/store-entry-shape.js";
import { buildSkillSnapshot } from "./src/skills/loading/workspace-skill-prompt.js";
import { readWorkspaceSkillSources } from "./src/skills/loading/workspace-skill-source-reader.js";
import { resolveEffectiveAgentSkillFilter } from "./src/skills/discovery/agent-filter.js";
import { resolveCronSkillsSnapshot } from "./src/skills/runtime/cron-snapshot.js";
import { getRemoteSkillEligibility } from "./src/skills/runtime/remote.js";
import { getSkillsSnapshotVersion } from "./src/skills/runtime/refresh-state.js";
import { writeSkill } from "./src/skills/test-support/e2e-test-helpers.js";

const side = process.env.PROOF_SIDE;
assert.ok(side === "base" || side === "candidate", "PROOF_SIDE must be base or candidate");
const head = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim();
const root = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-hook-skill-proof-"));
const workspaceDir = path.join(root, "workspace");
const skillName = "hook-continuation-probe";
const config = { plugins: { enabled: false }, skills: { load: { watch: false } } };
let releaseWorkspace: (() => void) | undefined;

try {
  for (const [key, value] of Object.entries({
    HOME: root,
    USERPROFILE: root,
    OPENCLAW_HOME: root,
    OPENCLAW_STATE_DIR: path.join(root, "state"),
    OPENCLAW_BUNDLED_SKILLS_DIR: path.join(root, "bundled-skills"),
    OPENCLAW_BUNDLED_PLUGINS_DIR: path.join(root, "bundled-plugins"),
    PATH: `${path.join(root, "bin")}:${process.env.PATH ?? ""}`,
    OPENCLAW_TEST_FAST: "0",
  })) {
    process.env[key] = value;
  }
  await writeSkill({
    dir: path.join(workspaceDir, "skills", skillName),
    name: skillName,
    description: "Public fixture skill for a persisted hook continuation.",
    body: "# Hook continuation probe\nReturn the word ready.\n",
  });
  releaseWorkspace = registerAgentWorkspaceAccess(workspaceDir, {
    bridge: {
      readFile: async () => {
        throw new Error("unexpected workspace bridge read");
      },
      writeFile: async () => {
        throw new Error("unexpected workspace bridge write");
      },
      stat: async () => ({ exists: false }) as never,
    },
    loadSkills: (request) => readWorkspaceSkillSources(request),
  });

  const nodeSkills = await resolveNodeExecEligibilityAsync({
    cfg: config as never,
    agentId: "main",
  });
  const original = await buildSkillSnapshot(workspaceDir, {
    config: config as never,
    agentId: "main",
    skillFilter: resolveEffectiveAgentSkillFilter(config as never, "main"),
    eligibility: {
      nodeSkills,
      remote: getRemoteSkillEligibility({ advertiseExecNode: nodeSkills.canExec }),
    },
    snapshotVersion: getSkillsSnapshotVersion(workspaceDir),
  });
  const saved = stripRuntimeOnlySessionSkillsFields({
    sessionId: "hook-continuation-proof",
    updatedAt: 1,
    skillsSnapshot: original,
  }).skillsSnapshot!;
  assert.equal(saved.resolvedSkills, undefined, "persisted session must omit resolved skills");
  assert.equal(saved.discoverySkills, undefined, "persisted session must omit discovery skills");

  const resolve = (hydrateExisting: boolean) =>
    resolveCronSkillsSnapshot({
      workspaceDir,
      config: config as never,
      agentId: "main",
      existingSnapshot: saved,
      hydrateExisting,
      isFastTestEnv: false,
    });
  const scheduled = await resolve(false);
  const hook = await resolve(true);
  const names = (snapshot: typeof original) =>
    prepareInstalledSkillCatalog({ snapshot, workspaceDir }).map((skill) => skill.name);
  const scheduledNames = names(scheduled);
  const hookNames = names(hook);
  assert.deepEqual(scheduledNames, [], "scheduled runs remain without restored tools");

  if (side === "base") {
    assert.deepEqual(hookNames, [], "base must reproduce the missing hook skill tool");
    console.log(`proof side=base head=${head} scheduled=[] hook=[] defect-reproduced`);
  } else {
    assert.deepEqual(hookNames, [skillName], "hook continuation must restore its eligible tool");
    assert.deepEqual([hook.prompt, hook.resolvedSkills, hook.discoverySkills], [
      original.prompt,
      original.resolvedSkills,
      original.discoverySkills,
    ]);
    console.log(`proof side=candidate head=${head} scheduled=[] hook=[${skillName}] resolved-snapshot-restored`);
  }
} finally {
  releaseWorkspace?.();
  await fs.rm(root, { recursive: true, force: true });
}
TS

pnpm exec tsx "$script"
