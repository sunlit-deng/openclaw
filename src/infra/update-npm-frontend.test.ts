import fs from "node:fs/promises";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { useAutoCleanupTempDirTracker } from "../../test/helpers/temp-dir.js";
import { withEnvAsync } from "../test-utils/env.js";
import { GIT_RELEASE_LAUNCHER } from "./git-release-paths.js";
import { resolveServingPackageFrontend } from "./update-npm-frontend.js";
import { resolveNpmGlobalPrefixLayoutFromPrefix } from "./update-npm-prefix.js";

const dirs = useAutoCleanupTempDirTracker(afterEach);

// A managed release serving from <state>/git-install, with frontends that forward to its launcher.
async function resolveWithForwardingFrontends(managers: Array<"npm" | "pnpm" | "bun">) {
  const base = dirs.make("openclaw-package-frontend-");
  const stateDir = path.join(base, "state");
  const bunInstall = path.join(base, "bun");
  const pnpmGlobalRoot = path.join(base, "pnpm", "global", "v11", "node_modules");
  const npmPrefix = path.join(base, "npm-prefix");
  const roots = {
    npm: path.join(resolveNpmGlobalPrefixLayoutFromPrefix(npmPrefix).globalRoot, "openclaw"),
    bun: path.join(bunInstall, "install", "global", "node_modules", "openclaw"),
    pnpm: path.join(pnpmGlobalRoot, "openclaw"),
  };
  const gitInstall = path.join(stateDir, "git-install");
  const releaseRoot = path.join(gitInstall, "releases", "2026.12.11", "openclaw");
  await fs.mkdir(releaseRoot, { recursive: true });
  await fs.symlink(
    path.join("releases", "2026.12.11", "openclaw"),
    path.join(gitInstall, "openclaw"),
  );
  const launcher = path.join(gitInstall, GIT_RELEASE_LAUNCHER);
  await fs.writeFile(launcher, "");
  for (const root of Object.values(roots)) {
    await fs.mkdir(root, { recursive: true });
  }
  for (const manager of managers) {
    await fs.writeFile(path.join(roots[manager], ".openclaw-launcher"), `${launcher}\n`);
  }
  const result = await withEnvAsync(
    { OPENCLAW_STATE_DIR: stateDir, BUN_INSTALL: bunInstall, BUN_INSTALL_GLOBAL_DIR: undefined },
    () =>
      resolveServingPackageFrontend(releaseRoot, 1000, async (argv) => ({
        code: 0,
        stdout: `${argv[0] === "pnpm" ? pnpmGlobalRoot : npmPrefix}\n`,
        stderr: "",
      })),
  );
  return { result, roots };
}

describe("resolveServingPackageFrontend", () => {
  it("finds a Bun global package that forwards to the serving release", async () => {
    const { result, roots } = await resolveWithForwardingFrontends(["bun"]);
    expect(result).toEqual({ manager: "bun", frontend: roots.bun });
  });

  it("finds a pnpm global package that forwards to the serving release", async () => {
    const { result, roots } = await resolveWithForwardingFrontends(["pnpm"]);
    expect(result).toEqual({ manager: "pnpm", frontend: roots.pnpm });
  });

  it("keeps the npm global package when it forwards to the serving release", async () => {
    const { result, roots } = await resolveWithForwardingFrontends(["npm", "pnpm", "bun"]);
    expect(result).toEqual({ manager: "npm", frontend: roots.npm });
  });
});
