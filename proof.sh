#!/usr/bin/env bash
set -euo pipefail

head="$(git rev-parse HEAD)"
if [[ "$head" == "${CANDIDATE_HEAD:?}" ]]; then
  export PROOF_SIDE=candidate
elif [[ "$head" == "${VALIDATION_BASE:?}" ]]; then
  export PROOF_SIDE=base
else
  echo "Unexpected proof checkout: $head" >&2
  exit 2
fi

node --import tsx --input-type=module <<'NODE'
import assert from "node:assert/strict";
import { resolveInitialTuiAgentId } from "./src/tui/tui.ts";

const config = {
  agents: {
    ownership: "explicit",
    entries: {
      main: { workspace: "/tmp/openclaw" },
      support: { workspace: "/tmp/openclaw/projects/support" },
    },
  },
};
const cwdDescriptor = Object.getOwnPropertyDescriptor(process, "cwd");
Object.defineProperty(process, "cwd", {
  configurable: true,
  value: () => "/tmp/openclaw/projects/support/src",
});
try {
  if (process.env.PROOF_SIDE === "base") {
    assert.throws(
      () => resolveInitialTuiAgentId({ cfg: config, initialSessionInput: "notes" }),
      /Multiple agents are configured, but session agent resolution has no explicit owner/,
    );
  } else if (process.env.PROOF_SIDE === "candidate") {
    assert.equal(resolveInitialTuiAgentId({ cfg: config, initialSessionInput: "notes" }), "support");
  } else {
    throw new Error("PROOF_SIDE must be base or candidate");
  }

  assert.equal(
    resolveInitialTuiAgentId({ cfg: config, initialSessionInput: "agent:main:incident" }),
    "main",
  );
  console.log(`TUI startup owner proof passed (${process.env.PROOF_SIDE}); scoped-session control stayed main.`);
} finally {
  if (cwdDescriptor) {
    Object.defineProperty(process, "cwd", cwdDescriptor);
  } else {
    delete process.cwd;
  }
}
NODE
