import { expect, it } from "vitest";
import {
  controlUiSessionUrl,
  defaultControlUiFeatureMethods,
  installMockGateway,
} from "../test-helpers/control-ui-e2e.ts";
import { createControlUiSessionRow } from "../test-helpers/control-ui-session-fixtures.ts";
import { createControlUiE2eSuite } from "./control-ui-e2e-suite.test-support.ts";

const suite = createControlUiE2eSuite({ name: "mention invitation paste" });
const key = "agent:main:dashboard:233903-copy-paste-proof";

suite.define(() => {
  it("keeps the selected invitation access when a copied mention is pasted", async () => {
    await suite.withPage(
      {
        permissions: ["clipboard-read", "clipboard-write"],
        serviceWorkers: "block",
        viewport: { width: 1280, height: 900 },
      },
      async ({ page }) => {
        const gateway = await installMockGateway(page, {
          sessionKey: key,
          featureMethods: [
            ...defaultControlUiFeatureMethods,
            "users.mentionable",
            "session.members.listEvidence",
            "session.members.setAccess",
          ],
          sessions: [
            createControlUiSessionRow(key, "Mention paste", 1, {
              sharingRole: "owner",
              visibility: "read-only",
            }),
          ],
          presenceUsers: [
            {
              self: true,
              id: "owner",
              identity: { type: "profile", id: "owner" },
              name: "Owner",
            },
          ],
          methodResponses: {
            "users.mentionable": {
              users: [
                {
                  profileId: "person",
                  displayName: "Casey Vale",
                  inviteAccessOptions: ["read", "suggest", "send"],
                },
              ],
              truncated: false,
            },
            "session.members.listEvidence": {
              sessionKey: key,
              owner: { type: "human", id: "owner", label: "Owner" },
              members: [],
              identities: [],
              permissions: [],
              role: "owner",
              allowedVisibilities: ["shared", "read-only", "suggest", "draft"],
            },
          },
        });
        await page.goto(controlUiSessionUrl(suite.server.baseUrl, key));
        const composer = page.locator(".agent-chat__composer-combobox");
        const raw = composer.locator("textarea");
        await raw.click();
        await page.keyboard.type("Ask @Casey");
        await page
          .getByRole("listbox", { name: "Mention a person" })
          .getByRole("option")
          .click();
        const editor = composer.locator('[data-composer-editor="true"]');
        await editor.waitFor();
        await page.keyboard.type("after mention");
        await expect.poll(() => raw.inputValue()).toBe("Ask @Casey Vale after mention");

        const accessButton = page.locator(".chat-invite-access").getByRole("button");
        await accessButton.click();
        await page.getByRole("menuitemradio", { name: "Can suggest", exact: true }).click();
        await expect.poll(() => accessButton.textContent()).toBe("Can suggest");

        await editor.evaluate((node) => {
          const mention = node.querySelector(".chat-composer-mention");
          const selection = node.ownerDocument.getSelection();
          if (!mention || !selection) {
            throw new Error("Expected the invited mention chip in the composer");
          }
          const range = node.ownerDocument.createRange();
          range.selectNode(mention);
          selection.removeAllRanges();
          selection.addRange(range);
        });
        await page.keyboard.press("ControlOrMeta+C");
        await page.keyboard.press("ControlOrMeta+End");
        await page.keyboard.press("ControlOrMeta+V");

        const message = "Ask @Casey Vale after mention @Casey Vale";
        await expect.poll(() => raw.inputValue()).toBe(message);
        const inviteLabel =
          (await page.locator(".chat-invite-access").getByRole("button").allTextContents())[0] ??
          null;
        await page.locator(".chat-send-btn--send").click();
        const request = await gateway.waitForRequest("chat.send");
        const params = request.params as {
          message?: string;
          mentions?: Array<{
            profileId: string;
            start: number;
            end: number;
            access?: string;
          }>;
        };
        const mentions = params.mentions ?? [];
        const observed = {
          message: params.message,
          inviteLabel,
          mentions: mentions.map((mention) => ({
            profileId: mention.profileId,
            start: mention.start,
            end: mention.end,
            access: mention.access ?? null,
          })),
        };
        console.log(`ISSUE_233903_PROOF=${JSON.stringify(observed)}`);
        expect(params.message).toBe(message);
        expect(mentions).toHaveLength(2);
        expect(mentions.map(({ start, end }) => ({ start, end }))).toEqual([
          { start: 4, end: 15 },
          { start: message.lastIndexOf("@Casey Vale"), end: message.length },
        ]);
        expect(
          { inviteLabel, levels: mentions.map((mention) => mention.access ?? null) },
          "copying and pasting an invited mention must keep Can suggest in the editor and chat.send",
        ).toEqual({ inviteLabel: "Can suggest", levels: ["suggest", "suggest"] });
      },
    );
  });
});
