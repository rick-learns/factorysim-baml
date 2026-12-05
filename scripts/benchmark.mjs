#!/usr/bin/env node
// Reproducible apples-to-apples benchmark comparing:
//   1. Original Rust/Wasm engine (factory_wasm) in Node (when RUST_FACTORYSIM_DIR is set)
//   2. BAML 0.26.0 engine via native VM (`baml run bench_scenario_json`)
//   3. BAML 0.26.0 engine via Node CFFI bridge (`@boundaryml/baml-bridge`)
//   4. Bundle / artifact sizes (raw + gzip), toolchain timings, and browser latency
import { execFileSync, spawn, spawnSync } from "node:child_process";
import { readFileSync, existsSync, readdirSync, statSync } from "node:fs";
import { createServer } from "node:http";
import { homedir } from "node:os";
import { extname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { gzipSync } from "node:zlib";

const bamlRoot = resolve(fileURLToPath(new URL("..", import.meta.url)));
const rustRoot = process.env.RUST_FACTORYSIM_DIR ? resolve(process.env.RUST_FACTORYSIM_DIR) : null;

function findBamlBin() {
  if (process.env.BAML_BIN) return process.env.BAML_BIN;
  const homeBin = join(homedir(), ".baml/bin/baml");
  return existsSync(homeBin) ? homeBin : "baml";
}

function findChromeBin() {
  const candidates = [
    process.env.CHROME_BIN,
    join(homedir(), ".local/bin/chromium"),
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "chromium",
    "chromium-browser",
    "google-chrome",
    "google-chrome-stable",
  ].filter(Boolean);
  for (const c of candidates) {
    if (c.includes("/")) {
      if (existsSync(c)) return c;
    } else {
      const r = spawnSync("which", [c], { encoding: "utf8" });
      if (r.status === 0 && r.stdout.trim()) return r.stdout.trim();
    }
  }
  return null;
}

const bamlBin = findBamlBin();
const chromeBin = findChromeBin();

const doc = JSON.parse(readFileSync(join(bamlRoot, "fixtures/agentic-factory.json"), "utf8"));
const scenario5d = JSON.stringify(doc.scenario);
const scenario30d = JSON.stringify({ ...doc.scenario, horizonMinutes: 60 * 24 * 30 });

function median(xs) {
  const s = [...xs].sort((a, b) => a - b);
  return s[Math.floor(s.length / 2)];
}

function fileSizes(path) {
  const buf = readFileSync(path);
  return { rawBytes: buf.length, gzipBytes: gzipSync(buf, { level: 9 }).length };
}

function dirTotal(dir) {
  let raw = 0;
  let gzip = 0;
  let files = 0;
  function walk(cur) {
    for (const entry of readdirSync(cur, { withFileTypes: true })) {
      const full = join(cur, entry.name);
      if (entry.isDirectory()) {
        walk(full);
      } else if (entry.isFile() || statSync(full).isFile()) {
        const sz = fileSizes(full);
        raw += sz.rawBytes;
        gzip += sz.gzipBytes;
        files += 1;
      }
    }
  }
  walk(dir);
  return { rawBytes: raw, gzipBytes: gzip, files };
}

// 1. Optional Rust WASM in Node (when RUST_FACTORYSIM_DIR points to a built rick-learns/factorysim checkout)
let rust5d = null;
let rust5dSliced = null;
let rust30d = null;

if (rustRoot) {
  const rustJsPath = join(rustRoot, "web/src/wasm/factory_wasm.js");
  const rustWasmPath = join(rustRoot, "web/src/wasm/factory_wasm_bg.wasm");
  if (!existsSync(rustJsPath) || !existsSync(rustWasmPath)) {
    throw new Error(`RUST_FACTORYSIM_DIR (${rustRoot}) is missing built WASM artifacts under web/src/wasm/`);
  }
  const rustWasmMod = await import(new URL(`file://${rustJsPath}`).href);
  const rustWasmBytes = readFileSync(rustWasmPath);
  rustWasmMod.initSync({ module: rustWasmBytes });

  function benchRustWasm(scenarioStr, iters, sliced = false) {
    for (let i = 0; i < 5; i++) {
      const sim = new rustWasmMod.Simulation(scenarioStr);
      sim.run_to_end();
      sim.snapshot();
      sim.free();
    }
    const times = [];
    let events = 0;
    for (let i = 0; i < iters; i++) {
      const t0 = performance.now();
      const sim = new rustWasmMod.Simulation(scenarioStr);
      if (sliced) {
        for (let t = 0; !sim.finished(); t += 13.7) sim.advance_to(t, 50);
      } else {
        sim.run_to_end();
      }
      const snap = sim.snapshot();
      events = snap.events;
      sim.free();
      times.push(performance.now() - t0);
    }
    return { medianMs: median(times), meanMs: times.reduce((a, b) => a + b, 0) / times.length, events };
  }

  rust5d = benchRustWasm(scenario5d, 100, false);
  rust5dSliced = benchRustWasm(scenario5d, 50, true);
  rust30d = benchRustWasm(scenario30d, 30, false);
}

// 2. BAML Node CFFI bridge
const bamlNodeEntry = join(bamlRoot, "bench/node/dist/index.js");
if (!existsSync(bamlNodeEntry)) {
  const tscBin = join(bamlRoot, "web/node_modules/.bin/tsc");
  if (existsSync(tscBin)) {
    execFileSync(tscBin, ["-p", "tsconfig.json"], { cwd: join(bamlRoot, "bench/node"), stdio: "inherit" });
  } else {
    throw new Error("Missing bench/node/dist/index.js. Run `(cd bench/node && npm ci) && (cd web && npm ci && npm run build && npm test)` first.");
  }
}
const bamlSdk = await import(new URL(`file://${bamlNodeEntry}`).href);

function benchBamlNode(scenarioStr, iters, sliced = false) {
  for (let i = 0; i < 2; i++) {
    const h = bamlSdk.sim_create_sync(scenarioStr);
    bamlSdk.sim_run_to_end_sync(h);
    bamlSdk.sim_snapshot_sync(h);
    bamlSdk.sim_free_sync(h);
  }
  const times = [];
  let events = 0;
  for (let i = 0; i < iters; i++) {
    const t0 = performance.now();
    const h = bamlSdk.sim_create_sync(scenarioStr);
    if (sliced) {
      for (let t = 0; !bamlSdk.sim_finished_sync(h); t += 13.7) {
        bamlSdk.sim_advance_to_sync(h, t, 50);
      }
    } else {
      bamlSdk.sim_run_to_end_sync(h);
    }
    const snap = bamlSdk.sim_snapshot_sync(h);
    events = snap.events;
    bamlSdk.sim_free_sync(h);
    times.push(performance.now() - t0);
  }
  return { medianMs: median(times), meanMs: times.reduce((a, b) => a + b, 0) / times.length, events };
}

// 3. BAML native VM (pure in-VM timer, zero CLI/FFI overhead)
function benchBamlVm(scenarioStr, batchIters, batches = 3) {
  const perRun = [];
  for (let b = 0; b < batches; b++) {
    const out = execFileSync(
      bamlBin,
      ["run", "--project-dir", bamlRoot, "bench_scenario_json", "--", "--scenario_json", scenarioStr, "--iterations", String(batchIters)],
      { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] },
    ).trim();
    perRun.push(Number(out) / batchIters);
  }
  return { medianMs: median(perRun), samples: perRun };
}

const bamlNode5d = benchBamlNode(scenario5d, 15, false);
const bamlNode5dSliced = benchBamlNode(scenario5d, 5, true);
const bamlNode30d = benchBamlNode(scenario30d, 5, false);

const bamlVm5d = benchBamlVm(scenario5d, 10, 3);
const bamlVm30d = benchBamlVm(scenario30d, 3, 3);

// 4. Artifact / bundle sizes
const rustWasmSz = rustRoot ? fileSizes(join(rustRoot, "web/src/wasm/factory_wasm_bg.wasm")) : null;
const rustGlueSz = rustRoot ? fileSizes(join(rustRoot, "web/src/wasm/factory_wasm.js")) : null;
const bamlWasmSz = fileSizes(join(bamlRoot, "web/node_modules/@boundaryml/baml-bridge-web/dist/wasm/bridge_web_core_bg.wasm"));
const bamlBytecodeSz = fileSizes(join(bamlRoot, "web/src/baml_sdk/_inlinedbaml.ts"));

const rustDistSz = rustRoot && existsSync(join(rustRoot, "web/dist")) ? dirTotal(join(rustRoot, "web/dist")) : null;
const bamlDistSz = existsSync(join(bamlRoot, "web/dist")) ? dirTotal(join(bamlRoot, "web/dist")) : null;

// 5. Compilation / test timings
function timeCmd(cmd, args, cwd) {
  const t0 = performance.now();
  execFileSync(cmd, args, { cwd, stdio: "ignore" });
  return Math.round(performance.now() - t0);
}
const bamlCheckMs = timeCmd(bamlBin, ["check"], bamlRoot);
const bamlTestMs = timeCmd(bamlBin, ["test"], bamlRoot);
const bamlGenMs = timeCmd(bamlBin, ["generate"], bamlRoot);

// 6. Browser cold load & run-to-end
async function benchBrowser(distDir, label) {
  if (!chromeBin || !distDir || !existsSync(distDir)) return null;
  const MIME = {
    ".html": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".wasm": "application/wasm",
    ".json": "application/json; charset=utf-8",
    ".svg": "image/svg+xml",
  };
  const server = createServer((req, res) => {
    const rel = (req.url || "/").split("?")[0].replace(/^\/+/, "") || "index.html";
    const fp = join(distDir, rel);
    if (!existsSync(fp)) { res.writeHead(404); res.end(); return; }
    res.writeHead(200, { "Content-Type": MIME[extname(fp)] ?? "application/octet-stream" });
    res.end(readFileSync(fp));
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const port = server.address().port;
  const chrome = spawn(chromeBin, ["--headless=new", "--remote-debugging-port=0", "--disable-dev-shm-usage", "about:blank"], { stdio: ["ignore", "pipe", "pipe"] });
  const wsUrl = await new Promise((res, rej) => {
    let err = "";
    chrome.stderr.on("data", (c) => {
      err += c.toString();
      const m = err.match(/DevTools listening on (ws:\/\/[^\s]+)/);
      if (m) res(m[1]);
    });
    setTimeout(() => rej(new Error(`timeout chrome ${label}`)), 15000);
  });
  const origin = wsUrl.replace(/^ws:\/\//, "http://").replace(/\/devtools\/.*$/, "");
  const targets = await (await fetch(`${origin}/json/list`)).json();
  const ws = new WebSocket((targets.find((t) => t.type === "page") ?? targets[0]).webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener("open", r, { once: true }));
  let id = 0;
  const pend = new Map();
  ws.addEventListener("message", (e) => {
    const m = JSON.parse(e.data.toString());
    if (m.id && pend.has(m.id)) { const p = pend.get(m.id); pend.delete(m.id); m.error ? p.rej(m.error) : p.res(m.result); }
  });
  const cdp = (method, params = {}) => new Promise((res, rej) => { const cid = ++id; pend.set(cid, { res, rej }); ws.send(JSON.stringify({ id: cid, method, params })); });
  const ev = async (expr) => (await cdp("Runtime.evaluate", { expression: expr, awaitPromise: true, returnByValue: true })).result?.value;
  const wait = async (expr) => { const s = Date.now(); while (Date.now() - s < 20000) { if (await ev(expr)) return; await new Promise((r) => setTimeout(r, 20)); } throw new Error("wait timeout " + expr); };
  try {
    await cdp("Page.enable");
    await cdp("Runtime.enable");
    const t0 = performance.now();
    await cdp("Page.navigate", { url: `http://127.0.0.1:${port}/` });
    await wait(`Array.from(document.querySelectorAll("button")).some(b => b.textContent?.trim() === "Run to end" && !b.disabled)`);
    const loadMs = performance.now() - t0;

    const runTimes = [];
    for (let i = 0; i < 3; i++) {
      if (i > 0) {
        await ev(`Array.from(document.querySelectorAll("button")).find(b => b.textContent?.trim() === "Reset")?.click()`);
        await wait(`Array.from(document.querySelectorAll("button")).some(b => b.textContent?.trim() === "Run to end" && !b.disabled)`);
      }
      const tr0 = performance.now();
      await ev(`Array.from(document.querySelectorAll("button")).find(b => b.textContent?.trim() === "Run to end")?.click()`);
      await wait(`document.body.innerText.includes("379") && document.body.innerText.includes("day 5.0 of 5.0")`);
      runTimes.push(performance.now() - tr0);
    }
    return { loadMs: Math.round(loadMs), runToEndMedianMs: Math.round(median(runTimes)), runTimes: runTimes.map(Math.round) };
  } finally {
    ws.close();
    chrome.kill("SIGKILL");
    server.close();
  }
}

const rustBrowser = rustRoot ? await benchBrowser(join(rustRoot, "web/dist"), "rust") : null;
const bamlBrowser = await benchBrowser(join(bamlRoot, "web/dist"), "baml");

const report = {
  runtime: {
    ...(rust5d ? {
      rustWasm5d: { ...rust5d, eventsPerSec: Math.round(rust5d.events / (rust5d.medianMs / 1000)) },
      rustWasm5dSliced: { ...rust5dSliced, eventsPerSec: Math.round(rust5dSliced.events / (rust5dSliced.medianMs / 1000)) },
      rustWasm30d: { ...rust30d, eventsPerSec: Math.round(rust30d.events / (rust30d.medianMs / 1000)) },
    } : {}),
    bamlVm5d: { ...bamlVm5d, events: bamlNode5d.events, eventsPerSec: Math.round(bamlNode5d.events / (bamlVm5d.medianMs / 1000)) },
    bamlVm30d: { ...bamlVm30d, events: bamlNode30d.events, eventsPerSec: Math.round(bamlNode30d.events / (bamlVm30d.medianMs / 1000)) },
    bamlNode5d: { ...bamlNode5d, eventsPerSec: Math.round(bamlNode5d.events / (bamlNode5d.medianMs / 1000)) },
    bamlNode5dSliced: { ...bamlNode5dSliced, eventsPerSec: Math.round(bamlNode5dSliced.events / (bamlNode5dSliced.medianMs / 1000)) },
    bamlNode30d: { ...bamlNode30d, eventsPerSec: Math.round(bamlNode30d.events / (bamlNode30d.medianMs / 1000)) },
  },
  browser: { ...(rustBrowser ? { rustBrowser } : {}), bamlBrowser },
  sizes: {
    ...(rustWasmSz ? { rustWasmSz, rustGlueSz, rustDistSz } : {}),
    bamlWasmSz,
    bamlBytecodeSz,
    bamlDistSz,
  },
  toolchainMs: { bamlCheckMs, bamlTestMs, bamlGenMs },
};

console.log(JSON.stringify(report, null, 2));
