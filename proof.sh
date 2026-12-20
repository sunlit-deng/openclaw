#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("./inputs.json").head')
input_base=$(node -p 'require("./inputs.json").base')
source_ref="auto-pr-validation-source/$input_head"
test_file=extensions/codex/src/app-server/transport-process-registration.test.ts
test_filter='unreadable parent process identity'
work=$(mktemp -d)
parent_pid=""
sudo_pid=""
cleanup() {
  if [[ -n "$parent_pid" ]]; then
    /usr/bin/sudo -n /bin/kill "$parent_pid" 2>/dev/null || true
  fi
  if [[ -n "$sudo_pid" ]]; then
    kill "$sudo_pid" 2>/dev/null || true
    wait "$sudo_pid" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

test "$(uname -s)" = Darwin
test "$(node -p 'process.platform')" = darwin
test "$(node -p 'process.arch')" = arm64
test -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}${SSH_AUTH_SOCK:-}"

mkdir -p "$work/repo"
git -C "$work/repo" init -q
if [[ "$side" == base ]]; then
  remote=https://github.com/openclaw/openclaw.git
  target=$input_base
else
  remote=https://github.com/sunlit-deng/openclaw.git
  target=$input_head
fi
git -C "$work/repo" remote add origin "$remote"
git -C "$work/repo" fetch -q --no-tags --depth=1 origin "$target"
test "$(git -C "$work/repo" rev-parse FETCH_HEAD)" = "$target"
git -C "$work/repo" switch -q --detach "$target"

if [[ "$side" == base ]]; then
  git -C "$work/repo" fetch -q --no-tags --depth=1 \
    https://github.com/sunlit-deng/openclaw.git "refs/heads/$source_ref"
  test "$(git -C "$work/repo" rev-parse FETCH_HEAD)" = "$input_head"
  git -C "$work/repo" show "FETCH_HEAD:$test_file" > "$work/candidate-test.ts"
  cp "$work/candidate-test.ts" "$work/repo/$test_file"
elif [[ "$side" != candidate ]]; then
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi

cd "$work/repo"
corepack enable
corepack prepare pnpm@12.15.0 --activate
test "$(pnpm --version)" = 12.15.0
pnpm install --frozen-lockfile --store-dir "$work/pnpm-store"

log="$work/focused-test.log"
if [[ "$side" == base ]]; then
  set +e
  pnpm test "$test_file" --maxWorkers=1 -t "$test_filter" > "$log" 2>&1
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    cat "$log"
    echo "pinned base unexpectedly passed the reboot regression tests" >&2
    exit 1
  fi
  grep -Fq 'clears a registration only when the child snapshot and signal probe confirm absence' "$log"
  grep -Fq 'preserves a registration when the child remains visible despite its unreadable parent' "$log"
  echo "expected pinned-base failures confirmed for both focused regression cases"
else
  pnpm test "$test_file" --maxWorkers=1 -t "$test_filter" > "$log" 2>&1 || {
    cat "$log"
    exit 1
  }
  grep -Fq 'clears a registration only when the child snapshot and signal probe confirm absence' "$log"
  grep -Fq 'preserves a registration when the child remains visible despite its unreadable parent' "$log"
  echo "candidate passed both focused unreadable-parent regression cases"
fi

mkdir -p .artifacts
cat > .artifacts/proof-live-203395.mts <<'TS'
import { createHash } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { spawn } from "node:child_process";
import { createPluginStateSyncKeyedStore } from "openclaw/plugin-sdk/plugin-state-store-runtime";
import { prepareCodexAppServerProcessRegistration } from "../extensions/codex/src/app-server/transport-process-registration.js";
import {
  DarwinProcessInspectionError,
  readDarwinProcessSnapshot,
} from "../src/process/darwin-process-inspection.js";

const options = {
  namespace: "app-server-processes",
  maxEntries: 512,
  overflowPolicy: "reject-new",
} as const;

async function runCase(parentPid: number, childPid: number, label: string) {
  const root = await mkdtemp(path.join(os.tmpdir(), "codex-203395-proof-"));
  const previous = process.env.OPENCLAW_STATE_DIR;
  process.env.OPENCLAW_STATE_DIR = root;
  let clearStore: (() => void) | undefined;
  try {
    const store = createPluginStateSyncKeyedStore<{
      parent: { pid: number; pgid: number; startedAt: string };
      child: {
        pid: number;
        pgid: number;
        startedAt: string;
        commandFingerprint: string;
      };
    }>("codex", options);
    clearStore = () => store.clear();
    const command = "/opt/codex app-server --listen stdio://";
    const startedAt = "Thu Jan 1 00:00:00 1970";
    store.register("stale-parent", {
      parent: { pid: parentPid, pgid: parentPid, startedAt },
      child: {
        pid: childPid,
        pgid: childPid,
        startedAt,
        commandFingerprint: createHash("sha256").update(command).digest("hex"),
      },
    });

    let status = "fulfilled";
    let reason: string | undefined;
    try {
      await prepareCodexAppServerProcessRegistration();
    } catch (error) {
      status = "rejected";
      reason = error && typeof error === "object" && "reason" in error
        ? String(error.reason)
        : error instanceof Error
          ? error.name
          : "unknown";
    }
    return { label, status, reason, preserved: store.lookup("stale-parent") !== undefined };
  } finally {
    clearStore?.();
    await rm(root, { recursive: true, force: true });
    if (previous === undefined) {
      delete process.env.OPENCLAW_STATE_DIR;
    } else {
      process.env.OPENCLAW_STATE_DIR = previous;
    }
  }
}

async function findUnreadableParentPid(): Promise<number> {
  const parentPid = Number(process.env.PROOF_PARENT_PID);
  if (!Number.isInteger(parentPid) || parentPid <= 1) {
    throw new Error("expected the live external parent PID from the proof wrapper");
  }
  try {
    await readDarwinProcessSnapshot(performance.now() + 1000, [parentPid]);
  } catch (error) {
    if (error instanceof DarwinProcessInspectionError && error.reason === "permission") {
      return parentPid;
    }
    throw error;
  }
  throw new Error("native process inspection could read the foreign parent's identity");
}

async function createExitedPid(): Promise<number> {
  const child = spawn("/bin/sleep", ["60"], { stdio: "ignore" });
  await new Promise<void>((resolve, reject) => {
    child.once("spawn", resolve);
    child.once("error", reject);
  });
  const pid = child.pid;
  if (!pid) throw new Error("sleep child did not receive a PID");
  const exited = new Promise<void>((resolve) => child.once("exit", () => resolve()));
  child.kill("SIGTERM");
  await exited;
  try {
    process.kill(pid, 0);
    throw new Error("exited child PID unexpectedly remains live");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ESRCH") throw error;
  }
  return pid;
}

async function createLivePid() {
  const child = spawn("/bin/sleep", ["60"], { stdio: "ignore" });
  await new Promise<void>((resolve, reject) => {
    child.once("spawn", resolve);
    child.once("error", reject);
  });
  if (!child.pid) throw new Error("sleep child did not receive a PID");
  return child;
}

const side = process.env.PROOF_SIDE;
const head = process.env.PROOF_HEAD;
const base = process.env.PROOF_BASE;
if (!["base", "candidate"].includes(side ?? "") || !head || !base) {
  throw new Error("expected exact proof side, head, and base");
}

const parentPid = await findUnreadableParentPid();
const absentPid = await createExitedPid();
const absent = await runCase(parentPid, absentPid, "stale-registration-with-absent-child");
const live = await createLivePid();
let control;
try {
  control = await runCase(parentPid, live.pid!, "stale-registration-with-live-child-control");
} finally {
  live.kill("SIGTERM");
}

const result = { side, base, head, parentInspection: "permission-denied", absent, control };
console.log(JSON.stringify(result));
const absentMatches = side === "candidate"
  ? absent.status === "fulfilled" && absent.preserved === false
  : absent.status === "rejected" && absent.reason === "permission" && absent.preserved === true;
const controlMatches = control.status === "rejected"
  && control.reason === "permission"
  && control.preserved === true;
if (!absentMatches || !controlMatches) {
  throw new Error("native process-boundary result did not match the pinned side");
}
TS

native_log="$work/native-process-boundary-proof.log"
test -x /usr/bin/sudo
repo_root=$PWD
cd /
echo "stage: starting root-owned fixture from $(pwd)"
/usr/bin/sudo -n -u root /bin/sh -c 'printf "%s %s\n" "$$" "$(id -u)"; exec /bin/sleep 300' > "$work/foreign-parent.log" 2>&1 &
sudo_pid=$!
echo "stage: sudo launcher pid=$sudo_pid"
root_uid=$(id -u root)
echo "stage: expected root uid=$root_uid"
parent_pid=""
parent_uid=""
for attempt in $(seq 1 100); do
  if [[ -s "$work/foreign-parent.log" ]]; then
    read -r parent_pid parent_uid < "$work/foreign-parent.log"
  fi
  [[ -n "$parent_pid" && -n "$parent_uid" ]] && break
  if ! kill -0 "$sudo_pid" 2>/dev/null; then
    echo "stage: sudo launcher exited before reporting PID and UID" >&2
    cat "$work/foreign-parent.log"
    exit 1
  fi
  sleep 0.1
done
if [[ -z "$parent_pid" || -z "$parent_uid" ]]; then
  cat "$work/foreign-parent.log"
  echo "could not read PID and UID from the live root-owned sleep process" >&2
  exit 1
fi
if [[ ! "$parent_pid" =~ ^[0-9]+$ || ! "$parent_uid" =~ ^[0-9]+$ || "$parent_pid" -le 1 ]]; then
  printf "invalid foreign-process identity pid=%s uid=%s\n" "$parent_pid" "$parent_uid" >&2
  exit 1
fi
printf "verified root worker pid=%s expected-uid=%s observed-uid=%s command=/bin/sleep\n" "$parent_pid" "$root_uid" "$parent_uid"
if [[ "$parent_uid" != "$root_uid" ]]; then
  echo "sleep process does not run as root" >&2
  exit 1
fi
cd "$repo_root"
if ! PROOF_SIDE="$side" PROOF_HEAD="$input_head" PROOF_BASE="$input_base" \
  PROOF_PARENT_PID="$parent_pid" \
  node --import ./scripts/tsx.mjs \
  .artifacts/proof-live-203395.mts > "$native_log" 2>&1; then
  cat "$native_log"
  exit 1
fi
cat "$native_log"
