#!/usr/bin/env bash
set -euo pipefail

if [[ "$PROOF_SIDE" != base && "$PROOF_SIDE" != candidate ]]; then
  echo "PROOF_SIDE must be base or candidate" >&2
  exit 2
fi

spec=ui/src/e2e/event-candidate-223845-proof.e2e.test.ts
trap 'rm -f "$spec"' EXIT
cat > "$spec" <<'TS'
import { expect, it } from "vitest";
import { createControlUiSessionRow as sessionRow } from "../test-helpers/control-ui-session-fixtures.ts";
import { createControlUiE2eContextOptions } from "./control-ui-e2e-suite.test-support.ts";
import * as support from "./session-management.test-support.ts";

const suite = support.createSessionManagementE2eSuite();

suite.define(() => {
  it("shows and applies the archived selection action", async () => {
    await suite.withPage(createControlUiE2eContextOptions(), async ({ page }) => {
      const main = sessionRow("agent:main:main", "Main", 1_800_000_000_000);
      const archived = sessionRow("agent:main:archived", "Archived target", 1_799_999_000_000, {
        archived: true,
      });
      const gateway = await support.installMockGateway(page, {
        sessionArchiveFiltering: true,
        sessionKey: main.key,
        methodResponses: {
          "sessions.list": support.sessionsListResponse([main, archived]),
        },
      });

      await page.goto(suite.server.baseUrl + "sessions?status=archived");
      const archivedRow = page.locator(".session-row").filter({ hasText: "Archived target" });
      await archivedRow.waitFor({ state: "visible", timeout: 10_000 });
      await page.getByRole("button", { name: "Select", exact: true }).click();
      await archivedRow.locator('input[type="checkbox"]').check();

      if (process.env.PROOF_SIDE === "base") {
        expect(await page.locator(".sessions-selection__archive").count()).toBe(1);
        expect(await page.locator(".sessions-selection__restore").count()).toBe(0);
        await expect(gateway.getRequests("sessions.patchMany")).resolves.toEqual([]);
        console.log("PROOF base: archived selection shows Archive and no Restore");
        await page.keyboard.press("Escape");
      } else {
        expect(process.env.PROOF_SIDE).toBe("candidate");
        const restore = page.getByRole("button", { name: "Restore", exact: true });
        await restore.waitFor({ state: "visible", timeout: 10_000 });
        expect(await page.locator(".sessions-selection__archive").count()).toBe(0);
        await restore.click();
        const request = await gateway.waitForRequest("sessions.patchMany");
        expect(support.requireRecord(request.params)).toMatchObject({
          patch: { archived: false },
          targets: [
            {
              key: archived.key,
              agentId: "main",
              expectedSessionId: archived.sessionId,
            },
          ],
        });
        await archivedRow.waitFor({ state: "detached", timeout: 10_000 });
        expect(await gateway.getRequests("sessions.patchMany")).toHaveLength(1);
        console.log("PROOF candidate: Restore sends guarded patchMany archived=false and removes the row");
      }

      await page.getByRole("button", { name: "Active", exact: true }).click();
      const activeRow = page.locator(".session-row").filter({ hasText: "Main" });
      await activeRow.waitFor({ state: "visible", timeout: 10_000 });
      await page.getByRole("button", { name: "Select", exact: true }).click();
      await activeRow.locator('input[type="checkbox"]').check();
      expect(await page.locator(".sessions-selection__archive").count()).toBe(1);
      expect(await page.locator(".sessions-selection__restore").count()).toBe(0);
      console.log("PROOF " + process.env.PROOF_SIDE + ": active selection retains Archive");
    });
  });
});
TS

node scripts/run-vitest.mjs run --config test/vitest/vitest.ui-e2e.config.ts --configLoader runner --maxWorkers 1 "$spec"
