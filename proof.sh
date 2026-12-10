#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

test_file="$(mktemp src/agents/harness/codex-scribe-proof-XXXXXX.test.ts)"
trap 'rm -f "$test_file"' EXIT
cat > "$test_file" <<'TEST'
import { expect, it, vi } from "vitest";
import * as agentTools from "../agent-tools.async.js";
import {
  createOperationalRunInstanceRef,
  prepareAgentRunAdmission,
} from "../admitted-run-context.js";
import { createAgentHarnessHostCapabilities } from "./host-capability.js";

it("observes Codex scribe listing and gates checkpoint publication", async () => {
  const side = process.env.PROOF_SIDE;
  const runId = `codex-scribe-proof-${side}`;
  const admission = prepareAgentRunAdmission({
    cfg: {},
    facts: {
      runId,
      agentId: "main",
      ingress: { kind: "system", boundary: "codex-scribe-proof", state: "present" },
    },
    operationalRunInstance: createOperationalRunInstanceRef(runId),
  });
  const admittedRunContext = await admission.admit("plugin-harness", `harness-${runId}`);
  const originalObserver = vi.fn();
  const attempt = {
    agentId: "main",
    sessionId: "scribe-proof-session",
    sessionKey: "agent:main:scribe",
    runId,
    prompt: "- Conversations: active only, from any time.\nUse knowledge_plan_conversations.",
    toolBindings: { knowledge_scribe: "conversations" },
    onAgentToolResult: originalObserver,
    admittedRunContext,
  };
  const host = createAgentHarnessHostCapabilities({ attempt, pluginId: "codex" });
  using construct = vi
    .spyOn(agentTools, "createOpenClawCodingToolsInternalAsync")
    .mockResolvedValue([]);
  try {
    await host.capabilities.createToolSurfaceAsync!({});
    const options = construct.mock.calls[0]?.[0];
    expect(options).toBeDefined();
    expect(options).not.toHaveProperty("completionCheck");
    const bindings = options?.toolBindings as Record<string, unknown> | undefined;

    if (side === "base") {
      expect(bindings?.knowledge_finish_conversation).toBeUndefined();
      expect(attempt.onAgentToolResult).toBe(originalObserver);
      console.log("base: Codex host has no scoped scribe listing or publication bindings");
      return;
    }

    expect(bindings?.knowledge_scribe).toBe("conversations");
    expect(typeof bindings?.knowledge_conversation_history_after).toBe("function");
    expect(typeof bindings?.knowledge_plan_conversations).toBe("function");
    expect(typeof bindings?.knowledge_finish_conversation).toBe("function");
    expect(attempt.onAgentToolResult).not.toBe(originalObserver);

    const observe = attempt.onAgentToolResult as (event: {
      toolName: string;
      result: unknown;
      isError: boolean;
    }) => void;
    const sourceKey = "agent:main:source";
    const listedAt = 1_800_000_000_100;
    const through = 1_800_000_000_000;
    observe({
      toolName: "sessions_list",
      result: { details: { sessions: [{ key: sourceKey, updatedAt: listedAt }] } },
      isError: false,
    });
    const isListedAt = bindings.knowledge_plan_conversations as (
      key: string,
      updatedAt: number,
    ) => boolean;
    expect(isListedAt(sourceKey, listedAt)).toBe(true);
    expect(isListedAt(sourceKey, listedAt + 1)).toBe(false);

    observe({
      toolName: "knowledge_plan_conversations",
      result: { details: { pending: [sourceKey], covered: [] } },
      isError: false,
    });
    observe({
      toolName: "sessions_history",
      result: {
        details: {
          sessionKey: sourceKey,
          offset: 0,
          hasMore: false,
          messages: [{ timestamp: through }],
        },
      },
      isError: false,
    });
    const publicationWindow = bindings.knowledge_finish_conversation as (
      key: string,
      through: number,
    ) => number | "covered" | undefined;
    expect(publicationWindow(sourceKey, through)).toBe(listedAt);
    observe({
      toolName: "sessions_history",
      result: {
        details: {
          sessionKey: sourceKey,
          offset: 0,
          hasMore: false,
          contentTruncated: true,
          messages: [{ timestamp: through }],
        },
      },
      isError: false,
    });
    expect(() => publicationWindow(sourceKey, through)).toThrow(
      "No complete read of this planned source matches the proposed checkpoint",
    );
    expect(originalObserver).toHaveBeenCalledTimes(4);
    console.log(
      "candidate: same listing returns its trusted timestamp; newer activity and incomplete history cannot publish",
    );
  } finally {
    host.close();
    admission.close();
  }
  expect(attempt.onAgentToolResult).toBe(originalObserver);
});
TEST

pnpm test "$test_file" --maxWorkers=1
