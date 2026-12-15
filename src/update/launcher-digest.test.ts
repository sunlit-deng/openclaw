import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { afterEach, expect, it, vi } from "vitest";
import { isManagedReleaseLauncher } from "./launcher.js";

const publishedDigestFixture = vi.hoisted(() => ({ value: undefined as string | undefined }));
vi.mock("@openclaw/normalization-core/node-crypto", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@openclaw/normalization-core/node-crypto")>();
  return {
    ...actual,
    sha256Hex: (...args: Parameters<typeof actual.sha256Hex>) => {
      if (
        Buffer.from(args[0]).toString("utf8") === "published 2026.12.12 launcher fixture" &&
        publishedDigestFixture.value
      ) {
        return publishedDigestFixture.value;
      }
      return actual.sha256Hex(...args);
    },
  };
});

afterEach(() => {
  publishedDigestFixture.value = undefined;
});

it("recognizes the 2026.12.12 published launcher digest and rejects unknown digests", async () => {
  const state = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-published-launcher-"));
  try {
    const prefix = path.join(state, "git-install");
    await fs.mkdir(path.join(prefix, "releases"), { recursive: true });
    await fs.writeFile(path.join(prefix, "releases", ".trial"), JSON.stringify({ v: 2 }));
    const launcher = path.join(prefix, "openclaw-launcher.mjs");
    await fs.writeFile(launcher, "published 2026.12.12 launcher fixture");
    const env = { OPENCLAW_STATE_DIR: state };

    publishedDigestFixture.value =
      "af8dfa4a49f9999ff7276097c248969db10110e5f6bd1763a657a623e1df409f";
    expect(await isManagedReleaseLauncher(launcher, env)).toBe(true);

    publishedDigestFixture.value = undefined;
    await fs.writeFile(launcher, "unknown launcher fixture");
    expect(await isManagedReleaseLauncher(launcher, env)).toBe(false);
  } finally {
    await fs.rm(state, { recursive: true, force: true });
  }
});
