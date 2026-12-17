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
original_ref=$(git symbolic-ref --quiet --short HEAD || git rev-parse HEAD)
git diff --exit-code "$validation_base" "$candidate_head" -- \
  package.json ':(glob)**/package.json' pnpm-lock.yaml pnpm-workspace.yaml .npmrc patches/
proof_root=$(mktemp -d)
cleanup() {
  local status=$?
  git switch --quiet "$original_ref" 2>/dev/null || git switch --quiet --detach "$candidate_head" || status=1
  rm -rf -- "$proof_root"
  return "$status"
}
trap cleanup EXIT

npm install --prefix "$proof_root/stable" --no-audit --no-fund --ignore-scripts --no-save openclaw@2026.12.12

cat > "$proof_root/scenario.mjs" <<'JS'
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import {
  closeSync,
  cpSync,
  existsSync,
  mkdirSync,
  openSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { createServer } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

const [candidateRoot, stableRoot, root, phase] = process.argv.slice(2);
const source = join(root, "source");
const submodule = join(root, "submodule");
const origin = join(root, "origin.git");
const stableState = join(root, "stable-state");
const candidateState = join(root, "candidate-state");
const gitlink = "projects/horizon-base";
const token = randomBytes(24).toString("hex");
for (const dir of [source, submodule, origin, stableState, join(root, "home")]) {
  mkdirSync(dir, { recursive: true });
}

const listener = createServer();
listener.listen(0, "127.0.0.1");
await once(listener, "listening");
const { port } = listener.address();
await new Promise((resolve, reject) => listener.close((error) => (error ? reject(error) : resolve())));

const envFor = (state) => ({
  PATH: process.env.PATH,
  HOME: join(root, "home"),
  GIT_CONFIG_NOSYSTEM: "1",
  OPENCLAW_STATE_DIR: state,
  OPENCLAW_CONFIG_PATH: join(state, "openclaw.json"),
  OPENCLAW_GATEWAY_TOKEN: token,
  OPENCLAW_SKIP_CHANNELS: "1",
  OPENCLAW_SKIP_GMAIL_WATCHER: "1",
  OPENCLAW_DISABLE_BONJOUR: "1",
});
const stableCli = join(stableRoot, "node_modules/openclaw/openclaw.mjs");
const candidateCli = join(candidateRoot, "openclaw.mjs");
const run = (command, args, env) =>
  execFileSync(command, args, {
    cwd: root,
    env,
    encoding: "utf8",
    timeout: 600_000,
    maxBuffer: 64 * 1024 * 1024,
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
const runAt = (command, args, env, cwd) =>
  execFileSync(command, args, {
    cwd,
    env,
    encoding: "utf8",
    timeout: 600_000,
    maxBuffer: 64 * 1024 * 1024,
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
const git = (dir, ...args) => run("git", ["-C", dir, ...args], envFor(stableState));
const openclaw = (cli, env, ...args) =>
  JSON.parse(run(process.execPath, [cli, ...args, "--json"], env));
const rpc = (method, params) =>
  openclaw(stableCli, envFor(stableState), "gateway", "call", method, "--params", JSON.stringify(params), "--timeout", "90000");
const redact = (text) =>
  String(text).replaceAll(token, "[token]").replaceAll(root, "[fixture]").replace(/127\.0\.0\.1:\d+/g, "[loopback]");

for (const repo of [source, submodule]) {
  git(repo, "init", "-q", "-b", "main");
  git(repo, "config", "user.name", "Worktree Upgrade Proof");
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

writeFileSync(
  join(stableState, "openclaw.json"),
  JSON.stringify({
    gateway: { mode: "local", bind: "loopback", port, auth: { mode: "token", token }, controlUi: { enabled: false } },
    agents: { defaults: { workspace: source } },
    plugins: { enabled: false },
  }),
);
console.log("latest stable package:", run(process.execPath, [stableCli, "--version"], envFor(stableState)));
console.log("proof " + phase + " " + run("git", ["-C", candidateRoot, "rev-parse", "HEAD"], envFor(stableState)));
console.log("$ node --import ./scripts/tsx.mjs scripts/build-all.mts runtime");
runAt(
  process.execPath,
  ["--import", "./scripts/tsx.mjs", "scripts/build-all.mts", "runtime"],
  envFor(stableState),
  candidateRoot,
);
assert.ok(
  existsSync(join(candidateRoot, "dist/entry.mjs")) || existsSync(join(candidateRoot, "dist/entry.js")),
  "candidate runtime build did not produce a CLI entry",
);
console.log("candidate CLI build: dist/entry entrypoint present");

const logFd = openSync(join(root, "gateway.log"), "w");
const gateway = spawn(process.execPath, [stableCli, "gateway", "run", "--bind", "loopback", "--port", String(port)], {
  cwd: root,
  env: envFor(stableState),
  stdio: ["ignore", logFd, logFd],
});
closeSync(logFd);
const gatewayExited = once(gateway, "exit");
let ready = false;
for (let i = 0; i < 90 && gateway.exitCode === null; i++) {
  ready = await fetch(`http://127.0.0.1:${port}/readyz`, { signal: AbortSignal.timeout(1_000) }).then(
    (response) => response.ok,
    () => false,
  );
  if (ready) break;
  await delay(1_000);
}
assert.ok(ready, "v2026.12.12 Gateway did not become ready");

let stableGatewayStopped = false;
try {
  const session = rpc("sessions.create", { agentId: "main", worktree: true, worktreeName: "stable-gitlink-upgrade" });
  const { id, path } = session.worktree;
  assert.ok(id && path);
  mkdirSync(join(path, gitlink), { recursive: true });
  assert.match(git(path, "ls-files", "--stage", gitlink), /^160000 /);
  git(path, "rm", "--cached", "--force", "--", gitlink);
  rmSync(join(path, gitlink), { recursive: true, force: true });
  rpc("sessions.patch", { key: session.key, expectedSessionId: session.sessionId, archived: true });

  let job = openclaw(stableCli, envFor(stableState), "worktrees", "gc", "--retry-deferred");
  for (let i = 0; i < 300; i++) {
    const receipt = openclaw(stableCli, envFor(stableState), "worktrees", "gc", "--job", job.jobId);
    if (receipt.state === "completed") {
      assert.equal(receipt.failedCount, 0);
      break;
    }
    assert.ok(["queued", "running"].includes(receipt.state), JSON.stringify(receipt));
    await delay(1_000);
    if (i === 299) throw new Error("v2026.12.12 GC did not complete");
  }

  assert.equal(existsSync(path), false);
  const stableRecord = openclaw(stableCli, envFor(stableState), "worktrees", "list").worktrees.find(
    (record) => record.id === id,
  );
  assert.ok(stableRecord?.snapshotRef, "stable registry did not retain the removed snapshot");
  assert.equal(stableRecord.snapshotRef, `refs/openclaw/snapshots/${id}`);
  const snapshot = git(source, "rev-parse", stableRecord.snapshotRef);
  const parent = git(source, "rev-parse", `${snapshot}^`);
  assert.match(git(source, "ls-tree", parent, "--", gitlink), /^160000 /);
  assert.equal(git(source, "ls-tree", snapshot, "--", gitlink), "");
  console.log(
    "v2026.12.12 removed-worktree registry record:",
    JSON.stringify({ id: stableRecord.id, snapshotRef: stableRecord.snapshotRef, removedAt: stableRecord.removedAt }),
  );
  console.log("stable snapshot and parent:", snapshot, parent);
  console.log("v2026.12.12 ordinary snapshot: parent contains gitlink; snapshot tree omits it");

  gateway.kill("SIGTERM");
  const stopped = await Promise.race([gatewayExited.then(() => true), delay(10_000).then(() => false)]);
  if (!stopped) gateway.kill("SIGKILL");
  assert.ok(stopped, "v2026.12.12 Gateway did not stop cleanly before state copy");
  stableGatewayStopped = true;

  cpSync(stableState, candidateState, { recursive: true, errorOnExist: true });
  const copiedSource = join(root, "source-copied");
  const originalSource = join(root, "source-original");
  cpSync(source, copiedSource, { recursive: true, errorOnExist: true });
  renameSync(source, originalSource);
  renameSync(copiedSource, source);
  assert.equal(git(source, "rev-parse", stableRecord.snapshotRef), snapshot);
  console.log("copied stable registry database/config and Git snapshot repository before upgrade");

  const candidateEnv = envFor(candidateState);
  const copiedRecord = openclaw(candidateCli, candidateEnv, "worktrees", "list").worktrees.find(
    (record) => record.id === id,
  );
  assert.ok(copiedRecord, "candidate did not read the copied v2026.12.12 registry row");
  assert.equal(copiedRecord.snapshotRef, stableRecord.snapshotRef);
  assert.equal(git(source, "rev-parse", copiedRecord.snapshotRef), snapshot);
  console.log("$ openclaw doctor --fix --non-interactive --yes");
  const doctor = run(process.execPath, [candidateCli, "doctor", "--fix", "--non-interactive", "--yes"], candidateEnv);
  assert.match(doctor, /Upgraded agent database schema .*v47 -> v48\./);
  console.log(
    doctor
      .split(/\r?\n/u)
      .filter((line) => /Saved pre-migration SQLite backup|Upgraded agent database schema/u.test(line))
      .map(redact)
      .join("\n"),
  );
  console.log(`$ openclaw worktrees restore ${id} --json`);
  const restored = openclaw(candidateCli, candidateEnv, "worktrees", "restore", id);
  console.log(redact(JSON.stringify(restored)));
  assert.equal(restored.id, id);
  assert.equal(restored.path, path);
  assert.equal(git(path, "rev-parse", "HEAD"), parent);
  assert.equal(readFileSync(join(path, "README.md"), "utf8"), "tracked recovery content\n");
  const status = git(path, "status", "--short");
  const worktreeDiff = git(path, "diff", "--name-status", "--", gitlink);
  const indexDiff = git(path, "diff", "--cached", "--name-status", "--", gitlink);
  assert.equal(worktreeDiff, "D\tprojects/horizon-base");
  assert.equal(indexDiff, "");
  console.log("$ git status --short");
  console.log(status);
  console.log("$ git diff --cached --name-status -- projects/horizon-base");
  console.log(indexDiff || "(empty)");
  console.log(`${phase} upgrade restore: copied v2026.12.12 deletion remains unstaged`);
} finally {
  if (!stableGatewayStopped && gateway.exitCode === null) {
    gateway.kill("SIGTERM");
    await Promise.race([gatewayExited, delay(2_000)]);
    if (gateway.exitCode === null) gateway.kill("SIGKILL");
  }
}
JS

node "$proof_root/scenario.mjs" \
  "$candidate_root" "$proof_root/stable" "$proof_root/run" "$proof_side"
