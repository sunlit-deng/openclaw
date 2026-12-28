import {
  findSystemdServiceAccountMismatch,
  type SystemdServiceAccountMismatch,
} from "../daemon/service-inspection-error.js";
import { gatewayServiceCommandMatchesRoot } from "../daemon/service-layout.js";
import type { GatewayServiceCommandConfig } from "../daemon/service-types.js";
import { findInstalledSystemdGatewayScope } from "../daemon/systemd-scope.js";
import { readSystemdServiceExecStart } from "../daemon/systemd-service-files.js";
import { hasCommandProcessCleanupError } from "../process/exec-result.js";

const PACKAGE_UPDATE_DOCS =
  "https://docs.openclaw.ai/install/updating/update-methods#alternative-manual-npm-pnpm-or-bun";

export function formatForegroundPackageUpdateRecovery(): string {
  return `Use the package-only install command for the package manager and existing prefix. If a Gateway is running in the foreground, stop it first and start it again with the original account after the package update. See ${PACKAGE_UPDATE_DOCS}.`;
}

export function formatPackageUpdateRefusalRecovery(
  platform: NodeJS.Platform,
  hasMatchingSystemService: boolean,
): string {
  if (platform === "linux") {
    return hasMatchingSystemService
      ? " Run: sudo openclaw update."
      : ` ${formatForegroundPackageUpdateRecovery()}`;
  }
  return ` Run the update as the user that owns it${
    platform === "win32"
      ? "."
      : ", or, if OpenClaw runs as a system service, run: sudo openclaw update"
  }`;
}

export async function findMatchingSystemServiceForPackage(
  env: NodeJS.ProcessEnv,
  root: string,
  options: { timeoutMs?: number } = {},
): Promise<boolean> {
  if (process.platform !== "linux") {
    return false;
  }
  const timeoutMs = options.timeoutMs ?? 10_000;
  try {
    const skipped: SystemdServiceAccountMismatch[] = [];
    const target = await findInstalledSystemdGatewayScope(env, {
      timeoutMs,
      onAccountMismatch: (mismatch) => skipped.push(mismatch),
    });
    if (target?.scope === "system") {
      let command: GatewayServiceCommandConfig | null;
      try {
        command = await readSystemdServiceExecStart(env, {
          systemdReadTarget: target,
          requireEffective: true,
          timeoutMs,
        });
      } catch (error) {
        if (hasCommandProcessCleanupError(error)) {
          throw error;
        }
        const mismatch = findSystemdServiceAccountMismatch(error);
        if (!mismatch || !isPackageOnlyServiceAccount(mismatch.serviceUser)) {
          return false;
        }
        return (await gatewayServiceCommandMatchesRoot(root, mismatch)) === true;
      }
      return (
        command !== null &&
        process.geteuid?.() !== 0 &&
        (await gatewayServiceCommandMatchesRoot(root, command)) === true
      );
    }
    if (target) {
      return false;
    }
    for (const mismatch of skipped) {
      if (!isPackageOnlyServiceAccount(mismatch.serviceUser)) {
        continue;
      }
      if ((await gatewayServiceCommandMatchesRoot(root, mismatch)) === true) {
        return true;
      }
    }
    return false;
  } catch (error) {
    if (hasCommandProcessCleanupError(error)) {
      throw error;
    }
    const mismatch = findSystemdServiceAccountMismatch(error);
    if (!mismatch || !isPackageOnlyServiceAccount(mismatch.serviceUser)) {
      return false;
    }
    return (await gatewayServiceCommandMatchesRoot(root, mismatch)) === true;
  }
}

function isPackageOnlyServiceAccount(serviceUser: string): boolean {
  return Boolean(serviceUser) && !["root", "0"].includes(serviceUser);
}
