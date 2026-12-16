import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { beforeEach, expect, it, vi } from "vitest";
import * as cleanup from "./cleanup-command.test-support.js";
import { resetCommand } from "./reset.js";

const runtime = cleanup.createCleanupCommandRuntime();
const run = (scope: Parameters<typeof resetCommand>[1]["scope"] = "full", dryRun = false) =>
  resetCommand(runtime, { scope, yes: true, nonInteractive: true, dryRun });
const expectIncomplete = async (scope?: Parameters<typeof resetCommand>[1]["scope"]) => {
  await expect(run(scope)).rejects.toMatchObject({ name: "ExitError", code: 1 });
  expect(cleanup.cleanupCommandLogMessages(runtime).join("\n")).not.toMatch(/^Next:/m);
};

beforeEach(() => {
  cleanup.resetCleanupCommandMocks();
  cleanup.silenceCleanupCommandRuntime(runtime);
});

it.each(["isLoaded", "stop"] as const)(
  "preserves user data when gateway %s fails",
  async (method) => {
    cleanup.gatewayService[method].mockRejectedValue(new Error(`${method} failed`));

    await expect(run()).rejects.toMatchObject({ name: "ExitError", code: 1 });

    expect(cleanup.removeStateAndLinkedPaths).not.toHaveBeenCalled();
    expect(cleanup.removeWorkspaceDirs).not.toHaveBeenCalled();
  },
);

it("stops the managed Gateway before loading the destructive cleanup plan", async () => {
  cleanup.gatewayService.stop.mockImplementation(async () => {
    expect(cleanup.resolveCleanupPlanForRemoval).not.toHaveBeenCalled();
  });

  await run();

  expect(cleanup.resolveCleanupPlanForRemoval).toHaveBeenCalledOnce();
});

it.each([
  ["config+creds+sessions", true],
  ["config", false],
] as const)("recommends backup for %s: %s", async (scope, expected) => {
  await run(scope, true);
  const logs = cleanup.cleanupCommandLogMessages(runtime);
  expect(logs.some((message) => message.includes("openclaw backup create"))).toBe(expected);
});

it.each([
  ["state", cleanup.removeStateAndLinkedPaths, false],
  ["workspace", cleanup.removeWorkspaceDirs, ["/tmp/.openclaw/workspace"]],
] as const)("reports incomplete full reset when %s cleanup fails", async (kind, remove, result) => {
  remove.mockResolvedValueOnce(result);
  await expectIncomplete();
  if (kind === "state") {
    expect(cleanup.removeWorkspaceDirs.mock.lastCall?.[2]).toMatchObject({
      dryRun: false,
      removeStateRows: true,
    });
  }
});

it("reports a failed config-only removal", async () => {
  cleanup.removePath.mockResolvedValueOnce({ ok: false });
  await expectIncomplete("config");

  expect(runtime.error).toHaveBeenCalledWith(expect.stringContaining("retry reset"));
  expect(cleanup.removePath).toHaveBeenCalledWith(
    "/tmp/.openclaw/openclaw.json",
    runtime,
    { dryRun: false, label: "/tmp/.openclaw/openclaw.json", fileOnly: true },
  );
});

it.each([true, false])(
  "file-only removal refuses directory targets and preserves their contents (dryRun=%s)",
  async (dryRun) => {
    const { removePath } = await vi.importActual<typeof import("./cleanup-utils.js")>(
      "./cleanup-utils.js",
    );
    const root = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-config-reset-"));
    const target = path.join(root, "state");
    const sentinel = path.join(target, "workspace.txt");
    await fs.mkdir(target);
    await fs.writeFile(sentinel, "keep me");
    try {
      const result = await removePath(target, cleanup.createCleanupCommandRuntime(), {
        dryRun,
        fileOnly: true,
      });

      expect(result.ok).toBe(false);
      await expect(fs.readFile(sentinel, "utf8")).resolves.toBe("keep me");
    } finally {
      await fs.rm(root, { recursive: true, force: true });
    }
  },
);

it("file-only removal unlinks a regular config file", async () => {
  const { removePath } = await vi.importActual<typeof import("./cleanup-utils.js")>(
    "./cleanup-utils.js",
  );
  const root = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-config-file-reset-"));
  const target = path.join(root, "openclaw.json");
  await fs.writeFile(target, "{}");
  try {
    const result = await removePath(target, cleanup.createCleanupCommandRuntime(), {
      fileOnly: true,
    });

    expect(result.ok).toBe(true);
    await expect(fs.access(target)).rejects.toMatchObject({ code: "ENOENT" });
  } finally {
    await fs.rm(root, { recursive: true, force: true });
  }
});
