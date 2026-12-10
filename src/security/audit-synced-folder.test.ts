// Verifies synced-folder security audit findings.
import os from "node:os";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { collectSyncedFolderFindings } from "./audit-extra.sync.js";

describe("security audit synced folder findings", () => {
  it("warns when state/config look like a synced folder", () => {
    const findings = collectSyncedFolderFindings({
      stateDir: "/Users/test/Dropbox/.openclaw",
      configPath: "/Users/test/Dropbox/.openclaw/openclaw.json",
    });

    expect(
      findings.some(
        (finding) => finding.checkId === "fs.synced_dir" && finding.severity === "warn",
      ),
    ).toBe(true);
  });

  it("warns when state/config are under macOS iCloud Drive", () => {
    const iCloudRoot = path.join(
      os.homedir(),
      "Library",
      "Mobile Documents",
      "com~apple~CloudDocs",
    );
    const localDir = path.join(os.homedir(), ".openclaw-local");
    const cases = [
      {
        stateDir: path.join(iCloudRoot, "openclaw-state"),
        configPath: path.join(localDir, "openclaw.json"),
      },
      {
        stateDir: localDir,
        configPath: path.join(iCloudRoot, "openclaw.json"),
      },
    ];

    for (const paths of cases) {
      const finding = collectSyncedFolderFindings(paths).find(
        (item) => item.checkId === "fs.synced_dir",
      );
      expect(finding?.severity).toBe("warn");
      expect(finding?.remediation).toContain("local-only volume");
      expect(finding?.remediation).not.toContain("security audit --fix");
    }
  });

  it("warns for CloudStorage providers such as Box", () => {
    const boxStateDir = path.join(
      os.homedir(),
      "Library",
      "CloudStorage",
      "Box-Box",
      "openclaw-state",
    );
    const findings = collectSyncedFolderFindings({
      stateDir: boxStateDir,
      configPath: path.join(boxStateDir, "openclaw.json"),
    });

    expect(findings.some((item) => item.checkId === "fs.synced_dir")).toBe(true);
  });

  it("does not warn for a local state/config path", () => {
    const stateDir = path.join(os.homedir(), ".openclaw-local");
    const findings = collectSyncedFolderFindings({
      stateDir,
      configPath: path.join(stateDir, "openclaw.json"),
    });

    expect(findings.some((item) => item.checkId === "fs.synced_dir")).toBe(false);
  });
});
