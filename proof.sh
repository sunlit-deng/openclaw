#!/usr/bin/env bash
set -euo pipefail

side="${PROOF_SIDE:?PROOF_SIDE must be base or candidate}"
case "$side" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

repo="$(git rev-parse --show-toplevel)"
fixture="$(mktemp "${TMPDIR:-/tmp}/gateway-health-proof.XXXXXX.mts")"
trap 'rm -f "$fixture"' EXIT

cat >"$fixture" <<'TS'
import { once } from "node:events";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { Command } from "commander";
import { WebSocketServer } from "ws";

const repo = process.cwd();
const importRepo = (relativePath: string) =>
  import(pathToFileURL(path.join(repo, relativePath)).href);
const [{ registerGatewayCli }, { defaultRuntime }, protocol] = await Promise.all([
  importRepo("src/cli/gateway-cli/register.ts"),
  importRepo("src/runtime.ts"),
  importRepo("src/gateway/minimal-gateway.test-helpers.ts"),
]);
const server = new WebSocketServer({ host: "127.0.0.1", port: 0 });
const responses = [
  {
    ok: true,
    ts: Date.now(),
    durationMs: 3,
    coreReady: false,
    childRuntime: { execPath: "[redacted]", available: false },
    channels: {},
  },
  {
    ok: true,
    ts: Date.now(),
    durationMs: 5,
    coreReady: true,
    childRuntime: { execPath: "[redacted]", available: true },
    channels: {},
  },
];
let responseIndex = 0;
server.on("connection", (socket) => {
  protocol.sendMinimalGatewayConnectChallenge(socket);
  socket.on("message", (data) => {
    const frame = protocol.parseMinimalGatewayRequestFrame(data);
    if (!frame.id) {
      throw new Error("Gateway request omitted its id");
    }
    if (frame.method === "connect") {
      protocol.sendMinimalGatewayResponse(
        socket,
        frame.id,
        protocol.buildMinimalGatewayHelloOkPayload({
          methods: ["health"],
          auth: { role: "operator", scopes: ["operator.read"] },
        }),
      );
      return;
    }
    if (frame.method !== "health") {
      throw new Error(`Unexpected Gateway method: ${frame.method}`);
    }
    const response = responses[responseIndex++];
    if (!response) {
      throw new Error("Unexpected extra health request");
    }
    protocol.sendMinimalGatewayResponse(socket, frame.id, response);
  });
});
await once(server, "listening");
const address = server.address();
if (!address || typeof address === "string") {
  throw new Error("Loopback Gateway fixture did not bind");
}
const runtime = defaultRuntime as unknown as { log: (...args: unknown[]) => void };
const originalLog = runtime.log;
const clean = (value: unknown) => String(value).replace(/\u001b\[[0-9;]*m/g, "");
async function healthOutput() {
  const output: string[] = [];
  runtime.log = (...args) => output.push(clean(args[0]));
  const program = new Command();
  program.exitOverride();
  registerGatewayCli(program);
  await program.parseAsync(
    ["node", "openclaw", "gateway", "health", "--url", `ws://127.0.0.1:${address.port}`, "--token", "proof-fixture-token"],
    { from: "node" },
  );
  return output.join("\n");
}
try {
  const degraded = await healthOutput();
  const healthy = await healthOutput();
  if (process.env.PROOF_SIDE === "base") {
    if (!degraded.includes("OK (3ms)") || degraded.includes("DEGRADED")) {
      throw new Error(`Base control changed unexpectedly: ${degraded}`);
    }
  } else if (
    !degraded.includes("DEGRADED (3ms)") ||
    !degraded.includes("Worker runtime is unavailable. Restart the Gateway to restore execution.") ||
    degraded.includes("OK (3ms)")
  ) {
    throw new Error(`Candidate degraded-runtime headline or guidance missing: ${degraded}`);
  }
  if (!healthy.includes("OK (5ms)") || healthy.includes("DEGRADED")) {
    throw new Error(`Healthy negative control changed: ${healthy}`);
  }
  console.log(`side=${process.env.PROOF_SIDE}`);
  console.log(`degraded=${degraded.split("\n").filter((line) => /^(OK|DEGRADED)/u.test(line)).join(" | ")}`);
  console.log(`healthy-control=${healthy.split("\n").filter((line) => /^(OK|DEGRADED)/u.test(line)).join(" | ")}`);
} finally {
  runtime.log = originalLog;
  for (const socket of server.clients) {
    socket.terminate();
  }
  await new Promise<void>((resolve, reject) => {
    server.close((error) => (error ? reject(error) : resolve()));
  });
}
TS

cd "$repo"
PROOF_SIDE="$side" pnpm exec tsx "$fixture"
