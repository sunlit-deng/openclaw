#!/usr/bin/env bash
set -euo pipefail

node --import tsx --input-type=module <<'NODE'
import assert from "node:assert/strict";
import { OpenClawDatabaseSchemaPreflightError } from "./src/state/openclaw-database-preflight.messages.ts";

const side = process.env.PROOF_SIDE;
assert.ok(side === "base" || side === "candidate", `unexpected proof side: ${side}`);
const incompatible = {
  kind: "agent",
  path: "agents/main/agent/openclaw-agent.sqlite",
  foundVersion: 48,
  supportedVersion: 47,
  writerAppVersion: "9999.0.0",
};
const error = new OpenClawDatabaseSchemaPreflightError([incompatible], { operation: "doctor" });
assert.equal(error.name, "OpenClawDatabaseSchemaPreflightError");
assert.match(error.message, /Doctor refused to continue/);
const gatewayError = new OpenClawDatabaseSchemaPreflightError([incompatible], { operation: "gateway-startup" });
assert.match(gatewayError.message, /Gateway refused startup/);
assert.match(gatewayError.message, /restore your pre-upgrade backup/);
if (side === "base") {
  assert.match(error.message, /restore your pre-upgrade backup/);
  console.log("base: Doctor and Gateway startup both retain their pre-upgrade backup guidance");
} else {
  assert.match(error.message, /Doctor cannot inspect or repair these schemas/);
  assert.match(error.message, /Update OpenClaw to a build that supports them/);
  assert.doesNotMatch(error.message, /restore.*backup/i);
  console.log("candidate: Doctor stays strict without backup restore advice; Gateway startup guidance is unchanged");
}
NODE
