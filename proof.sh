#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

proof_file=".issue-223544-proof-$$.mts"
trap 'rm -f "$proof_file"' EXIT
cat > "$proof_file" <<'TS'
import fs from "node:fs/promises";
import { GATEWAY_CLIENT_IDS } from "./packages/gateway-protocol/src/client-info.ts";
import type { OpenClawConfig } from "./src/config/types.openclaw.ts";
import { commandsHandlers } from "./src/gateway/server-methods/commands.ts";
import { saveSkillLibrary } from "./src/skills/library/service.ts";
import { seedSkillLibrarySelection } from "./src/skills/library/selection.ts";
import { ensureProfileForEmail } from "./src/state/user-profiles.ts";
import { prepareUserProfileCatalog } from "./src/state/user-profile-list.ts";
import { withOpenClawTestState } from "./src/test-utils/openclaw-test-state.ts";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") {
  throw new Error("PROOF_SIDE must be base or candidate");
}

await withOpenClawTestState({ layout: "state-only", scenario: "minimal", prefix: "issue-223544-proof-" }, async (state) => {
  const workspace = state.workspaceDir;
  await fs.mkdir(workspace, { recursive: true });
  const cfg: OpenClawConfig = {
    plugins: { enabled: false },
    skills: { allowBundled: [] },
    agents: { entries: { main: { workspace, sandbox: { mode: "off" } } } },
  };
  const profile = ensureProfileForEmail("issue-223544-proof@example.test");
  using _ = { [Symbol.dispose]: (await prepareUserProfileCatalog()).release };
  const authority = {
    profileId: profile.id,
    scopes: ["operator.read", "operator.write"],
    getConfig: () => cfg,
    assertCurrent: () => {},
  };
  const saved = await saveSkillLibrary(authority, {
    slug: "proof-license-checker",
    content: "---\nname: proof-license-checker\ndescription: Check package license compatibility\n---\n# Check licenses\n",
    expectedRevision: null,
  });
  const selection = (await seedSkillLibrarySelection(authority)).find((item) => item.skillId === saved.entry.skillId);
  if (!selection) throw new Error("The enabled profile skill was not selected for a new session");

  const request = async (client: unknown) => {
    let result: { ok: boolean; payload?: { commands: Array<{ name: string; description: string }> }; error?: unknown } | undefined;
    await commandsHandlers["commands.list"]!({
      req: {} as never,
      params: { agentId: "main", scope: "text" },
      respond: (ok, payload, error) => { result = { ok, payload: payload as never, error }; },
      context: { getRuntimeConfig: () => cfg } as never,
      client: client as never,
      isWebchatConnect: () => false,
    });
    if (!result?.ok || !result.payload) throw new Error("commands.list failed");
    return result.payload.commands;
  };
  const controlUi = {
    connect: { client: { id: GATEWAY_CLIENT_IDS.CONTROL_UI }, scopes: ["operator.admin"] },
    authenticatedUserProfile: { profileId: profile.id },
  };
  const commands = await request(controlUi);
  const visible = commands.find((command) => command.name === selection.name);
  const cli = await request({
    connect: { client: { id: GATEWAY_CLIENT_IDS.CLI }, scopes: ["operator.admin"] },
    authenticatedUserProfile: { profileId: profile.id },
  });
  const anonymous = await request({
    connect: { client: { id: GATEWAY_CLIENT_IDS.CONTROL_UI }, scopes: ["operator.admin"] },
  });
  if (cli.some((command) => command.name === selection.name)) {
    throw new Error("The CLI negative control unexpectedly received the profile library skill");
  }
  if (anonymous.some((command) => command.name === selection.name)) {
    throw new Error("The unauthenticated negative control unexpectedly received the library skill");
  }
  if (side === "base" ? Boolean(visible) : !visible) {
    throw new Error(`Expected profile command ${side === "base" ? "to be absent" : "to be visible"}`);
  }
  console.log(`PROOF_SIDE=${side} commands.list profile-skill=${visible ? visible.name : "absent"}`);
  console.log("negative-control cli-profile-skill=absent anonymous-profile-skill=absent");
});
TS

node --import ./scripts/tsx.mjs "$proof_file"
