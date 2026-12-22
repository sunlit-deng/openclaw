#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

proof_test="ui/src/e2e/event-230066-proof.e2e.test.ts"
if [[ -e "$proof_test" ]]; then
  echo "Refusing to overwrite $proof_test" >&2
  exit 2
fi
trap 'rm -f "$proof_test"' EXIT

cat > "$proof_test" <<'TEST'
import { expect, it } from "vitest";
import type { Page } from "playwright";
import { sourceConfigSnapshot } from "../lib/config/config-snapshot.test-support.ts";
import { defaultControlUiFeatureMethods, installMockGateway } from "../test-helpers/control-ui-e2e.ts";
import { createControlUiE2eSuite } from "./control-ui-e2e-suite.test-support.ts";
import { emptyUsage } from "./model-catalog-fixtures.test-support.ts";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") {
  throw new Error("PROOF_SIDE must be base or candidate");
}

const suite = createControlUiE2eSuite({ name: `Issue 230066 Ollama pull guidance (${side})` });

async function openPullCard(page: Page, pullReply: Record<string, unknown>) {
  await installMockGateway(page, {
    models: [],
    featureMethods: [...defaultControlUiFeatureMethods, "ollama.pull.start", "ollama.pull.cancel"],
    methodResponses: {
      "config.get": sourceConfigSnapshot({}, "event-230066-proof"),
      "models.list": { models: [], pendingProviders: [], providerOutcomes: [] },
      "models.authStatus": { ts: 1, providers: [] },
      ...emptyUsage(Date.now()),
      "ollama.pull.start": pullReply,
    },
  });
  await page.goto(`${suite.server.baseUrl}settings/model-providers`);
  return page
    .locator("section.settings-section")
    .filter({ has: page.getByRole("heading", { name: "Pull a model", exact: true }) });
}

suite.define(() => {
  it(`${side}: successful Ollama pull shows the expected next step`, async () => {
    await suite.withPage(
      { viewport: { width: 1280, height: 900 }, locale: "en-US", serviceWorkers: "block" },
      async ({ page }) => {
        const card = await openPullCard(page, { outcome: "succeeded" });
        await card.getByRole("textbox", { name: "Model" }).fill("qwen3:1.7b");
        await card.getByRole("radio").nth(1).check();
        await card.getByRole("button", { name: "Pull", exact: true }).click();

        await card.getByRole("status").filter({ hasText: "qwen3:1.7b was pulled to Ollama" }).waitFor();
        expect(
          await card
            .getByText(
              "qwen3:1.7b was pulled to Ollama. The model lists on this page are refreshed.",
              { exact: true },
            )
            .count(),
        ).toBe(1);
        expect(await card.getByText("Find local models → Ollama", { exact: true }).count()).toBe(
          side === "candidate" ? 1 : 0,
        );
      },
    );
  });

  it(`${side}: a failed Ollama pull stays an error without success guidance`, async () => {
    await suite.withPage(
      { viewport: { width: 1280, height: 900 }, locale: "en-US", serviceWorkers: "block" },
      async ({ page }) => {
        const card = await openPullCard(page, { outcome: "failed", message: "server offline" });
        await card.getByRole("textbox", { name: "Model" }).fill("qwen3:1.7b");
        await card.getByRole("radio").nth(1).check();
        await card.getByRole("button", { name: "Pull", exact: true }).click();

        const failure = card.getByRole("alert").filter({ hasText: "server offline" });
        await failure.waitFor();
        expect(await failure.count()).toBe(1);
        expect(await card.getByText("Find local models → Ollama", { exact: true }).count()).toBe(0);
      },
    );
  });
});
TEST

PROOF_SIDE="$PROOF_SIDE" node scripts/run-vitest.mjs run \
  --config test/vitest/vitest.ui-e2e.config.ts \
  --configLoader runner \
  "$proof_test" \
  --reporter=verbose
