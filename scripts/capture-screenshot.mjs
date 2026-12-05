#!/usr/bin/env node
// Drives headless Chromium over CDP (zero external npm deps) to verify the
// built BAML-powered web app end-to-end and capture proof screenshots.
import { createServer } from "node:http";
import { spawn, spawnSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync, existsSync } from "node:fs";
import { homedir } from "node:os";
import { extname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(fileURLToPath(new URL("..", import.meta.url)));
const distDir = join(root, "web", "dist");
const docsDir = join(root, "docs");
mkdirSync(docsDir, { recursive: true });

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".wasm": "application/wasm",
  ".json": "application/json; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
};

function findChrome() {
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
  throw new Error("No Chromium/Chrome binary found. Set CHROME_BIN to your browser executable.");
}
const chromeBin = findChrome();

const server = createServer((req, res) => {
  const urlPath = (req.url || "/").split("?")[0];
  const rel = urlPath === "/" ? "index.html" : urlPath.replace(/^\/+/, "");
  const filePath = join(distDir, rel);
  if (!existsSync(filePath)) {
    res.writeHead(404);
    res.end("not found");
    return;
  }
  const mime = MIME[extname(filePath)] ?? "application/octet-stream";
  res.writeHead(200, { "Content-Type": mime });
  res.end(readFileSync(filePath));
});

await new Promise((r) => server.listen(0, "127.0.0.1", r));
const { port } = server.address();
const baseUrl = `http://127.0.0.1:${port}/`;

const chrome = spawn(
  chromeBin,
  [
    "--headless=new",
    "--remote-debugging-port=0",
    "--no-sandbox",
    "--disable-dev-shm-usage",
    "--window-size=1600,960",
    "--force-device-scale-factor=2",
    "about:blank",
  ],
  { stdio: ["ignore", "pipe", "pipe"] },
);

const wsUrl = await new Promise((resolveUrl, rejectUrl) => {
  let stderr = "";
  const timer = setTimeout(() => rejectUrl(new Error("Timed out waiting for Chrome DevTools WS:\n" + stderr)), 15000);
  chrome.stderr.on("data", (chunk) => {
    stderr += chunk.toString();
    const m = stderr.match(/DevTools listening on (ws:\/\/[^\s]+)/);
    if (m) {
      clearTimeout(timer);
      resolveUrl(m[1]);
    }
  });
  chrome.on("exit", (code) => {
    clearTimeout(timer);
    rejectUrl(new Error(`Chrome exited early (${code}):\n${stderr}`));
  });
});

// Get the page target WS URL
const debugOrigin = wsUrl.replace(/^ws:\/\//, "http://").replace(/\/devtools\/.*$/, "");
const targets = await (await fetch(`${debugOrigin}/json/list`)).json();
const pageTarget = targets.find((t) => t.type === "page") ?? targets[0];
const ws = new WebSocket(pageTarget.webSocketDebuggerUrl);

await new Promise((r, j) => {
  ws.addEventListener("open", r, { once: true });
  ws.addEventListener("error", j, { once: true });
});

let msgId = 0;
const pending = new Map();
const errors = [];

ws.addEventListener("message", (ev) => {
  const msg = JSON.parse(ev.data.toString());
  if (msg.id && pending.has(msg.id)) {
    const { resolve: res, reject: rej } = pending.get(msg.id);
    pending.delete(msg.id);
    if (msg.error) rej(new Error(JSON.stringify(msg.error)));
    else res(msg.result);
  } else if (msg.method === "Runtime.exceptionThrown") {
    errors.push(`PAGE EXCEPTION: ${JSON.stringify(msg.params.exceptionDetails)}`);
  } else if (msg.method === "Runtime.consoleAPICalled" && msg.params.type === "error") {
    errors.push(`CONSOLE ERROR: ${msg.params.args.map((a) => a.value ?? a.description).join(" ")}`);
  }
});

function cdp(method, params = {}) {
  const id = ++msgId;
  return new Promise((res, rej) => {
    pending.set(id, { resolve: res, reject: rej });
    ws.send(JSON.stringify({ id, method, params }));
  });
}

async function evalJs(expression) {
  const r = await cdp("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) {
    throw new Error(`Eval error: ${JSON.stringify(r.exceptionDetails)}`);
  }
  return r.result?.value;
}

async function waitFor(predicateJs, timeoutMs = 20000) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const ok = await evalJs(predicateJs);
    if (ok) return true;
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`Timed out waiting for: ${predicateJs}`);
}

try {
  await cdp("Page.enable");
  await cdp("Runtime.enable");
  await cdp("Emulation.setDeviceMetricsOverride", {
    width: 1680,
    height: 960,
    deviceScaleFactor: 2,
    mobile: false,
  });

  const t0 = performance.now();
  await cdp("Page.navigate", { url: baseUrl });
  await waitFor(`Array.from(document.querySelectorAll("button")).some(b => b.textContent?.trim() === "Run to end" && !b.disabled)`);
  const loadMs = performance.now() - t0;

  // Give React Flow fitView a beat to settle
  await new Promise((r) => setTimeout(r, 400));

  // Click "Run to end" and measure UI round-trip
  const tRun0 = performance.now();
  await evalJs(`Array.from(document.querySelectorAll("button")).find(b => b.textContent?.trim() === "Run to end")?.click()`);
  await waitFor(`document.body.innerText.includes("379") && document.body.innerText.includes("day 5.0 of 5.0")`);
  const runToEndMs = performance.now() - tRun0;

  await new Promise((r) => setTimeout(r, 350));
  const summaryText = await evalJs(`document.body.innerText`);
  if (!summaryText.includes("379") || !summaryText.includes("Code review")) {
    throw new Error("Expected golden metrics not found in DOM:\n" + summaryText);
  }

  const shot1 = await cdp("Page.captureScreenshot", { format: "png" });
  const shot1Path = join(docsDir, "screenshot-baml-run.png");
  writeFileSync(shot1Path, Buffer.from(shot1.data, "base64"));

  // Pin baseline, select Code review, bump workers to 2, run to end, capture compare screenshot!
  await evalJs(`Array.from(document.querySelectorAll("button")).find(b => b.textContent?.trim() === "Pin baseline")?.click()`);
  await waitFor(`document.body.innerText.includes("Clear baseline")`);

  // Click the Code review node on canvas using real CDP pointer events
  const box = await evalJs(`(() => {
    const node = Array.from(document.querySelectorAll(".react-flow__node")).find(n => n.textContent?.includes("Code review"));
    if (!node) return null;
    const r = node.getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  })()`);
  if (!box) throw new Error("Code review node not found");
  await cdp("Input.dispatchMouseEvent", { type: "mousePressed", x: box.x, y: box.y, button: "left", clickCount: 1 });
  await cdp("Input.dispatchMouseEvent", { type: "mouseReleased", x: box.x, y: box.y, button: "left", clickCount: 1 });
  await waitFor(`document.querySelector(".side input[value='Code review']") !== null || document.querySelector(".side")?.textContent?.includes("Workers")`);

  // Change Workers input from 1 to 2 using React-compatible native setter
  await evalJs(`(() => {
    const labels = Array.from(document.querySelectorAll(".side label"));
    const wLabel = labels.find(l => l.textContent?.includes("Workers"));
    const input = wLabel?.querySelector("input");
    if (!input) throw new Error("Workers input not found");
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
    setter.call(input, "2");
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
  })()`);
  await waitFor(`Array.from(document.querySelectorAll("button")).some(b => b.textContent?.trim() === "Run to end" && !b.disabled)`);

  await evalJs(`Array.from(document.querySelectorAll("button")).find(b => b.textContent?.trim() === "Run to end")?.click()`);
  await waitFor(`document.body.innerText.includes("438") && document.body.innerText.includes("day 5.0 of 5.0")`);
  // Wait for baseline-pinned toast to fade so the charts are unobstructed
  await waitFor(`document.querySelector(".toast") === null`, 5000).catch(() => {});
  await new Promise((r) => setTimeout(r, 200));

  const shot2 = await cdp("Page.captureScreenshot", { format: "png" });
  const shot2Path = join(docsDir, "screenshot-baml-compare.png");
  writeFileSync(shot2Path, Buffer.from(shot2.data, "base64"));

  console.log(JSON.stringify({
    ok: true,
    loadMs: Math.round(loadMs),
    runToEndMs: Math.round(runToEndMs),
    screenshots: [shot1Path, shot2Path],
    errors,
  }, null, 2));

  if (errors.length > 0) {
    process.exitCode = 1;
  }
} finally {
  ws.close();
  chrome.kill("SIGKILL");
  server.close();
}
