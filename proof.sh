#!/usr/bin/env bash
set -euo pipefail

proof_file="$PWD/.issue-218480-linux-census-proof.mts"
cleanup() { rm -f "$proof_file"; }
trap cleanup EXIT

cat >"$proof_file" <<'TS'
import { spawn } from "node:child_process";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { isPidDefinitelyDead } from "./src/shared/pid-alive.js";
import {
  isProcessGroupGoneByCensus,
  readLinuxProcessGroupMemberAsync,
} from "./src/process/supervisor/service-child-group-ownership.js";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") {
  throw new Error("PROOF_SIDE must be base or candidate");
}

function expect(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

async function waitForStatus(pid: number, expected: string): Promise<string> {
  const deadline = Date.now() + 5_000;
  while (Date.now() < deadline) {
    try {
      const status = await readFile(`/proc/${pid}/status`, "utf8");
      if (new RegExp(`^State:\\s+${expected}\\b`, "m").test(status)) return status;
    } catch {
      // The process may not have appeared in procfs yet.
    }
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
  throw new Error(`PID ${pid} did not reach state ${expected}`);
}

const zombieSupervisor = spawn(
  "sh",
  ["-c", "setsid sleep 0.25 & echo $!; exec sleep 30"],
  { stdio: ["ignore", "pipe", "ignore"] },
);
let liveProcess: ReturnType<typeof spawn> | undefined;
let originalKill: typeof process.kill | undefined;
try {
  expect(zombieSupervisor.stdout, "zombie supervisor stdout is unavailable");
  const [pidLine] = await once(zombieSupervisor.stdout, "data");
  const zombiePid = Number(String(pidLine).trim());
  expect(Number.isSafeInteger(zombiePid) && zombiePid > 0, "invalid zombie PID");
  const zombieStatus = await waitForStatus(zombiePid, "Z");
  expect(/^Threads:\s+1\s*$/m.test(zombieStatus), "zombie is not single-threaded");
  expect((await readFile(`/proc/${zombiePid}/cmdline`)).length === 0, "zombie cmdline is not empty");
  const zombieMember = await readLinuxProcessGroupMemberAsync(zombiePid);
  expect(zombieMember.state.startsWith("Z"), "procfs census did not observe a zombie");
  expect(zombieMember.pgid === zombiePid, "zombie does not have an isolated process group");

  liveProcess = spawn("setsid", ["sleep", "30"], { stdio: "ignore" });
  expect(liveProcess.pid, "live control PID is unavailable");
  const livePid = liveProcess.pid;
  const liveStatus = await waitForStatus(livePid, "S");
  expect(/^Threads:\s+1\s*$/m.test(liveStatus), "live control is not single-threaded");
  const liveMember = await readLinuxProcessGroupMemberAsync(livePid);
  expect(liveMember.state.startsWith("S"), "procfs census did not observe the live control");
  expect(liveMember.pgid === livePid, "live control does not have an isolated process group");

  // The hosted runner drops all capabilities and uses one UID. Inject only the
  // kill(0) EPERM outcome; process states, procfs reads, and the production
  // process-group census remain real Linux observations on both sides.
  originalKill = process.kill;
  const realKill = originalKill.bind(process);
  const deniedProbePids = new Set([zombiePid, livePid]);
  process.kill = ((pid: number, signal?: NodeJS.Signals | number) => {
    if (deniedProbePids.has(pid) && (signal === 0 || signal === undefined)) {
      const error = new Error("permission denied by proof boundary") as NodeJS.ErrnoException;
      error.code = "EPERM";
      throw error;
    }
    return realKill(pid, signal);
  }) as typeof process.kill;

  const zombieGroupGone = isProcessGroupGoneByCensus(zombiePid);
  const liveDefinitelyDead = isPidDefinitelyDead(livePid);
  const liveGroupGone = isProcessGroupGoneByCensus(livePid);
  if (side === "base") {
    expect(!zombieGroupGone, "base unexpectedly discarded the EPERM one-thread zombie");
  } else {
    expect(zombieGroupGone, "candidate did not discard the EPERM one-thread zombie");
  }
  expect(!liveDefinitelyDead, "live EPERM control was classified as dead");
  expect(!liveGroupGone, "live EPERM control was classified as a gone process group");

  console.log(
    `PASS side=${side} real-procfs=zombie(Z,Threads:1,empty-cmdline) ` +
      `kill0=EPERM process-group-gone=${zombieGroupGone}`,
  );
  console.log(
    `PASS negative-control=live(S,Threads:1) kill0=EPERM ` +
      `definitely-dead=${liveDefinitelyDead} process-group-gone=${liveGroupGone}`,
  );
} finally {
  if (originalKill) process.kill = originalKill;
  for (const child of [liveProcess, zombieSupervisor]) {
    if (child?.pid && child.exitCode === null && child.signalCode === null) {
      child.kill("SIGKILL");
      await once(child, "exit").catch(() => undefined);
    }
  }
}
TS

pnpm exec tsx "$proof_file"
