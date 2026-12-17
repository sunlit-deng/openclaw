#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

proof_test="src/config/sessions/issue-225773-proof.test.ts"
if [[ -e "$proof_test" ]]; then
  echo "refusing to overwrite $proof_test" >&2
  exit 2
fi
trap 'rm -f "$proof_test"' EXIT

cat > "$proof_test" <<'TEST'
import { rmSync } from "node:fs";
import path from "node:path";
import { expect, it } from "vitest";
import { withDoctorSqliteMaintenanceLock } from "../../commands/doctor-sqlite-maintenance-lock.js";
import { createOpenClawDatabaseMaintenanceScope } from "../../state/openclaw-state-db-async-lifecycle.js";
import { withPluginRuntimeRegistryScope } from "../../plugins/runtime/gateway-request-scope.js";
import { runSessionsCleanup } from "./cleanup-service.js";
import { resolveSessionArtifactCanonicalPathsForEntry } from "./disk-budget.js";
import { withNativeBindingFixture } from "./session-native-binding.test-support.js";

async function withOfflineSchemaMaintenance<T>(
  env: NodeJS.ProcessEnv,
  protectedPath: string,
  run: () => Promise<T>,
): Promise<T> {
  return await withDoctorSqliteMaintenanceLock({
    env,
    operation: "issue 225773 cleanup proof",
    protectedPaths: [protectedPath],
    run: async (authority) => {
      const maintenance = createOpenClawDatabaseMaintenanceScope({
        schemaMaintenance: true,
        assertOwnerCurrent: authority.assertCurrent,
      });
      try {
        return await maintenance.run(run);
      } finally {
        await maintenance.close();
      }
    },
  });
}

function cleanupMissingCodexSession(fixture: Parameters<Parameters<typeof withNativeBindingFixture>[1]>[0]) {
  const entry = fixture.readEntry();
  if (!entry) throw new Error("Codex cleanup fixture omitted its session entry");
  const [transcriptPath] = resolveSessionArtifactCanonicalPathsForEntry({
    sessionsDir: path.dirname(fixture.scope.storePath),
    entry,
  });
  if (!transcriptPath) throw new Error("Codex cleanup fixture omitted its transcript path");
  rmSync(transcriptPath, { force: true });
  const target = { agentId: fixture.scope.agentId, storePath: fixture.scope.storePath };
  const cfg = {
    agents: {
      defaults: { workspace: path.dirname(fixture.scope.storePath) },
      entries: { main: { workspace: path.dirname(fixture.scope.storePath) } },
    },
    session: {
      maintenance: {
        mode: "enforce" as const,
        pruneAfter: "30d",
        preserveRecent: false,
        maxDiskBytes: false,
      },
    },
  };
  return withOfflineSchemaMaintenance(fixture.scope.env, fixture.scope.storePath, () =>
    withPluginRuntimeRegistryScope(fixture.registry, () =>
      runSessionsCleanup({
        cfg,
        opts: {
          agent: fixture.scope.agentId,
          store: fixture.scope.storePath,
          enforce: true,
          fixMissing: true,
        },
        targets: [target],
        reclamationMode: "in-process",
      }),
    ),
  );
}

function errorText(value: unknown): string {
  const pending = [value];
  const seen = new Set<unknown>();
  const messages: string[] = [];
  while (pending.length > 0) {
    const current = pending.pop();
    if (!(current instanceof Error) || seen.has(current)) continue;
    seen.add(current);
    messages.push(current.message);
    if (current.cause) pending.push(current.cause);
    if (current instanceof AggregateError) pending.push(...current.errors);
  }
  return messages.join("\n");
}

it("settles a Codex-bound missing session during offline cleanup", async () => {
  const side = process.env.PROOF_SIDE;
  expect(["base", "candidate"]).toContain(side);
  await withNativeBindingFixture("codex", async (fixture) => {
    const before = [fixture.readEntry(), fixture.readBinding()];
    if (side === "base") {
      let failure: unknown;
      try {
        await cleanupMissingCodexSession(fixture);
      } catch (error) {
        failure = error;
      }
      expect(errorText(failure)).toContain(
        "Native session binding deletion must commit through its worker participant",
      );
      expect([fixture.readEntry(), fixture.readBinding()]).toEqual(before);
      return;
    }
    const result = await cleanupMissingCodexSession(fixture);
    expect(result.appliedSummaries[0]).toMatchObject({ missing: 1, afterCount: 0 });
    expect([fixture.readEntry(), fixture.readBinding()]).toEqual([undefined, undefined]);
  });
});
TEST

pnpm test "$proof_test" --maxWorkers=1
