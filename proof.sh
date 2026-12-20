#!/usr/bin/env bash
set -euo pipefail

input_base="$(node -p 'require("/inputs.json").base')"
input_head="$(node -p 'require("/inputs.json").head')"
printf 'Pinned base %s and candidate %s\n' "$input_base" "$input_head"

node --input-type=module <<'JS'
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import {
  closeSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { createServer } from "node:net";
import os from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

const side = process.env.PROOF_SIDE;
const inputs = JSON.parse(readFileSync("/inputs.json", "utf8"));
const repoRoot = process.cwd();
const expectedHead = side === "base" ? inputs.base : inputs.head;
assert.ok(["base", "candidate"].includes(side), `unexpected proof side: ${side}`);
assert.equal(execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim(), expectedHead);

const root = mkdtempSync(join(os.tmpdir(), "openclaw-gitlink-retention-"));
const source = join(root, "source");
const submoduleSource = join(root, "submodule-source");
const origin = join(root, "origin.git");
const state = join(root, "state");
const home = join(root, "home");
const gitlink = "projects/horizon-base";
const token = randomBytes(24).toString("hex");
for (const directory of [source, submoduleSource, state, home]) {
  mkdirSync(directory, { recursive: true });
}
const env = {
  ...process.env,
  HOME: home,
  GIT_CONFIG_NOSYSTEM: "1",
  OPENCLAW_STATE_DIR: state,
  OPENCLAW_CONFIG_PATH: join(state, "openclaw.json"),
  OPENCLAW_GATEWAY_TOKEN: token,
  OPENCLAW_SKIP_CHANNELS: "1",
  OPENCLAW_SKIP_GMAIL_WATCHER: "1",
  OPENCLAW_DISABLE_BONJOUR: "1",
};
const run = (command, args, options = {}) =>
  execFileSync(command, args, {
    cwd: options.cwd ?? root,
    env: options.env ?? env,
    encoding: "utf8",
    timeout: 600_000,
    maxBuffer: 64 * 1024 * 1024,
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
const git = (directory, ...args) => run("git", ["-C", directory, ...args]);
const candidateCli = join(repoRoot, "openclaw.mjs");
const openclaw = (...args) => JSON.parse(run(process.execPath, [candidateCli, ...args, "--json"]));
const rpc = (method, params) =>
  openclaw(
    "gateway",
    "call",
    method,
    "--params",
    JSON.stringify(params),
    "--timeout",
    "90000",
  );

let gateway;
let gatewayExited;
try {
  run(
    process.execPath,
    ["--import", "./scripts/tsx.mjs", "scripts/build-all.mts", "runtime"],
    { cwd: repoRoot },
  );
  assert.ok(
    existsSync(join(repoRoot, "dist/entry.mjs")) || existsSync(join(repoRoot, "dist/entry.js")),
    "candidate runtime build did not produce a CLI entry",
  );
  for (const repository of [source, submoduleSource]) {
    git(repository, "init", "-q", "-b", "main");
    git(repository, "config", "user.name", "OpenClaw Validation");
    git(repository, "config", "user.email", "validation@example.invalid");
    git(repository, "config", "commit.gpgSign", "false");
  }
  writeFileSync(join(submoduleSource, "README.md"), "tracked nested source\n");
  git(submoduleSource, "add", "README.md");
  git(submoduleSource, "commit", "-qm", "initial nested source");
  writeFileSync(join(source, "README.md"), "tracked worktree source\n");
  git(source, "add", "README.md");
  git(source, "-c", "protocol.file.allow=always", "submodule", "add", "-q", submoduleSource, gitlink);
  git(source, "commit", "-qm", "add uninitialized gitlink fixture");
  const moduleConfig = git(
    source,
    "config",
    "--null",
    "--file",
    ".gitmodules",
    "--get-regexp",
    "^submodule\\..*\\.path$",
  ).split("\0")[0];
  assert.ok(moduleConfig);
  const separator = moduleConfig.indexOf("\n");
  assert.ok(separator >= 0);
  const moduleKey = moduleConfig.slice(0, separator);
  const moduleName = moduleKey.slice("submodule.".length, -".path".length);
  assert.equal(moduleConfig.slice(separator + 1), gitlink);
  git(root, "init", "--bare", "-q", "-b", "main", origin);
  git(source, "remote", "add", "origin", origin);
  git(source, "push", "-qu", "origin", "main");

  const listener = createServer();
  listener.listen(0, "127.0.0.1");
  await once(listener, "listening");
  const address = listener.address();
  assert.ok(address && typeof address !== "string");
  const port = address.port;
  await new Promise((resolveClose, rejectClose) =>
    listener.close((error) => (error ? rejectClose(error) : resolveClose())),
  );
  writeFileSync(
    join(state, "openclaw.json"),
    JSON.stringify({
      gateway: {
        mode: "local",
        bind: "loopback",
        port,
        auth: { mode: "token", token },
        controlUi: { enabled: false },
      },
      agents: { defaults: { workspace: source } },
      plugins: { enabled: false },
    }),
  );

  const logFd = openSync(join(root, "gateway.log"), "w");
  gateway = spawn(process.execPath, [candidateCli, "gateway", "run", "--bind", "loopback", "--port", String(port)], {
    cwd: root,
    env,
    stdio: ["ignore", logFd, logFd],
  });
  closeSync(logFd);
  gatewayExited = once(gateway, "exit");
  let ready = false;
  for (let attempt = 0; attempt < 90 && gateway.exitCode === null; attempt++) {
    ready = await fetch(`http://127.0.0.1:${port}/readyz`, { signal: AbortSignal.timeout(1_000) }).then(
      (response) => response.ok,
      () => false,
    );
    if (ready) break;
    await delay(1_000);
  }
  assert.ok(ready, "isolated candidate Gateway did not become ready");

  const privateSession = rpc("sessions.create", {
    agentId: "main",
    worktree: true,
    worktreeName: "deinitialized-gitlink-proof",
  });
  const privateWorktree = privateSession.worktree.path;
  const privateId = privateSession.worktree.id;
  const privateGitlink = join(privateWorktree, gitlink);
  git(privateWorktree, "-c", "protocol.file.allow=always", "submodule", "update", "--init", "--", gitlink);
  git(privateGitlink, "config", "user.name", "OpenClaw Validation");
  git(privateGitlink, "config", "user.email", "validation@example.invalid");
  git(privateGitlink, "checkout", "-b", "private");
  writeFileSync(join(privateGitlink, "private-note.txt"), "retain this unpushed commit\n");
  git(privateGitlink, "add", "private-note.txt");
  git(privateGitlink, "commit", "-qm", "retain private submodule history");
  const privateHead = git(privateGitlink, "rev-parse", "HEAD");
  const moduleGitDir = resolve(
    privateWorktree,
    git(privateWorktree, "rev-parse", "--git-path", `modules/${moduleName}`),
  );
  assert.equal(git(moduleGitDir, "rev-parse", "refs/heads/private"), privateHead);
  git(privateWorktree, "submodule", "deinit", "-f", "--", gitlink);
  assert.deepEqual(readdirSync(privateGitlink), []);
  writeFileSync(join(privateWorktree, ".gitmodules"), "");
  git(privateWorktree, "add", ".gitmodules");
  git(privateWorktree, "commit", "-qm", "remove submodule mapping while retaining gitlink");
  assert.equal(git(privateWorktree, "status", "--porcelain"), "");
  rpc("sessions.patch", {
    key: privateSession.key,
    expectedSessionId: privateSession.sessionId,
    archived: true,
  });

  const renamedSession = rpc("sessions.create", {
    agentId: "main",
    worktree: true,
    worktreeName: "renamed-submodule-proof",
  });
  const renamedWorktree = renamedSession.worktree.path;
  const renamedId = renamedSession.worktree.id;
  const renamedCheckout = join(renamedWorktree, gitlink);
  const renamedModuleName = `${moduleName}-renamed`;
  git(
    renamedWorktree,
    "-c",
    "protocol.file.allow=always",
    "submodule",
    "update",
    "--init",
    "--",
    gitlink,
  );
  git(renamedCheckout, "config", "user.name", "OpenClaw Validation");
  git(renamedCheckout, "config", "user.email", "validation@example.invalid");
  git(renamedCheckout, "checkout", "-b", "private");
  writeFileSync(join(renamedCheckout, "private-note.txt"), "retain renamed private history\n");
  git(renamedCheckout, "add", "private-note.txt");
  git(renamedCheckout, "commit", "-qm", "retain private submodule history after rename");
  const renamedPrivateHead = git(renamedCheckout, "rev-parse", "HEAD");
  const renamedModuleGitDir = resolve(
    renamedWorktree,
    git(renamedWorktree, "rev-parse", "--git-path", `modules/${moduleName}`),
  );
  assert.equal(git(renamedModuleGitDir, "rev-parse", "refs/heads/private"), renamedPrivateHead);
  git(renamedWorktree, "submodule", "deinit", "-f", "--", gitlink);
  git(
    renamedWorktree,
    "config",
    "--file",
    ".gitmodules",
    "--rename-section",
    `submodule.${moduleName}`,
    `submodule.${renamedModuleName}`,
  );
  git(renamedWorktree, "add", ".gitmodules");
  git(renamedWorktree, "commit", "-qm", "rename submodule mapping with retained private history");
  rpc("sessions.patch", {
    key: renamedSession.key,
    expectedSessionId: renamedSession.sessionId,
    archived: true,
  });

  const emptySession = rpc("sessions.create", {
    agentId: "main",
    worktree: true,
    worktreeName: "empty-gitlink-proof",
  });
  const emptyWorktree = emptySession.worktree.path;
  const emptyId = emptySession.worktree.id;
  const emptyGitlink = join(emptyWorktree, gitlink);
  mkdirSync(emptyGitlink, { recursive: true });
  assert.match(git(emptyWorktree, "ls-files", "--stage", "--", gitlink), /^160000 /);
  rpc("sessions.patch", {
    key: emptySession.key,
    expectedSessionId: emptySession.sessionId,
    archived: true,
  });

  let job = openclaw("worktrees", "gc", "--retry-deferred");
  assert.ok(job.jobId, "GC command did not return a job id");
  let receipt;
  for (let attempt = 0; attempt < 300; attempt++) {
    receipt = openclaw("worktrees", "gc", "--job", job.jobId);
    if (receipt.state === "completed") break;
    assert.ok(["queued", "running"].includes(receipt.state), JSON.stringify(receipt));
    await delay(1_000);
  }
  assert.equal(receipt?.state, "completed", "worktree GC did not complete");
  const records = openclaw("worktrees", "list").worktrees;
  const privateRecord = records.find((record) => record.id === privateId);
  const renamedRecord = records.find((record) => record.id === renamedId);
  const emptyRecord = records.find((record) => record.id === emptyId);
  const privateBranchHead = existsSync(moduleGitDir)
    ? git(moduleGitDir, "for-each-ref", "--format=%(objectname)", "refs/heads/private")
    : "";
  const privateHistoryRetained = privateBranchHead === privateHead;
  const renamedModuleBranchHead = existsSync(renamedModuleGitDir)
    ? git(renamedModuleGitDir, "for-each-ref", "--format=%(objectname)", "refs/heads/private")
    : "";
  const renamedHistoryRetained = renamedModuleBranchHead === renamedPrivateHead;
  if (side === "base") {
    let unmappedHistoryOutcome;
    if (privateRecord?.removedAt) {
      assert.equal(existsSync(privateWorktree), false, "base kept the worktree after marking it removed");
      assert.equal(privateHistoryRetained, false, "base removed the worktree but retained private submodule history");
      unmappedHistoryOutcome = "lost after .gitmodules mapping removal";
    } else {
      assert.ok(privateRecord && existsSync(privateWorktree), "base neither listed nor kept the unmapped gitlink worktree");
      assert.equal(privateHistoryRetained, true, "base kept the worktree but lost private submodule history");
      unmappedHistoryOutcome = "preserved by the pinned base";
    }
    assert.ok(existsSync(renamedWorktree), "base deleted the renamed-mapping worktree");
    assert.equal(renamedHistoryRetained, true, "base lost renamed submodule history");
    assert.ok(emptyRecord && existsSync(emptyWorktree), "base unexpectedly removed the empty uninitialized gitlink");
    console.log(JSON.stringify({
      side,
      deinitializedHistory: unmappedHistoryOutcome,
      renamedSubmoduleHistory: "preserved by the pinned base after .gitmodules section rename",
      emptyUninitializedGitlink: "still protected by base behavior",
    }));
  } else {
    assert.ok(privateRecord && existsSync(privateWorktree), "candidate removed the deinitialized submodule worktree");
    assert.equal(privateRecord.removedAt, undefined);
    assert.equal(privateHistoryRetained, true, "candidate lost the deinitialized submodule history");
    assert.ok(renamedRecord && existsSync(renamedWorktree), "candidate removed the renamed submodule worktree");
    assert.equal(renamedRecord.removedAt, undefined);
    assert.equal(renamedHistoryRetained, true, "candidate lost renamed submodule history");
    assert.ok(emptyRecord?.snapshotRef, "candidate did not retain a recovery snapshot for the empty sibling");
    assert.equal(existsSync(emptyWorktree), false, "candidate kept the empty uninitialized sibling");
    const restored = openclaw("worktrees", "restore", emptyId);
    assert.match(git(restored.path, "ls-files", "--stage", "--", gitlink), /^160000 /);
    assert.deepEqual(readdirSync(join(restored.path, gitlink)), []);
    console.log(JSON.stringify({
      side,
      deinitializedHistory: "preserved",
      renamedSubmoduleHistory: "preserved after .gitmodules section rename",
      emptyUninitializedGitlink: "removed and restored as an empty gitlink directory",
    }));
  }
} finally {
  if (gateway && gateway.exitCode === null) {
    gateway.kill("SIGTERM");
    const stopped = await Promise.race([gatewayExited.then(() => true), delay(10_000).then(() => false)]);
    if (!stopped) gateway.kill("SIGKILL");
  }
  rmSync(root, { recursive: true, force: true });
}
JS
