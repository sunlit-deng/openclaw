#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *)
    echo "PROOF_SIDE must be base or candidate" >&2
    exit 2
    ;;
esac

spec="ui/src/e2e/public-chat-reader-work-group-proof.e2e.test.ts"
if [[ -e "$spec" ]]; then
  echo "proof test path already exists: $spec" >&2
  exit 2
fi
trap 'rm -f "$spec"' EXIT

cat > "$spec" <<'VITEST'
import { expect, it } from "vitest";
import { controlUiSessionUrl, installMockGateway } from "../test-helpers/control-ui-e2e.ts";
import { createControlUiE2eSuite } from "./control-ui-e2e-suite.test-support.ts";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") {
  throw new Error("PROOF_SIDE must be base or candidate");
}

const suite = createControlUiE2eSuite({ name: "Reader-expanded work-group reload proof" });
const sessionKey = "agent:main:dashboard:reader-work-group-proof";
const targetRunId = "target-reader-run";
const now = Date.UTC(2026, 11, 28, 5, 0, 0);

function workMessages(runId: string, label: string, includeFinal: boolean, timestampBase: number) {
  const toolCallId = `${runId}-call`;
  const messages: Record<string, unknown>[] = [
    {
      role: "assistant",
      provider: "openai",
      model: "gpt-4.1",
      stopReason: "toolUse",
      timestamp: timestampBase,
      content: [
        { type: "text", text: `Checking the ${label} key.` },
        { type: "toolCall", id: toolCallId, name: "exec", arguments: { command: "true" } },
      ],
      __openclaw: { id: `${runId}-tool`, runId },
    },
    {
      role: "toolResult",
      toolCallId,
      toolName: "exec",
      isError: false,
      timestamp: timestampBase + 1,
      content: [{ type: "text", text: `Completed ${label}: ${"x".repeat(700)}` }],
      __openclaw: { id: `${runId}-result`, runId },
    },
  ];
  if (includeFinal) {
    messages.push({
      role: "assistant",
      provider: "openai",
      model: "gpt-4.1",
      stopReason: "stop",
      timestamp: timestampBase + 2,
      content: [{ type: "text", text: `The ${label} key is ready.` }],
      __openclaw: { id: `${runId}-final`, runId },
    });
  }
  return messages;
}

function flushRowPersistence(page: import("playwright").Page) {
  return page.evaluate(
    () =>
      new Promise<void>((resolve) => {
        requestAnimationFrame(() => {
          if (typeof requestIdleCallback === "function") {
            requestIdleCallback(() => resolve());
          } else {
            setTimeout(resolve, 0);
          }
        });
      }),
  );
}

suite.define(() => {
  it("compares the transient reader-expanded dashboard row across reload", async () => {
    await suite.withPage(
      { viewport: { width: 1280, height: 900 }, serviceWorkers: "block" },
      async ({ page }) => {
        const session = {
          key: sessionKey,
          sessionId: "reader-work-group-proof",
          kind: "direct",
          status: "running",
          hasActiveRun: true,
          activeRunIds: [targetRunId],
          updatedAt: now,
        };
        const filler = Array.from({ length: 14 }, (_, index) => [
          {
            role: "user",
            timestamp: now + 10 + index * 2,
            content: [{ type: "text", text: `Earlier question ${index + 1}.` }],
          },
          {
            role: "assistant",
            provider: "openai",
            model: "gpt-4.1",
            stopReason: "stop",
            timestamp: now + 11 + index * 2,
            content: [{ type: "text", text: `Earlier answer ${index + 1}: ${"detail ".repeat(24)}` }],
          },
        ]).flat();
        const startedMessages = [
          { role: "user", timestamp: now - 10, content: [{ type: "text", text: "Inspect the blue key." }] },
          ...workMessages("control-reader-run", "blue", true, now),
          ...filler,
          { role: "user", timestamp: now + 50, content: [{ type: "text", text: "Inspect the green key." }] },
          ...workMessages(targetRunId, "green", false, now + 60),
        ];
        const started = {
          messages: startedMessages,
          sessionId: session.sessionId,
          sessionInfo: session,
        };
        const gateway = await installMockGateway(page, {
          sessionKey,
          historyMessages: startedMessages,
          sessions: [session],
          subscriptionInitialHistory: false,
          methodResponses: { "chat.startup": started, "chat.history": started },
        });
        await page.goto(controlUiSessionUrl(suite.server.baseUrl, sessionKey));
        const thread = page.locator(".chat-pane-cache__pane--active .chat-thread");
        await thread.getByText("Earlier answer 14:", { exact: false }).waitFor();
        await thread.getByRole("button", { name: "Stop", exact: true }).waitFor();
        await expect.poll(() => thread.evaluate((element) => element.scrollHeight > element.clientHeight)).toBe(true);

        const controlReply = thread.getByText("The blue key is ready.", { exact: true });
        await controlReply.scrollIntoViewIfNeeded();
        const controlRow = thread.locator(".chat-virtual-row").filter({ has: controlReply });
        await expect.poll(() => controlRow.locator(".chat-work-group").count()).toBe(1);
        await expect
          .poll(() => controlRow.locator(".chat-work-group").evaluate((element) => element.classList.contains("is-open")))
          .toBe(false);
        await flushRowPersistence(page);

        await thread.evaluate((element) => {
          element.scrollTop = 0;
        });
        await expect
          .poll(() => thread.evaluate((element) => element.scrollHeight - element.clientHeight - element.scrollTop))
          .toBeGreaterThan(200);

        const finishedSession = {
          ...session,
          status: "done",
          hasActiveRun: false,
          activeRunIds: [],
          lastRunId: targetRunId,
        };
        const finished = {
          messages: [
            ...startedMessages.slice(0, -2),
            ...workMessages(targetRunId, "green", true, now + 60),
          ],
          sessionId: session.sessionId,
          sessionInfo: finishedSession,
        };
        await gateway.setMethodResponse("chat.startup", finished);
        await gateway.setMethodResponse("chat.history", finished);
        await gateway.emitGatewayEvent("chat", {
          sessionKey,
          runId: targetRunId,
          seq: 2,
          state: "final",
        });

        await thread.evaluate((element) => {
          element.scrollTop = element.scrollHeight;
        });
        const targetReply = thread.getByText("The green key is ready.", { exact: true });
        await targetReply.waitFor();
        const targetRow = thread.locator(".chat-virtual-row").filter({ has: targetReply });
        await expect.poll(() => targetRow.locator(".chat-work-group").count()).toBe(1);
        await expect
          .poll(() => targetRow.locator(".chat-work-group").evaluate((element) => element.classList.contains("is-open")))
          .toBe(true);
        await flushRowPersistence(page);
        const expandedHeight = await targetRow.evaluate((element) => element.getBoundingClientRect().height);

        await page.reload();
        await thread.getByText("The green key is ready.", { exact: true }).waitFor();
        await thread.evaluate((element) => {
          element.scrollTop = element.scrollHeight;
        });
        const reloadedTargetReply = thread.getByText("The green key is ready.", { exact: true });
        const reloadedTargetRow = thread.locator(".chat-virtual-row").filter({ has: reloadedTargetReply });
        await expect.poll(() => reloadedTargetRow.locator(".chat-work-group").count()).toBe(1);
        await expect
          .poll(() =>
            reloadedTargetRow
              .locator(".chat-work-group")
              .evaluate((element) => element.classList.contains("is-open")),
          )
          .toBe(false);
        await flushRowPersistence(page);
        const reloadedHeight = await reloadedTargetRow.evaluate((element) => element.getBoundingClientRect().height);

        await controlReply.scrollIntoViewIfNeeded();
        const reloadedControlRow = thread.locator(".chat-virtual-row").filter({ has: controlReply });
        const controlHeight = await reloadedControlRow.evaluate((element) => element.getBoundingClientRect().height);
        const gap = reloadedHeight - controlHeight;
        console.log(JSON.stringify({ side, expandedHeight, reloadedHeight, controlHeight, gap }));

        expect(expandedHeight).toBeGreaterThan(controlHeight + 200);
        if (side === "base") {
          expect(gap, "base should reproduce the persisted blank gap").toBeGreaterThan(200);
        } else {
          expect(gap, "candidate should restore the collapsed row height").toBeLessThan(100);
        }
      },
    );
  });
});
VITEST

node scripts/run-vitest.mjs run --config test/vitest/vitest.ui-e2e.config.ts "$spec" --maxWorkers=1
