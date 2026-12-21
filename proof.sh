#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

proof_file=".issue-229102-stderr-proof-${PROOF_SIDE}.ts"
trap 'rm -f "$proof_file"' EXIT
cat > "$proof_file" <<'TS'
import { EventEmitter, once } from "node:events";
import { PassThrough } from "node:stream";
import { gatewaySpawnBrokerState } from "./src/process/spawn-broker/context-state.js";
import type { SpawnBrokerHost } from "./src/process/spawn-broker/host-contract.js";
import type { BrokerChild } from "./src/process/spawn-broker/child.js";
import { prepareColdArchiveInProcess } from "./src/config/sessions/session-cold-storage-prepare-process.js";

type ListenerWarning = Error & { emitter?: unknown; type?: string; count?: number };
type ProofChild = { child: BrokerChild; stderr: PassThrough; sent: Promise<void> };
const side = process.env.PROOF_SIDE;
const children: ProofChild[] = [];
const warningEvents: ListenerWarning[] = [];
const onWarning = (warning: Error) => {
  warningEvents.push(warning as ListenerWarning);
};
const originalHost = gatewaySpawnBrokerState.host;
const originalStartupDisabled = gatewaySpawnBrokerState.startupDisabled;
const stderrEvents = ["unpipe", "error", "close", "finish", "drain"] as const;
const initialCounts = stderrEvents.map((event) => process.stderr.listenerCount(event));
const initialMaxListeners = process.stderr.getMaxListeners();
const originalWrite = process.stderr.write;
let forwarded = "";

function createChild(): ProofChild {
  const child = new EventEmitter() as unknown as BrokerChild;
  const stderr = new PassThrough();
  let resolveSent!: () => void;
  const sent = new Promise<void>((resolve) => {
    resolveSent = resolve;
  });
  Object.assign(child, {
    stderr,
    killed: false,
    exitCode: null,
    signalCode: null,
    notStarted: false,
    send: (_message: unknown, callback?: (error: Error | null) => void) => {
      callback?.(null);
      resolveSent();
      return true;
    },
    kill: () => true,
  });
  queueMicrotask(() => child.emit("spawn"));
  return { child, stderr, sent };
}

function warningCount(emitter: unknown) {
  return warningEvents.filter(
    (warning) => warning.name === "MaxListenersExceededWarning" && warning.emitter === emitter,
  ).length;
}

async function main() {
  if (side !== "base" && side !== "candidate") {
    throw new Error("Unexpected proof side");
  }
  const host = {
    spawn: () => {
      const value = createChild();
      children.push(value);
      return value.child;
    },
    waitForCleanup: async () => {},
  } as unknown as SpawnBrokerHost;

  process.stderr.write = ((
    chunk: Uint8Array | string,
    encodingOrCallback?: BufferEncoding | ((error?: Error | null) => void),
    callback?: (error?: Error | null) => void,
  ) => {
    const text = typeof chunk === "string" ? chunk : Buffer.from(chunk).toString();
    if (text.startsWith("archive-proof:")) {
      forwarded += text;
    }
    if (typeof encodingOrCallback === "function") {
      return originalWrite.call(process.stderr, chunk, encodingOrCallback);
    }
    if (encodingOrCallback) {
      return originalWrite.call(process.stderr, chunk, encodingOrCallback, callback);
    }
    return originalWrite.call(process.stderr, chunk, callback);
  }) as typeof process.stderr.write;
  process.on("warning", onWarning);
  gatewaySpawnBrokerState.host = host;
  gatewaySpawnBrokerState.startupDisabled = false;

  try {
    const pending = Array.from({ length: 14 }, () =>
      prepareColdArchiveInProcess(
        {} as Parameters<typeof prepareColdArchiveInProcess>[0],
        new AbortController().signal,
      ),
    );
    await Promise.all(children.map((value) => value.sent));
    await new Promise<void>((resolve) => setImmediate(resolve));
    const pipeWarnings = warningCount(process.stderr);

    for (const [index, value] of children.entries()) {
      value.stderr.end(Buffer.from(`archive-proof:${index}\n`));
    }
    await Promise.all(children.map((value) => once(value.stderr, "end")));
    for (const value of children) {
      value.child.emit("message", { type: "cold-prepared", results: [] });
      value.child.emit("close", 0, null);
    }
    await Promise.all(pending);

    const finalCounts = stderrEvents.map((event) => process.stderr.listenerCount(event));
    const limitsRestored = process.stderr.getMaxListeners() === initialMaxListeners;
    const listenersRestored = finalCounts.every((count, index) => count === initialCounts[index]);
    const expectedWarnings = side === "base" ? pipeWarnings > 0 : pipeWarnings === 0;

    const unrelated = new EventEmitter();
    unrelated.setMaxListeners(1);
    unrelated.on("proof-control", () => {});
    unrelated.on("proof-control", () => {});
    await new Promise<void>((resolve) => setImmediate(resolve));
    const negativeControlWarnings = warningCount(unrelated);

    if (!expectedWarnings || !limitsRestored || !listenersRestored) {
      throw new Error(
        `Unexpected ${side} result: pipeWarnings=${pipeWarnings}, limitsRestored=${limitsRestored}, listenersRestored=${listenersRestored}`,
      );
    }
    if (negativeControlWarnings !== 1) {
      throw new Error(`Unrelated listener warning control failed: ${negativeControlWarnings}`);
    }
    const receivedOutput = forwarded.split("\n").filter(Boolean).toSorted();
    const expectedOutput = Array.from({ length: children.length }, (_, index) =>
      `archive-proof:${index}`,
    ).toSorted();
    if (JSON.stringify(receivedOutput) !== JSON.stringify(expectedOutput)) {
      throw new Error(`Child diagnostic forwarding changed: received ${forwarded.length} bytes`);
    }
    process.stdout.write(
      `${JSON.stringify({ side, pipeWarnings, negativeControlWarnings, listenersRestored, limitsRestored, forwardedBytes: Buffer.byteLength(forwarded) })}\n`,
    );
  } finally {
    gatewaySpawnBrokerState.host = originalHost;
    gatewaySpawnBrokerState.startupDisabled = originalStartupDisabled;
    process.stderr.write = originalWrite;
    process.off("warning", onWarning);
  }
}

await main();
TS

pnpm exec tsx "$proof_file"
