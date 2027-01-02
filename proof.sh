#!/usr/bin/env bash
set -euo pipefail

if [[ "${PROOF_SIDE:-}" != "base" && "${PROOF_SIDE:-}" != "candidate" ]]; then
  echo "Unknown public proof side" >&2
  exit 2
fi

if [[ "$PROOF_SIDE" == "base" ]]; then
  head="$(node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync("/inputs.json", "utf8")).head)')"
  git fetch -q --no-tags --depth=1 --filter=blob:none \
    https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$head"
  for file in \
    ui/src/e2e/chat-flow.test-support.ts \
    ui/src/e2e/chat-stream-runtime-budgets.e2e.test.ts; do
    mkdir -p "$(dirname "$file")"
    git show "FETCH_HEAD:$file" > "$file"
  done
fi

if ! pnpm exec playwright install webkit > /tmp/openclaw-webkit-install.log 2>&1; then
  tail -n 20 /tmp/openclaw-webkit-install.log >&2
  exit 1
fi

run_filter_browser_tests() {
  pnpm --dir ui test src/components/app-sidebar-session-filter.browser.test.ts --maxWorkers=1
  OPENCLAW_UI_WEBKIT=1 pnpm --dir ui test --project=webkit \
    src/components/app-sidebar-session-filter.browser.test.ts --maxWorkers=1
}

run_sidebar_e2e() {
  node scripts/run-vitest.mjs run \
    --config test/vitest/vitest.ui-e2e.config.ts \
    --configLoader runner \
    ui/src/e2e/sidebar-choice-pages.e2e.test.ts \
    --maxWorkers=1
}

perf_log="/tmp/openclaw-style-invalidation-$PROOF_SIDE.log"
perf_command=(
  node scripts/run-vitest.mjs run
  --config test/vitest/vitest.ui-e2e.config.ts
  --configLoader runner
  ui/src/e2e/chat-stream-runtime-budgets.e2e.test.ts
  --testNamePattern "streams a long reply without restyling the whole message after chat menus warm up"
  --maxWorkers=1
  --silent=false
)

if [[ "$PROOF_SIDE" == "base" ]]; then
  set +e
  "${perf_command[@]}" > "$perf_log" 2>&1
  perf_status=$?
  set -e
  if [[ "$perf_status" -eq 0 ]]; then
    echo "The pinned base unexpectedly passed the style invalidation regression." >&2
    exit 1
  fi
  metric_line="$(grep -E 'STYLE_RECALC_ELEMENTS_PER_UPDATE=' "$perf_log" | tail -n 1 || true)"
  if [[ -z "$metric_line" ]] || ! grep -q 'to be less than or equal to 1000' "$perf_log"; then
    tail -n 30 "$perf_log" >&2
    echo "The base failure did not match the expected style recalculation assertion." >&2
    exit 1
  fi
  metric_json="${metric_line#STYLE_RECALC_ELEMENTS_PER_UPDATE=}"
  maximum="$(node -e 'const values=JSON.parse(process.argv[1]); if (!values.length) process.exit(1); process.stdout.write(String(Math.max(...values)))' "$metric_json")"
  node -e 'if (Number(process.argv[1]) <= 1000) process.exit(1)' "$maximum"
  echo "BASE_EXPECTED_STYLE_REGRESSION maximumElementsPerUpdate=$maximum"
else
  "${perf_command[@]}" > "$perf_log" 2>&1 || {
    tail -n 30 "$perf_log" >&2
    exit 1
  }
  metric_line="$(grep -E 'STYLE_RECALC_ELEMENTS_PER_UPDATE=' "$perf_log" | tail -n 1 || true)"
  if [[ -z "$metric_line" ]]; then
    tail -n 30 "$perf_log" >&2
    echo "The candidate did not report Chromium style recalculation counts." >&2
    exit 1
  fi
  metric_json="${metric_line#STYLE_RECALC_ELEMENTS_PER_UPDATE=}"
  maximum="$(node -e 'const values=JSON.parse(process.argv[1]); if (!values.length) process.exit(1); process.stdout.write(String(Math.max(...values)))' "$metric_json")"
  node -e 'if (Number(process.argv[1]) > 1000) process.exit(1)' "$maximum"
  echo "CANDIDATE_STYLE_REGRESSION_FIXED maximumElementsPerUpdate=$maximum"
fi

run_filter_browser_tests
run_sidebar_e2e
