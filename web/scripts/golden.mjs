// Runs the BAML Node bridge on the bundled template and checks it against the
// same golden snapshot as the original Rust engine, so both agree bit-for-bit.
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { deepStrictEqual } from "node:assert/strict";
import { fileURLToPath } from "node:url";

const root = new URL("../../", import.meta.url);
const benchNodeDir = fileURLToPath(new URL("bench/node", root));
const tscBin = fileURLToPath(new URL("web/node_modules/.bin/tsc", root));

execFileSync(tscBin, ["-p", "tsconfig.json"], { cwd: benchNodeDir, stdio: "inherit" });

const sdk = await import(new URL("bench/node/dist/index.js", root).href);

const doc = JSON.parse(readFileSync(new URL("fixtures/agentic-factory.json", root), "utf8"));
const expected = JSON.parse(readFileSync(new URL("fixtures/agentic-factory.expected.json", root), "utf8"));

deepStrictEqual(sdk.validate_sync(JSON.stringify(doc.scenario)), []);
const handle = sdk.sim_create_sync(JSON.stringify(doc.scenario));
// Advance in uneven slices, like the browser does frame by frame.
for (let t = 0; !sdk.sim_finished_sync(handle); t += 13.7) {
  sdk.sim_advance_to_sync(handle, t, 50);
}
const actual = JSON.parse(JSON.stringify(sdk.sim_snapshot_sync(handle)));
sdk.sim_free_sync(handle);
deepStrictEqual(actual, expected);

const broken = { ...doc.scenario, entry: "nope" };
deepStrictEqual(sdk.validate_sync(JSON.stringify(broken)).length, 1);
console.log("BAML golden snapshot matches original Rust engine bit-for-bit");
