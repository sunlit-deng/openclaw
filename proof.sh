#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base)
    expected_error_visible=true
    expected_text_count=2
    ;;
  candidate)
    expected_error_visible=false
    expected_text_count=1
    ;;
  *)
    echo "PROOF_SIDE must be base or candidate" >&2
    exit 2
    ;;
esac

proof_test="ui/src/pages/cron/view-run-history.event-proof.browser.test.ts"
if [[ -e "$proof_test" ]]; then
  echo "Refusing to overwrite $proof_test" >&2
  exit 2
fi
trap 'rm -f "$proof_test"' EXIT

cat > "$proof_test" <<EOF
import { afterEach, describe, expect, it } from "vitest";
import { createCronViewJob, createCronViewRun, renderCronView } from "./view.test-support.ts";
import "../../styles/base.css";
import "../../styles/settings.css";
import "../../styles/cron.css";

afterEach(() => document.body.replaceChildren());

async function nextFrame() {
  await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()));
}

describe("issue 220000 Control UI proof", () => {
  it("deduplicates matching text and preserves distinct and standalone diagnostics", async () => {
    const repeatedMessage = "The report source is unavailable.";
    const container = await renderCronView({
      activityOpen: true,
      detailTab: "history",
      editingJob: createCronViewJob("job-1", { state: {} }),
      runs: [
        createCronViewRun({
          ts: 4,
          status: "error",
          completionStatus: "failed",
          summary: repeatedMessage,
          error: repeatedMessage,
        }),
        createCronViewRun({
          ts: 3,
          status: "error",
          completionStatus: "failed",
          summary: "The report is incomplete.",
          error: "One source could not be read.",
        }),
        createCronViewRun({
          ts: 2,
          status: "error",
          completionStatus: "failed",
          error: "The automation failed before producing a summary.",
        }),
        createCronViewRun({
          ts: 1,
          summary: "Report ready",
          deliveryStatus: "not-delivered",
          deliveryError: "Destination unavailable",
        }),
      ],
    });
    const cards = [...container.querySelectorAll(".cron-run-entry")];
    expect(cards).toHaveLength(4);
    const matching = cards.find(
      (card) =>
        card.querySelector(".cron-run-entry__summary")?.textContent?.trim() === repeatedMessage,
    );
    const distinct = cards.find(
      (card) =>
        card
          .querySelector(".cron-run-entry__summary")
          ?.textContent?.includes("The report is incomplete."),
    );
    const standalone = cards.find(
      (card) =>
        card
          .querySelector(".cron-run-entry__error")
          ?.textContent?.includes("The automation failed before producing a summary."),
    );
    const delivery = cards.find(
      (card) =>
        card
          .querySelector(".cron-run-entry__delivery-error")
          ?.textContent?.includes("Destination unavailable"),
    );
    expect(matching).toBeDefined();
    expect(distinct).toBeDefined();
    expect(standalone).toBeDefined();
    expect(delivery).toBeDefined();

    expect(matching?.textContent?.split(repeatedMessage)).toHaveLength($expected_text_count + 1);
    expect(Boolean(matching?.querySelector(".cron-run-entry__error"))).toBe($expected_error_visible);
    expect(distinct?.querySelector(".cron-run-entry__error")?.textContent).toContain(
      "One source could not be read.",
    );
    expect(standalone?.querySelector(".cron-run-entry__error")?.textContent).toContain(
      "The automation failed before producing a summary.",
    );
    expect(delivery?.querySelector(".cron-run-entry__delivery-error")?.textContent).toContain(
      "Destination unavailable",
    );

    matching?.querySelector<HTMLButtonElement>(".cron-run-entry__header")?.click();
    await nextFrame();
    expect(matching?.querySelector(".cron-run-entry__summary")?.textContent?.trim()).toBe(
      repeatedMessage,
    );
    expect(Boolean(matching?.querySelector(".cron-run-entry__error"))).toBe($expected_error_visible);
  });
});
EOF

printf 'proof-side=%s expected-identical-text-count=%s\n' "$PROOF_SIDE" "$expected_text_count"
pnpm --dir ui test -- --project browser src/pages/cron/view-run-history.event-proof.browser.test.ts
