#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

proof_file=".issue-218236-yielded-exec-proof.mts"
trap 'rm -f "$proof_file"' EXIT
cat > "$proof_file" <<'TS'
import { randomUUID } from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { asRecord } from "@openclaw/normalization-core/record-coerce";
import {
  createOpenAiResponsesModelConfig,
  startOpenAiResponsesModelServer,
} from "./test/helpers/openai-responses-model-fixture.js";
import {
  writeOpenAiResponsesSse,
  writeOpenAiResponsesText,
} from "./test/helpers/openai-responses-sse.js";
import { nodeCommand } from "./src/agents/bash-tools.lifecycle.test-support.js";
import { resolveRuntimeWorkerUrl } from "./src/infra/runtime-worker-url.js";
import { cliRecoveryEntrypoints } from "./src/cli/cli-entrypoint.test-support.js";
import { runCliProcessChild } from "./src/cli/cli-process-child.test-helpers.js";
import { createCliProcessFixture } from "./src/cli/isolated-process-fixture.test-support.js";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") throw new Error("invalid PROOF_SIDE");
const root = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-yielded-exec-proof-"));
const fixture = createCliProcessFixture(root, {
  TMPDIR: root,
  NO_COLOR: "1",
  OPENCLAW_DISABLE_BUNDLED_PLUGINS: undefined,
});
const release = path.join(root, "release");
const finished = path.join(root, "finished");
const marker = "PUBLIC-PROOF-yielded-exec-sleep20";
const command = nodeCommand(`const fs = require("node:fs");
  const startedAt = Date.now();
  const timer = setInterval(() => {
    if (fs.existsSync(${JSON.stringify(release)}) || Date.now() - startedAt >= 20000) {
      clearInterval(timer);
      fs.writeFileSync(${JSON.stringify(finished)}, "done");
      console.log("YIELDED_EXEC_FINISHED");
    }
  }, 100);`);
let requests = 0;
let finalReplyAt;
const server = await startOpenAiResponsesModelServer({
  modelId: "gpt-5.2",
  bindError: "public proof provider did not bind",
  onRequest: async (request, response) => {
    const chunks = [];
    for await (const chunk of request) chunks.push(Buffer.from(chunk));
    const body = asRecord(JSON.parse(Buffer.concat(chunks).toString("utf8")));
    if (body.stream === false) {
      response.writeHead(200, { "content-type": "application/json" });
      response.end(JSON.stringify({
        id: `resp_${randomUUID()}`, object: "response", status: "completed",
        output: [{ type: "message", id: `msg_${randomUUID()}`, role: "assistant",
          status: "completed", content: [{ type: "output_text", text: "proof metadata", annotations: [] }] }],
        usage: { input_tokens: 1, output_tokens: 1, total_tokens: 2 },
      }));
      return;
    }
    const userInput = Array.isArray(body.input)
      ? body.input.filter((entry) => asRecord(entry).role === "user")
      : body.input;
    if (!JSON.stringify(userInput ?? "").includes(marker)) {
      writeOpenAiResponsesText(response, { text: "metadata complete", messageId: `msg_${randomUUID()}`, responseId: `resp_${randomUUID()}` });
      return;
    }
    requests++;
    const reply = (text) => writeOpenAiResponsesText(response, {
      text, messageId: `msg_${randomUUID()}`, responseId: `resp_${randomUUID()}`,
    });
    if (requests === 1) {
      const id = randomUUID();
      const item = {
        type: "function_call", id: `fc_${id}`, call_id: `call_${id}`, name: "exec",
        arguments: JSON.stringify({ code: `text(await exec({command:${JSON.stringify(command)},yieldMs:1,timeoutSeconds:30}));`, awaitResults: false }),
      };
      writeOpenAiResponsesSse(response, [
        { type: "response.output_item.added", output_index: 0, item: { ...item, arguments: "" } },
        { type: "response.output_item.done", output_index: 0, item },
        { type: "response.completed", response: { id: `resp_${id}`, status: "completed", output: [item], usage: { input_tokens: 10, output_tokens: 10, total_tokens: 20 } } },
      ]);
    } else {
      finalReplyAt = Date.now();
      reply("timeout proof complete");
    }
  },
});
try {
  const config = createOpenAiResponsesModelConfig({
    baseUrl: server.baseUrl, providerId: "openai", modelId: "gpt-5.2",
    reasoning: false, toolProfile: "full",
  });
  config.plugins = { allow: ["openai", "memory-core"] };
  config.agents = { ...config.agents, defaults: { ...config.agents?.defaults, workspace: path.join(root, "workspace") }, entries: { main: {} } };
  config.tools = { ...config.tools, exec: { mode: "full" }, codeMode: { enabled: true } };
  await fixture.writeConfig(config);
  const result = await runCliProcessChild({
    env: fixture.env,
    nodeArgs: ["--import", path.resolve("scripts/tsx.mjs"),
      fileURLToPath(resolveRuntimeWorkerUrl(cliRecoveryEntrypoints.cli)),
      "agent", "--local", "--agent", "main", "--session-id", randomUUID(),
      "--message", marker, "--thinking", "off", "--timeout", "10", "--json"],
    timeoutMs: 60_000,
  });
  if (finalReplyAt === undefined) throw new Error(`model final reply not observed; child exit=${result.code}`);
  if (requests !== 2) throw new Error(`expected one yielded exec and one final reply; requests=${requests}`);
  const finalWaitMs = Date.now() - finalReplyAt;
  const output = `${result.stdout}\n${result.stderr}`;
  if (result.signal !== null) throw new Error(`CLI ended by signal ${result.signal}`);
  if (side === "base") {
    if (result.code !== 0) throw new Error(`base CLI unexpectedly failed with ${result.code}`);
    if (finalWaitMs < 15_000) throw new Error(`base did not exhibit delayed settlement (${finalWaitMs}ms)`);
    if (!output.includes("timeout proof complete")) throw new Error("base did not return the model final response");
    await fs.access(finished);
    console.log(`PASS side=base exit=0 final_wait_ms=${finalWaitMs} yielded_exec_finished=yes`);
  } else {
    if (result.code === 0) throw new Error("candidate unexpectedly completed successfully past the 10s budget");
    if (!/timed out|timeout/iu.test(output)) throw new Error("candidate did not surface the run timeout");
    if (finalWaitMs >= 15_000) throw new Error(`candidate exceeded timeout bound (${finalWaitMs}ms)`);
    console.log(`PASS side=candidate exit=${result.code} final_wait_ms=${finalWaitMs} timeout_reported=yes`);
  }
} finally {
  await fs.writeFile(release, "release");
  await server.close();
  await fs.rm(root, { recursive: true, force: true });
}
TS

node --import ./scripts/tsx.mjs "$proof_file"
