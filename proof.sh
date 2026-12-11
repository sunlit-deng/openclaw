#!/usr/bin/env bash
set -euo pipefail

side="${PROOF_SIDE:?PROOF_SIDE must be base or candidate}"
case "$side" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

repo="$(git rev-parse --show-toplevel)"
proof_test="$repo/src/agents/tools/issue-218168-boundary-proof.test.ts"
if [[ -e "$proof_test" ]]; then
  echo "proof test path already exists" >&2
  exit 2
fi
trap 'rm -f "$proof_test"' EXIT

cat > "$proof_test" <<'TEST'
import { afterEach, describe, expect, it } from "vitest";
import {
  claimAgentRunContext,
  clearAgentRunContext,
  releaseAgentRunContext,
} from "../../infra/agent-run-registry.js";
import type { AgentRunContext } from "../../infra/agent-run-registry.types.js";
import { createCronTool } from "./cron-tool.js";
import { callGatewayMock, installCronToolTestFixture } from "./cron-tool.test-support.js";

const runId = "issue-218168-proof-run";
const jobId = "issue-218168-proof-job";
const sessionKey = "agent:main:cron:issue-218168-proof-job";
type Invocation = NonNullable<AgentRunContext["cronRunsByJobId"]> extends Map<string, infer T> ? T : never;
let ownedClaim: string | undefined;

describe("issue 218168 production boundary", () => {
  installCronToolTestFixture();
  afterEach(() => {
    releaseAgentRunContext(runId, ownedClaim);
    clearAgentRunContext(runId);
    ownedClaim = undefined;
  });

  it("explains a blocked plan, accepts next_check, and keeps add blocked", async () => {
    const side = process.env.PROOF_SIDE;
    expect(["base", "candidate"]).toContain(side);
    const invocation: Invocation = { nextCheckEnabled: true, assertCurrent: () => {} };
    ownedClaim = claimAgentRunContext(
      runId,
      { sessionKey, cronRunsByJobId: new Map([[jobId, invocation]]) },
      { trackOwner: true, ownsContext: true },
    );
    const tool = createCronTool({
      runId,
      selfRemoveOnlyJobId: jobId,
      agentSessionKey: sessionKey,
    });

    let refusal: string | undefined;
    try {
      await tool.execute("blocked-plan", { action: "plan", names: ["recheck-later"] });
    } catch (error) {
      refusal = error instanceof Error ? error.message : String(error);
    }
    expect(refusal).toBeDefined();
    if (side === "base") {
      expect(refusal).toBe("Automations tool is restricted to the current automation.");
    } else {
      expect(refusal).toContain("next_check (check again later, e.g. in 8m)");
      expect(refusal).toContain("get, remove, and runs only work on this automation.");
    }

    await expect(tool.execute("retry", { action: "next_check", in: "8m" })).resolves.toMatchObject({
      details: { ok: true, delayMs: 480_000 },
    });
    expect(invocation.nextCheckMs).toBe(480_000);

    let negativeControl: string | undefined;
    try {
      await tool.execute("blocked-add", { action: "add" });
    } catch (error) {
      negativeControl = error instanceof Error ? error.message : String(error);
    }
    expect(negativeControl).toBe(refusal);
    expect(callGatewayMock).not.toHaveBeenCalled();
    console.log(JSON.stringify({
      side,
      blockedAction: "plan",
      refusal,
      permittedAction: "next_check in 8m",
      recordedDelayMs: invocation.nextCheckMs,
      negativeControl: "add remains blocked",
    }));
  });

  it("omits next_check for an active unpaced recurring invocation", async () => {
    const side = process.env.PROOF_SIDE;
    expect(["base", "candidate"]).toContain(side);
    const invocation: Invocation = { nextCheckEnabled: false, assertCurrent: () => {} };
    ownedClaim = claimAgentRunContext(
      runId,
      { sessionKey, cronRunsByJobId: new Map([[jobId, invocation]]) },
      { trackOwner: true, ownsContext: true },
    );
    const tool = createCronTool({ runId, selfRemoveOnlyJobId: jobId, agentSessionKey: sessionKey });
    const refusal = await tool.execute("unpaced-plan", { action: "plan", names: ["later"] }).then(
      () => { throw new Error("plan unexpectedly succeeded"); },
      (error: unknown) => { if (!(error instanceof Error)) { throw error; } return error.message; },
    );
    const bare = "Automations tool is restricted to the current automation.";
    if (side === "base") {
      expect(refusal).toBe(bare);
    } else {
      expect(refusal).toBe(
        bare + " Allowed here: status, list, scratch_get, scratch_set, record_result;" +
          " get, remove, and runs only work on this automation.",
      );
    }
    expect(refusal).not.toContain("next_check");
    await expect(tool.execute("unpaced-retry", { action: "next_check", in: "5m" }))
      .rejects.toThrow("next_check requires pacing or a one-shot session continuation");
    expect(invocation.nextCheckMs).toBeUndefined();
    expect(callGatewayMock).not.toHaveBeenCalled();
    console.log(JSON.stringify({ side, invocation: "unpaced recurring", refusal, nextCheckRejected: true }));
  });
});
TEST

pnpm test "$proof_test" --maxWorkers=1
