import fs from "node:fs/promises";
import path from "node:path";
import { resolveBunGlobalInstallOwner } from "./detect-package-manager.js";
import { ignoreMissingPath } from "./errno.js";
import { applyPathPrepend } from "./path-prepend.js";
import {
  GIT_RELEASE_LAUNCHER,
  resolveGitReleasePrefix,
  servingGitReleaseSlot,
} from "./git-release-paths.js";
import { readPackageReleaseSlotSync } from "./package-release-slot-path.js";
import { realpathOrResolve } from "./path-existence.js";
import type { CommandRunner } from "./update-global-command-runner.js";
import { globalPackageManagerProbeOptions } from "./update-global-env.js";
import { resolvePnpmGlobalDirFromGlobalRoot } from "./update-native-package-owner.js";
import { probeNpmGlobalPrefix, readPackageManagerProbeValue } from "./update-npm-prefix.js";

export function readPackageForwardingLauncher(root: string) {
  return fs
    .readFile(path.join(root, ".openclaw-launcher"), "utf8")
    .then((marker) => fs.realpath(path.resolve(marker.trim())))
    .catch(ignoreMissingPath);
}

// The npm, pnpm, or Bun global package that forwards to the serving managed release.
export async function resolveServingPackageFrontend(
  root: string,
  timeoutMs: number,
  runCommand: CommandRunner,
): Promise<{ manager: "npm" | "pnpm" | "bun"; frontend: string } | undefined> {
  const slot = readPackageReleaseSlotSync(servingGitReleaseSlot(resolveGitReleasePrefix()));
  if (!slot || slot.releaseRoot !== (await realpathOrResolve(root))) {
    return undefined;
  }
  const launcher = path.join(slot.prefix, GIT_RELEASE_LAUNCHER);
  const npmLayout = await probeNpmGlobalPrefix(runCommand, timeoutMs);
  if (npmLayout) {
    const npmFrontend = path.join(npmLayout.globalRoot, "openclaw");
    if ((await readPackageForwardingLauncher(npmFrontend)) === launcher) {
      return { manager: "npm", frontend: npmFrontend };
    }
  }
  const pnpmOptions = globalPackageManagerProbeOptions(timeoutMs);
  applyPathPrepend(pnpmOptions.env, [path.dirname(process.execPath)]);
  const pnpmResult = await runCommand(["pnpm", "root", "-g"], pnpmOptions).catch(() => null);
  const pnpmGlobalRoot = pnpmResult?.code === 0 ? readPackageManagerProbeValue(pnpmResult.stdout) : "";
  if (pnpmGlobalRoot && resolvePnpmGlobalDirFromGlobalRoot(pnpmGlobalRoot)) {
    const pnpmFrontend = path.join(pnpmGlobalRoot, "openclaw");
    if ((await readPackageForwardingLauncher(pnpmFrontend)) === launcher) {
      return { manager: "pnpm", frontend: pnpmFrontend };
    }
  }
  const bunFrontend = path.join(resolveBunGlobalInstallOwner().globalRoot, "openclaw");
  return (await readPackageForwardingLauncher(bunFrontend)) === launcher
    ? { manager: "bun", frontend: bunFrontend }
    : undefined;
}
