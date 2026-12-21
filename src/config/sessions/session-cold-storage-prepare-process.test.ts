import { EventEmitter, once } from "node:events";
import { PassThrough } from "node:stream";
import { afterEach, expect, it, vi } from "vitest";
import { getSpawnBroker } from "../../process/spawn-broker/context-state.js";
import type { SpawnBrokerHost } from "../../process/spawn-broker/host-contract.js";
import type { BrokerChild } from "../../process/spawn-broker/child.js";
import { prepareColdArchiveInProcess } from "./session-cold-storage-prepare-process.js";

vi.mock("../../process/spawn-broker/context-state.js", () => ({
  getSpawnBroker: vi.fn(),
}));

afterEach(() => {
  vi.restoreAllMocks();
  vi.mocked(getSpawnBroker).mockReset();
});

function createBrokerChild() {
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
    kill: () => {
      Object.assign(child, { killed: true, signalCode: "SIGKILL" });
      stderr.destroy();
      queueMicrotask(() => child.emit("close", null, "SIGKILL"));
      return true;
    },
  });
  queueMicrotask(() => child.emit("spawn"));
  return { child, sent, stderr };
}

function useBroker(child: BrokerChild) {
  const broker = {
    spawn: vi.fn(() => child),
    waitForCleanup: vi.fn(async () => {}),
  } as unknown as SpawnBrokerHost;
  vi.mocked(getSpawnBroker).mockReturnValue(broker);
  return broker;
}

const pipeEvents = ["unpipe", "error", "close", "finish", "drain"] as const;

function setProcessStderrAtPipeLimit() {
  const originalLimit = process.stderr.getMaxListeners();
  const added: Array<{ event: (typeof pipeEvents)[number]; listener: () => void }> = [];
  process.stderr.setMaxListeners(0);
  for (const event of pipeEvents) {
    while (process.stderr.listenerCount(event) < 10) {
      const listener = () => {};
      process.stderr.on(event, listener);
      added.push({ event, listener });
    }
  }
  process.stderr.setMaxListeners(10);
  return () => {
    for (const { event, listener } of added) {
      process.stderr.off(event, listener);
    }
    process.stderr.setMaxListeners(originalLimit);
  };
}

it("scopes the stderr listener allowance to pipe attachment and keeps diagnostics", async () => {
  const restoreListenerSetup = setProcessStderrAtPipeLimit();
  const { child, sent, stderr } = createBrokerChild();
  useBroker(child);
  const beforeCounts = pipeEvents.map((event) => process.stderr.listenerCount(event));
  const beforeMaxListeners = process.stderr.getMaxListeners();
  const warnings: Array<Error & { emitter?: unknown; type?: string }> = [];
  const onWarning = (warning: Error) => {
    warnings.push(warning as Error & { emitter?: unknown; type?: string });
  };
  process.on("warning", onWarning);
  const chunks: Buffer[] = [];
  const write = vi.spyOn(process.stderr, "write");
  write.mockImplementation(
    ((
      chunk: Uint8Array | string,
      encodingOrCallback?: BufferEncoding | ((error?: Error | null) => void),
      callback?: (error?: Error | null) => void,
    ) => {
      chunks.push(Buffer.from(chunk));
      const done = typeof encodingOrCallback === "function" ? encodingOrCallback : callback;
      done?.(null);
      return true;
    }) as typeof process.stderr.write,
  );

  const pending = prepareColdArchiveInProcess(
    {} as Parameters<typeof prepareColdArchiveInProcess>[0],
    new AbortController().signal,
  );
  const unrelatedListener = () => {};
  try {
    await sent;
    await new Promise<void>((resolve) => setImmediate(resolve));
    expect(warnings.filter((warning) => warning.emitter === process.stderr)).toEqual([]);
    expect(pipeEvents.map((event) => process.stderr.listenerCount(event))).toEqual(
      beforeCounts.map((count) => count + 1),
    );
    expect(process.stderr.getMaxListeners()).toBe(beforeMaxListeners);

    process.stderr.on("close", unrelatedListener);
    await new Promise<void>((resolve) => setImmediate(resolve));
    expect(
      warnings.some(
        (warning) => warning.emitter === process.stderr && warning.type === "close",
      ),
    ).toBe(true);
    process.stderr.off("close", unrelatedListener);

    stderr.end(Buffer.from("cold archive diagnostic\n"));
    await once(stderr, "end");
    child.emit("message", { type: "cold-prepared", results: [] });
    child.emit("close", 0, null);

    await expect(pending).resolves.toEqual([]);
    expect(Buffer.concat(chunks).toString()).toBe("cold archive diagnostic\n");
    expect(pipeEvents.map((event) => process.stderr.listenerCount(event))).toEqual(beforeCounts);
  } finally {
    process.stderr.off("close", unrelatedListener);
    process.off("warning", onWarning);
    restoreListenerSetup();
  }
});

it("cleans up broker stderr forwarding after a child error", async () => {
  const { child, sent, stderr } = createBrokerChild();
  useBroker(child);
  const beforeCounts = pipeEvents.map((event) => process.stderr.listenerCount(event));
  const pending = prepareColdArchiveInProcess(
    {} as Parameters<typeof prepareColdArchiveInProcess>[0],
    new AbortController().signal,
  );
  await sent;
  const childError = new Error("archive child failed");
  child.emit("error", childError);
  stderr.destroy();
  child.emit("close", null, null);

  await expect(pending).rejects.toThrow("archive child failed");
  expect(stderr.listenerCount("data")).toBe(0);
  expect(pipeEvents.map((event) => process.stderr.listenerCount(event))).toEqual(beforeCounts);
});
