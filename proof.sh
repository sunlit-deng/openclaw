#!/usr/bin/env bash
set -euo pipefail
pnpm --dir ui exec vite --host 127.0.0.1 --port 4763 --strictPort >/work/ui.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for attempt in {1..40}; do
  if curl -fsS http://127.0.0.1:4763/ >/dev/null 2>&1; then break; fi
  sleep 1
done
node --input-type=module <<'JS'
import assert from "node:assert/strict";
import { chromium } from "playwright";
const browser = await chromium.launch({ args: ["--no-sandbox"] });
try {
  const page = await browser.newPage();
  await page.goto("http://127.0.0.1:4763/");
  const result = await page.evaluate(async () => {
    const { compileTranscriptSearch } = await import("/src/pages/chat/chat-transcript-query.ts");
    const { normalizeMessage } = await import("/src/lib/chat/message-normalizer.ts");
    const message = normalizeMessage({role:"assistant", timestamp:1000, content:[{type:"text", text:"For the release, **see** agent:main:design-notes. This is ready."}]});
    const title = key => key === "agent:main:design-notes" ? "Design notes" : undefined;
    return ["see Design notes","Design notes","unrelated phrase"].map(query => compileTranscriptSearch(query,title).matches(message));
  });
  console.log(JSON.stringify({side:process.env.PROOF_SIDE,result}));
  assert.deepEqual(result,[process.env.PROOF_SIDE === "candidate",true,false]);
} finally { await browser.close(); }
JS
