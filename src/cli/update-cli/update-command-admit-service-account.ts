import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { isBunRuntime, isNodeRuntime } from "../../daemon/runtime-binary.js";
import {
  findSystemdServiceAccountMismatch,
  type SystemdServiceAccountMismatch,
} from "../../daemon/service-inspection-error.js";
import { gatewayServiceCommandMatchesRoot } from "../../daemon/service-layout.js";
import type { GatewayServiceCommandConfig } from "../../daemon/service-types.js";
import { findInstalledSystemdGatewayScope } from "../../daemon/systemd-scope.js";
import { readSystemdServiceExecStart } from "../../daemon/systemd-service-files.js";
import { parseRegistryNpmSpec } from "../../infra/npm-registry-spec.js";
import type { UpdateAdmissionContext } from "../../infra/update-admission-contract.js";
import { channelToNpmTag } from "../../infra/update-channels.js";
import { detectGlobalInstallManagerForRoot, globalInstallArgs } from "../../infra/update-global.js";
import { resolveNpmGlobalPrefixLayoutFromGlobalRoot } from "../../infra/update-npm-prefix.js";
import {
  hasCommandProcessCleanupError,
  ignoreNonCleanupCommandError,
} from "../../process/exec-result.js";
import { runCommandWithTimeout } from "../../process/exec.js";
import { formatRecoveryCommand } from "../command-format.js";
import { quoteCliArg } from "../quote-cli-arg.js";

const SYSTEM_SERVICE_UPDATE_DOCS =
  "https://docs.openclaw.ai/install/updating#linux-system-service-run-by-another-account";

const MANUAL_UPDATE_DOCS =
  "https://docs.openclaw.ai/install/updating/update-methods#alternative-manual-npm-pnpm-or-bun";

const INSPECTION_TIMEOUT_MS = 10_000;

export async function inspectSystemServiceAccountForAdmission(params: {
  env: NodeJS.ProcessEnv;
  root: string;
  installation: UpdateAdmissionContext["installation"];
  target: UpdateAdmissionContext["target"];
}): Promise<{ message: string; nextAction: string } | undefined> {
  const mismatch = await findSystemServiceAccountMismatch(params);
  if (!mismatch) {
    return undefined;
  }
  const packageMatch = await gatewayServiceCommandMatchesRoot(params.root, {
    programArguments: mismatch.programArguments,
    workingDirectory: mismatch.workingDirectory,
  });
  return formatSystemServiceAccountRefusal(params, mismatch, packageMatch === true);
}

export function formatSystemServiceAccountRefusal(
  params: {
    root: string;
    installation?: Pick<UpdateAdmissionContext["installation"], "packageManager" | "globalRoot">;
    target: Pick<UpdateAdmissionContext["target"], "spec"> &
      Partial<Pick<UpdateAdmissionContext["target"], "source" | "tag" | "channel">>;
  },
  mismatch: SystemdServiceAccountMismatch,
  verifiedPackageMatch = false,
  manager?: string | null,
): { message: string; nextAction: string } {
  const unit = quoteCliArg(mismatch.unitName);
  const requested = params.target.spec.trim();
  const packageManager =
    manager === "npm" || manager === "pnpm" || manager === "bun"
      ? manager
      : params.installation?.packageManager;
  const globalRoot = params.installation?.globalRoot ?? path.dirname(params.root);
  const prefix =
    packageManager === "npm" && path.isAbsolute(globalRoot)
      ? resolveNpmGlobalPrefixLayoutFromGlobalRoot(globalRoot)?.prefix
      : undefined;
  const spec = resolveManualRecoverySpec(params.target);
  let install: string | undefined;
  if (verifiedPackageMatch && packageManager && spec && (packageManager !== "npm" || prefix)) {
    try {
      install = ["sudo", ...globalInstallArgs(packageManager, spec, params.root, prefix)]
        .map(quoteCliArg)
        .join(" ");
    } catch {
      install = undefined;
    }
  }
  const requestedPackage = requested
    ? `requested package ${requested}`
    : "requested package update";
  const nextAction = install
    ? `Run sudo systemctl stop ${unit} && ${install} && (sudo systemctl reset-failed ${unit} || true) && sudo systemctl start ${unit}. Follow the backup and ownership-repair instructions at ${SYSTEM_SERVICE_UPDATE_DOCS}.`
    : `Inspect ${mismatch.unitName}'s effective ExecStart. If it runs ${params.root}, follow ${SYSTEM_SERVICE_UPDATE_DOCS} to install the requested package with its owning package manager and prefix, then start the unit as ${mismatch.serviceUser || "its service account"}.`;
  return {
    message: `Gateway service ${mismatch.unitName} runs as ${mismatch.serviceUser || "root"}; this update runs as ${os.userInfo().username}, so it cannot inspect that account's state. The ${requestedPackage} was not installed and the unit was not stopped. ${nextAction}`,
    nextAction,
  };
}

function resolveManualRecoverySpec(
  target: Pick<UpdateAdmissionContext["target"], "spec"> &
    Partial<Pick<UpdateAdmissionContext["target"], "source" | "tag" | "channel">>,
): string | undefined {
  const requested = target.spec.trim();
  if (target.source === "artifact") {
    return path.isAbsolute(requested) ? requested : undefined;
  }
  const registrySpec =
    !requested || requested === "openclaw"
      ? `openclaw@${target.tag?.trim() || channelToNpmTag(target.channel ?? "stable")}`
      : requested.includes("@")
        ? requested
        : `openclaw@${requested}`;
  return parseRegistryNpmSpec(registrySpec)?.raw;
}

// Root updating a system unit that runs as another account replaces its package in place.
export async function findSystemServicePackageUnit(env: NodeJS.ProcessEnv, root: string) {
  if (process.geteuid?.() !== 0) {
    return undefined;
  }
  const unit = await findSystemServiceAccountMismatch({ env, root });
  return unit?.serviceUser && !["root", "0"].includes(unit.serviceUser) ? unit : undefined;
}

async function systemServiceUpdateAdvice(
  env: NodeJS.ProcessEnv,
  root: string,
  version: string,
  restart = true,
) {
  const own: Array<{
    command: GatewayServiceCommandConfig | null;
    unitName: string;
    serviceUser: string;
  }> = [];
  const unverified: Array<{
    command: GatewayServiceCommandConfig | null;
    unitName: string;
    serviceUser: string;
  }> = [];
  const callerUid = process.geteuid?.();
  const other = await findSystemServiceAccountMismatch({
    env,
    root,
    onOwnCommand: (command, unitName) =>
      own.push({
        command,
        unitName,
        serviceUser: callerUid === undefined ? "" : String(callerUid),
      }),
    onUnverifiedCommand: (command, unitName, serviceUser) =>
      unverified.push({ command, unitName, serviceUser }),
  });
  const candidates = [
    ...(other
      ? [
          {
            unitName: other.unitName,
            command: {
              programArguments: other.programArguments,
              workingDirectory: other.workingDirectory,
            },
            serviceUser: other.serviceUser,
          },
        ]
      : []),
    ...own,
    ...unverified,
  ];
  let matched:
    | { unitName: string; command: GatewayServiceCommandConfig | null; serviceUser: string }
    | undefined;
  const inspected: Array<{
    unitName: string;
    command: GatewayServiceCommandConfig | null;
    serviceUser: string;
    matches: boolean | null;
  }> = [];
  for (const candidate of candidates) {
    const matches = await gatewayServiceCommandMatchesRoot(root, candidate.command);
    inspected.push({ ...candidate, matches });
    if (matches === true) {
      matched = candidate;
      break;
    }
  }
  if (!matched) {
    const service = inspected.find((candidate) => candidate.matches === null);
    if (service) {
      const manager = await detectGlobalInstallManagerForRoot(
        runCommandWithTimeout,
        root,
        INSPECTION_TIMEOUT_MS,
      ).catch(ignoreNonCleanupCommandError);
      const recovery = formatManualPackageRecovery(env, root, `openclaw@${version}`, manager);
      return `System service ${service.unitName} could not be confirmed as the package at ${root}. The unit was not stopped and no package was changed. Inspect its effective ExecStart first. If it runs this package, ${recovery} Steps: ${SYSTEM_SERVICE_UPDATE_DOCS}`;
    }
    return undefined;
  }
  if (!matched.serviceUser || ["root", "0"].includes(matched.serviceUser)) {
    const manager = await detectGlobalInstallManagerForRoot(
      runCommandWithTimeout,
      root,
      INSPECTION_TIMEOUT_MS,
    ).catch(ignoreNonCleanupCommandError);
    const recovery = formatManualPackageRecovery(env, root, `openclaw@${version}`, manager);
    return `System service ${matched.unitName} runs as root, which the package-only service updater does not target. ${recovery} Steps: ${SYSTEM_SERVICE_UPDATE_DOCS}`;
  }
  const runtime = await resolveRootOwnedPath(matched.command?.programArguments[0] ?? "");
  const entrypoint = await resolveRootOwnedPath(path.join(root, "openclaw.mjs"));
  if (!runtime || !entrypoint) {
    return `System service ${matched.unitName} runs the package at ${root}, but its runtime or package entrypoint is not in a root-owned path. The unit was not stopped and no package was changed. Ask an administrator to install the service runtime and package under root-owned paths, then retry. Steps: ${SYSTEM_SERVICE_UPDATE_DOCS}`;
  }
  if (!isNodeRuntime(runtime) && !isBunRuntime(runtime)) {
    return `System service ${matched.unitName} runs the package at ${root}, but ExecStart does not use a direct Node or Bun runtime. The unit was not stopped and no package was changed. Set ExecStart to an absolute compatible runtime and preserve the package entrypoint, arguments and selectors before retrying. Steps: ${SYSTEM_SERVICE_UPDATE_DOCS}`;
  }
  const command = [
    "sudo",
    `OPENCLAW_SYSTEMD_UNIT=${quoteCliArg(matched.unitName)}`,
    quoteCliArg(runtime),
    quoteCliArg(entrypoint),
    "update",
    ...(restart ? [] : ["--no-restart"]),
    "--tag",
    quoteCliArg(version),
  ].join(" ");
  const outcome = restart
    ? "The installed system-service updater targets that package, checks Gateway readiness, and restores the previous package if startup fails."
    : "The installed system-service updater targets that package and leaves the Gateway running without restarting it.";
  return `System service ${matched.unitName} runs the package at ${root}. Run ${command}. ${outcome} Steps: ${SYSTEM_SERVICE_UPDATE_DOCS}`;
}

function formatManualPackageRecovery(
  env: NodeJS.ProcessEnv,
  root: string,
  spec: string,
  manager: string | null | undefined,
): string {
  const windows = process.platform === "win32";
  const prefix =
    manager === "npm" && resolveNpmGlobalPrefixLayoutFromGlobalRoot(path.dirname(root))?.prefix;
  const installSpec = quoteCliArg(spec);
  const install = prefix
    ? `run npm install -g --prefix ${windows ? `"${prefix}"` : quoteCliArg(prefix)} ${installSpec} --allow-scripts=openclaw from an account that can write the package`
    : `install ${installSpec} with ${manager ?? "the package manager that owns the package"} from the account that installed it`;
  const command = (name: string) => formatRecoveryCommand(`openclaw ${name}`, env);
  return `Stop the Gateway and ${install}. Then, as this account, run ${command("doctor --fix")} and start the Gateway again the way you usually do. If OpenClaw installed its service, use ${command("gateway install --force")}`;
}

async function resolveRootOwnedPath(candidate: string): Promise<string | undefined> {
  if (!path.isAbsolute(candidate)) {
    return undefined;
  }
  const resolved = await fs.realpath(candidate).catch(() => undefined);
  if (!resolved || !path.isAbsolute(resolved)) {
    return undefined;
  }
  for (let current = resolved; ; current = path.dirname(current)) {
    const stat = await fs.stat(current).catch(() => undefined);
    if (
      !stat ||
      stat.uid !== 0 ||
      (stat.mode & 0o022) !== 0 ||
      (current === resolved ? !stat.isFile() : !stat.isDirectory())
    ) {
      return undefined;
    }
    const parent = path.dirname(current);
    if (parent === current) {
      break;
    }
  }
  return resolved;
}

export async function unwritablePackageAdvice(
  env: NodeJS.ProcessEnv,
  root: string,
  spec: string | undefined,
  restart = true,
) {
  const version = spec?.match(/^openclaw@([\w.-]+)$/u)?.[1];
  if (!version) {
    return "Get write access to it for this account, then retry the same update.";
  }
  const systemService = await systemServiceUpdateAdvice(env, root, version, restart);
  if (systemService) {
    return systemService;
  }
  const manager = await detectGlobalInstallManagerForRoot(
    runCommandWithTimeout,
    root,
    INSPECTION_TIMEOUT_MS,
  ).catch(ignoreNonCleanupCommandError);
  const recovery = formatManualPackageRecovery(env, root, spec, manager);
  return `${recovery}. Details: ${MANUAL_UPDATE_DOCS}`;
}

async function findSystemServiceAccountMismatch(params: {
  env: NodeJS.ProcessEnv;
  root: string;
  onOwnCommand?: (command: GatewayServiceCommandConfig | null, unitName: string) => void;
  onUnverifiedCommand?: (
    command: GatewayServiceCommandConfig,
    unitName: string,
    serviceUser: string,
  ) => void;
}): Promise<SystemdServiceAccountMismatch | undefined> {
  if (process.platform !== "linux") {
    return undefined;
  }
  const skipped: SystemdServiceAccountMismatch[] = [];
  const candidates: SystemdServiceAccountMismatch[] = [];
  try {
    const target = await findInstalledSystemdGatewayScope(params.env, {
      timeoutMs: INSPECTION_TIMEOUT_MS,
      onAccountMismatch: (mismatch) => skipped.push(mismatch),
    });
    if (target?.scope === "system") {
      const command = await readSystemdServiceExecStart(params.env, {
        systemdReadTarget: target,
        requireEffective: true,
        timeoutMs: INSPECTION_TIMEOUT_MS,
      });
      params.onOwnCommand?.(command, target.unitName);
    } else if (!target) {
      candidates.push(...skipped);
    }
  } catch (error) {
    if (hasCommandProcessCleanupError(error)) {
      throw error;
    }
    const mismatch = findSystemdServiceAccountMismatch(error);
    if (mismatch) {
      candidates.push(mismatch);
    }
  }
  for (const mismatch of candidates) {
    const runsThisInstallation = await gatewayServiceCommandMatchesRoot(params.root, {
      programArguments: mismatch.programArguments,
      workingDirectory: mismatch.workingDirectory,
    });
    if (
      runsThisInstallation === true ||
      (runsThisInstallation === null &&
        !skipped.includes(mismatch) &&
        process.geteuid?.() === 0 &&
        mismatch.serviceUser !== "" &&
        mismatch.serviceUser !== "root" &&
        mismatch.serviceUser !== "0")
    ) {
      return mismatch;
    }
    params.onUnverifiedCommand?.(
      {
        programArguments: mismatch.programArguments,
        workingDirectory: mismatch.workingDirectory,
      },
      mismatch.unitName,
      mismatch.serviceUser,
    );
  }
  return undefined;
}
