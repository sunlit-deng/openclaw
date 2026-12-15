#!/usr/bin/env bash
set -euo pipefail

candidate_root=$(pwd -P)
validation_base=${VALIDATION_BASE:-}
candidate_head=${CANDIDATE_HEAD:-}
proof_side=${PROOF_SIDE:-}
if [[ -f /inputs.json ]]; then
  validation_base=${validation_base:-$(node -p 'require("/inputs.json").base')}
  candidate_head=${candidate_head:-$(node -p 'require("/inputs.json").head')}
fi
validation_base=${validation_base:?Set VALIDATION_BASE or run this proof through the public validation workflow}
candidate_head=${candidate_head:-$(git rev-parse HEAD)}
case "$proof_side" in
  base) expected_initial=$validation_base ;;
  candidate) expected_initial=$candidate_head ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac
test "$(git rev-parse --show-toplevel)" = "$candidate_root"
test "$(git rev-parse HEAD)" = "$expected_initial"
test -z "$(git status --porcelain)"
git diff --exit-code "$validation_base" "$candidate_head" -- \
  package.json ':(glob)**/package.json' pnpm-lock.yaml pnpm-workspace.yaml .npmrc patches/
candidate_ref="refs/heads/auto-pr-validation-source/$candidate_head"
git fetch -q --no-tags --depth=1 --filter=blob:none \
  https://github.com/sunlit-deng/openclaw.git "$candidate_ref"
test "$(git rev-parse FETCH_HEAD)" = "$candidate_head"
original_ref=$(git symbolic-ref --quiet --short HEAD || git rev-parse HEAD)
proof_root=$(mktemp -d)

cleanup() {
  local status=$?
  git switch --quiet "$original_ref" 2>/dev/null || git switch --quiet --detach "$candidate_head" || status=1
  rm -rf -- "$proof_root"
  return "$status"
}
trap cleanup EXIT

# Reclaim disposable downloads and completed test artifacts in the hosted job.
# The workspace virtual store in node_modules already contains the installed files.
if [[ "$candidate_root" == /work/repo && -f /inputs/candidate.bundle ]]; then
  du -sh /work/store
  rm -rf -- /work/store "$candidate_root/.artifacts/vitest-worker-cache"
fi
df -h "$candidate_root" "$proof_root"

cat > "$proof_root/scenario.mjs" <<'JS'
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, rmSync, writeFileSync, unlinkSync } from "node:fs";
import { createServer } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

const [runtime, root, phase] = process.argv.slice(2);
const source = join(root, "source");
const submodule = join(root, "submodule");
const origin = join(root, "origin.git");
const state = join(root, "state");
const configPath = join(state, "openclaw.json");
const gitlink = "projects/horizon-base";
const token = randomBytes(24).toString("hex");
for (const dir of [source, submodule, origin, state, join(root, "home")]) {
  mkdirSync(dir, { recursive: true });
}

const listener = createServer();
listener.listen(0, "127.0.0.1");
await once(listener, "listening");
const { port } = listener.address();
await new Promise((resolve, reject) => listener.close((error) => error ? reject(error) : resolve()));

const env = {
  PATH: process.env.PATH,
  HOME: join(root, "home"),
  GIT_CONFIG_NOSYSTEM: "1",
  OPENCLAW_STATE_DIR: state,
  OPENCLAW_CONFIG_PATH: configPath,
  OPENCLAW_GATEWAY_TOKEN: token,
  OPENCLAW_SKIP_CHANNELS: "1",
  OPENCLAW_SKIP_GMAIL_WATCHER: "1",
  OPENCLAW_DISABLE_BONJOUR: "1",
};
const cli = join(runtime, "openclaw.mjs");
const run = (command, args) => execFileSync(command, args, {
  cwd: root, env, encoding: "utf8", timeout: 120_000, stdio: ["ignore", "pipe", "pipe"],
}).trim();
const git = (dir, ...args) => run("git", ["-C", dir, ...args]);
const openclaw = (...args) => JSON.parse(run(process.execPath, [cli, ...args, "--json"]));
const rpc = (method, params) => openclaw("gateway", "call", method, "--params", JSON.stringify(params), "--timeout", "90000");

for (const repo of [source, submodule]) {
  git(repo, "init", "-q", "-b", "main");
  git(repo, "config", "user.name", "Worktree Proof");
  git(repo, "config", "user.email", "worktree-proof@example.invalid");
}
writeFileSync(join(submodule, "nested.txt"), "committed submodule content\n");
git(submodule, "add", "nested.txt");
git(submodule, "commit", "-qm", "Add submodule content");
writeFileSync(join(source, "README.md"), "tracked recovery content\n");
git(source, "add", "README.md");
git(source, "-c", "protocol.file.allow=always", "submodule", "add", "-q", submodule, gitlink);
git(source, "commit", "-qm", "Commit tracked file and submodule");
git(origin, "init", "-q", "--bare", "-b", "main");
git(source, "remote", "add", "origin", origin);
git(source, "push", "-qu", "origin", "main");

writeFileSync(configPath, JSON.stringify({
  gateway: { mode: "local", bind: "loopback", port, auth: { mode: "token", token }, controlUi: { enabled: false } },
  agents: { defaults: { workspace: source } },
  plugins: { enabled: false },
}));

const logPath = join(root, "gateway.log");
const logFd = openSync(logPath, "w");
const gateway = spawn(process.execPath, [cli, "gateway", "run", "--bind", "loopback", "--port", String(port)], {
  cwd: root, env, stdio: ["ignore", logFd, logFd],
});
closeSync(logFd);
const gatewayExited = once(gateway, "exit");
const redact = (text) => String(text).replaceAll(token, "[token]").replaceAll(root, "[fixture]").replace(/127\.0\.0\.1:\d+/g, "[loopback]");

async function gc() {
  const queued = openclaw("worktrees", "gc", "--retry-deferred");
  assert.match(queued.jobId, /^[0-9a-f-]{36}$/);
  for (let i = 0; i < 120; i++) {
    const receipt = openclaw("worktrees", "gc", "--job", queued.jobId);
    if (receipt.state === "completed") {
      assert.equal(receipt.failedCount, 0);
      console.log("$ openclaw worktrees gc --retry-deferred --json");
      console.log("$ openclaw worktrees gc --job <job-id> --json");
      return receipt;
    }
    assert.ok(["queued", "running"].includes(receipt.state), JSON.stringify(receipt));
    await delay(1_000);
  }
  throw new Error("GC job did not complete");
}

try {
  let ready = false;
  for (let i = 0; i < 90 && gateway.exitCode === null; i++) {
    ready = await fetch("http://127.0.0.1:" + port + "/readyz", { signal: AbortSignal.timeout(1_000) })
      .then((response) => response.ok, () => false);
    if (ready) break;
    await delay(1_000);
  }
  assert.ok(ready, "isolated Gateway did not become ready");
  console.log("proof " + phase + " " + git(runtime, "rev-parse", "HEAD"));
  console.log("Gateway: isolated loopback /readyz HTTP 200");

  const makeCheckout = (name) => {
    const session = rpc("sessions.create", { agentId: "main", worktree: true, worktreeName: name });
    const { id, path } = session.worktree;
    assert.ok(id && path);
    mkdirSync(join(path, gitlink), { recursive: true });
    assert.match(git(path, "ls-files", "--stage", gitlink), /^160000 /);
    return { key: session.key, sessionId: session.sessionId, id, path };
  };

  const retry = makeCheckout("retry-gitlink");
  const populated = makeCheckout("populated-gitlink");
  const retryFile = join(retry.path, gitlink, "keep.txt");
  const populatedFile = join(populated.path, gitlink, "keep.txt");
  writeFileSync(retryFile, "local files inside an uninitialized gitlink\n");
  git(populated.path, "-c", "protocol.file.allow=always", "submodule", "update", "--init", "--", gitlink);
  writeFileSync(populatedFile, "uncommitted nested content\n");
  for (const { key, sessionId } of [retry, populated]) {
    rpc("sessions.patch", { key, expectedSessionId: sessionId, archived: true });
  }

  const first = await gc();
  assert.ok(!first.removed.includes(retry.id) && !first.removed.includes(populated.id));
  for (const record of [retry, populated]) {
    assert.ok(first.issues.some((issue) => issue.id === record.id && /nested-repository/.test(issue.reason)), JSON.stringify(first));
  }
  assert.equal(readFileSync(retryFile, "utf8"), "local files inside an uninitialized gitlink\n");
  console.log("populated gitlinks: marker-free files and initialized submodule both deferred");

  unlinkSync(retryFile);
  assert.equal(git(retry.path, "status", "--porcelain"), "");
  const originalHead = git(retry.path, "rev-parse", "HEAD");
  const second = await gc();
  assert.ok(!second.removed.includes(populated.id));
  assert.ok(second.issues.some((issue) => issue.id === populated.id && /nested-repository/.test(issue.reason)), JSON.stringify(second));
  assert.equal(readFileSync(populatedFile, "utf8"), "uncommitted nested content\n");
  console.log("initialized submodule: deferred; uncommitted file intact");

  const records = openclaw("worktrees", "list").worktrees;
  const record = records.find(({ id }) => id === retry.id);
  assert.ok(record);
  if (phase === "base") {
    assert.ok(!second.removed.includes(retry.id) && existsSync(retry.path) && !record.snapshotRef);
    assert.ok(second.issues.some((issue) => issue.id === retry.id && /nested-repository/.test(issue.reason)), JSON.stringify(second));
    console.log("empty gitlink: deferred (nested-repository); checkout still present");
  } else {
    assert.ok(second.removed.includes(retry.id) && !existsSync(retry.path), JSON.stringify(second));
    assert.match(record.snapshotRef, /^refs\/openclaw\/snapshots\//);
    assert.equal(git(source, "rev-parse", record.snapshotRef), originalHead);
    console.log("empty gitlink: removed; recovery snapshot matches original HEAD");
    console.log("$ openclaw worktrees restore <worktree-id> --json");
    const restored = openclaw("worktrees", "restore", retry.id);
    assert.equal(restored.id, retry.id);
    assert.equal(restored.path, retry.path);
    assert.equal(git(restored.path, "rev-parse", "HEAD"), originalHead);
    assert.equal(readFileSync(join(restored.path, "README.md"), "utf8"), "tracked recovery content\n");
    assert.match(git(restored.path, "ls-files", "--stage", gitlink), /^160000 /);
    assert.equal(git(restored.path, "status", "--porcelain"), "");
    console.log("restore: original HEAD, tracked file, and gitlink recovered; checkout clean");

    const legacy = makeCheckout("legacy-gitlink-snapshot");
    git(legacy.path, "rm", "--cached", "--force", "--", gitlink);
    rmSync(join(legacy.path, gitlink), { recursive: true, force: true });
    rpc("sessions.patch", {
      key: legacy.key,
      expectedSessionId: legacy.sessionId,
      archived: true,
    });
    const legacyGc = await gc();
    assert.ok(legacyGc.removed.includes(legacy.id), JSON.stringify(legacyGc));
    const legacyRecord = openclaw("worktrees", "list").worktrees.find(
      ({ id }) => id === legacy.id,
    );
    assert.ok(legacyRecord?.snapshotRef);
    assert.match(legacyRecord.snapshotRef, /^refs\/openclaw\/snapshots\/gitlink-v1\//);
    const snapshotCommit = git(source, "rev-parse", legacyRecord.snapshotRef);
    const snapshotParent = git(source, "rev-parse", `${snapshotCommit}^`);
    assert.match(git(source, "ls-tree", snapshotParent, "--", gitlink), /^160000 /);
    assert.equal(git(source, "ls-tree", snapshotCommit, "--", gitlink), "");

    const beforeUpgradePath = join(root, "ordinary-snapshot-before-upgrade");
    git(source, "worktree", "add", "--detach", beforeUpgradePath, snapshotCommit);
    git(beforeUpgradePath, "read-tree", "--reset", snapshotParent);
    const beforeUpgradeStatus = git(beforeUpgradePath, "status", "--short");
    const beforeUpgradeWorktreeDiff = git(
      beforeUpgradePath,
      "diff",
      "--name-status",
      "--",
      gitlink,
    );
    const beforeUpgradeIndexDiff = git(
      beforeUpgradePath,
      "diff",
      "--cached",
      "--name-status",
      "--",
      gitlink,
    );
    assert.match(beforeUpgradeStatus, /D\s+projects\/horizon-base/u);
    assert.equal(beforeUpgradeWorktreeDiff, "D\tprojects/horizon-base");
    git(source, "worktree", "remove", "--force", beforeUpgradePath);
    console.log("v2026.12.11-shaped ordinary snapshot: parent has gitlink; saved tree omits it");
    console.log("pre-upgrade Git projection:");
    console.log("$ git status --short");
    console.log(beforeUpgradeStatus);
    console.log("$ git diff --cached --name-status -- projects/horizon-base");
    console.log(beforeUpgradeIndexDiff || "(empty)");

    const legacyRef = `refs/openclaw/snapshots/${legacy.id}`;
    git(source, "update-ref", legacyRef, snapshotCommit);
    git(source, "update-ref", "-d", legacyRecord.snapshotRef);
    const updateSnapshotRefPath = join(root, "update-snapshot-ref.mts");
    writeFileSync(
      updateSnapshotRefPath,
      `import { updateRegistryWorktree } from ${JSON.stringify(join(runtime, "src/agents/worktrees/registry.ts"))};\nconst [id, snapshotRef] = process.argv.slice(2);\nawait updateRegistryWorktree(process.env, id!, { snapshotRef });\n`,
    );
    try {
      run(process.execPath, [
        "--import",
        join(runtime, "scripts/tsx.mjs"),
        updateSnapshotRefPath,
        legacy.id,
        legacyRef,
      ]);
    } finally {
      unlinkSync(updateSnapshotRefPath);
    }

    console.log(`$ openclaw worktrees restore ${legacy.id} --json`);
    const legacyRestored = openclaw("worktrees", "restore", legacy.id);
    console.log(redact(JSON.stringify(legacyRestored)));
    assert.equal(legacyRestored.id, legacy.id);
    const afterUpgradeStatus = git(legacyRestored.path, "status", "--short");
    const afterUpgradeWorktreeDiff = git(
      legacyRestored.path,
      "diff",
      "--name-status",
      "--",
      gitlink,
    );
    const afterUpgradeIndexDiff = git(
      legacyRestored.path,
      "diff",
      "--cached",
      "--name-status",
      "--",
      gitlink,
    );
    assert.equal(afterUpgradeStatus, beforeUpgradeStatus);
    assert.equal(afterUpgradeWorktreeDiff, beforeUpgradeWorktreeDiff);
    assert.equal(afterUpgradeIndexDiff, beforeUpgradeIndexDiff);
    console.log("$ git status --short");
    console.log(afterUpgradeStatus);
    console.log("$ git diff --cached --name-status -- projects/horizon-base");
    console.log(afterUpgradeIndexDiff || "(empty)");
    console.log("upgrade restore: old ordinary snapshot projection matches its pre-upgrade Git state");
  }
} catch (error) {
  console.error(redact(error.stack ?? error));
  if (error.stdout) console.error(redact(error.stdout));
  console.error(redact(readFileSync(logPath, "utf8")).split("\n").slice(-25).join("\n"));
  process.exitCode = 1;
} finally {
  if (gateway.exitCode === null && gateway.signalCode === null) {
    gateway.kill("SIGTERM");
    const timeout = setTimeout(() => gateway.kill("SIGKILL"), 10_000);
    await gatewayExited;
    clearTimeout(timeout);
  }
}
JS

# Run in a disposable checkout with dependencies already installed. Build both
# revisions in sequence so generated runtimes and dependency installs fit on disk.
for phase in base head; do
  target="$validation_base"
  if [[ "$phase" == head ]]; then
    target="$candidate_head"
  fi
  git switch --quiet --detach "$target"
  printf 'Building package runtime for %s %s\n' "$phase" "$target"
  OPENCLAW_BUILD_CACHE=0 pnpm build:runtime
  df -h "$proof_root"
  node "$proof_root/scenario.mjs" "$candidate_root" "$proof_root/$phase-fixture" "$phase"
done
