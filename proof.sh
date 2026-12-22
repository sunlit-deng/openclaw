#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:?}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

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
  const fixedStoreConfig = {
    session: { store: "/tmp/shared.sqlite" },
    agents: {
      ownership: "explicit",
      defaults: { sessionStore: { agentId: "main" } },
      entries: config.agents.entries,
    },
  };
  assert.equal(
    resolveInitialTuiAgentId({ cfg: fixedStoreConfig, initialSessionInput: "notes" }),
    "main",
  );
  console.log(`TUI startup owner proof passed (${process.env.PROOF_SIDE}); scoped-session and persisted-store controls passed.`);
} finally {
  if (cwdDescriptor) {
    Object.defineProperty(process, "cwd", cwdDescriptor);
  } else {
    delete process.cwd;
  }
}
NODE
