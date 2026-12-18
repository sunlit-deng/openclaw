#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

test_file="src/gateway/github-publication-first-branch.test.ts"
test_name="classifies a 504 create with an empty lookup as unavailable"
tmp_dir="$(mktemp -d)"
cp "$test_file" "$tmp_dir/original.test.ts"
cleanup() {
  cp "$tmp_dir/original.test.ts" "$test_file"
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

if ! grep -Fq "$test_name" "$test_file"; then
  if [[ "$PROOF_SIDE" != "base" ]]; then
    echo "Candidate checkout is missing the reviewed regression test" >&2
    exit 1
  fi
  node --input-type=module - "$test_file" <<'NODE_INSERT'
import fs from "node:fs";
const file = process.argv[2];
let source = fs.readFileSync(file, "utf8");
const marker = '  it("keeps a rejected create terminal even when the follow-up lookup fails", async () => {';
if (!source.includes(marker)) throw new Error("Could not locate the existing publication test fixture");
const test = String.raw`  it("classifies a 504 create with an empty lookup as unavailable", async () => {
    const f = await fallbackSession({ displayName: TITLE });
    overrideCommands((args) =>
      args.includes("POST")
        ? { ...commandResult("", 1), stderr: Buffer.from("Gateway Timeout (HTTP 504)") }
        : undefined,
    );
    const result = await f.publish("timed-out-create-empty-lookup");
    const side = process.env.PROOF_SIDE === "base" ? "base" : "candidate";
    const code = result.status === "failed" ? result.code : null;
    if (process.env.OPENCLAW_PUBLICATION_PROOF === "1") {
      process.stdout.write(
        "PUBLICATION_PROOF_RESULT=" + JSON.stringify({ side, status: result.status, code }) + "\n",
      );
    }
    expect(f.pulls).toHaveLength(0);
    expect(result).toMatchObject({
      status: "failed",
      code: side === "base" ? "github_rejected" : "unavailable",
      nextAction: expect.stringContaining("HTTP 504"),
    });
  });

`;
source = source.replace(marker, test + marker);
fs.writeFileSync(file, source);
NODE_INSERT
fi

set +e
OPENCLAW_PUBLICATION_PROOF=1 pnpm test "$test_file" --maxWorkers=1 --testNamePattern="$test_name" >"$tmp_dir/test.log" 2>&1
status=$?
set -e
if [[ $status -ne 0 ]]; then
  tail -n 35 "$tmp_dir/test.log" >&2
  exit 1
fi
proof_line="$(grep -F 'PUBLICATION_PROOF_RESULT=' "$tmp_dir/test.log" | tail -n 1 || true)"
if [[ -z "$proof_line" ]]; then
  echo "Production coordinator emitted no proof result" >&2
  tail -n 20 "$tmp_dir/test.log" >&2
  exit 1
fi
PROOF_JSON="${proof_line#PUBLICATION_PROOF_RESULT=}" node --input-type=module - <<'NODE_ASSERT'
const value = JSON.parse(process.env.PROOF_JSON ?? "");
const side = process.env.PROOF_SIDE;
const expected = side === "base" ? "github_rejected" : "unavailable";
if (value.side !== side || value.status !== "failed" || value.code !== expected) {
  throw new Error(`Unexpected ${side} production result: ${JSON.stringify(value)}`);
}
process.stdout.write(`production-coordinator ${side}: status=${value.status} code=${value.code}\n`);
NODE_ASSERT
