# Rust/Wasm vs BAML 0.26 Efficiency Comparison

Reproduce after building (`(cd bench/node && npm ci) && (cd web && npm ci && npm run build && npm test)`):

```sh
# BAML-only benchmarks (native VM, Node CFFI, bundle sizes, toolchain, browser)
node scripts/benchmark.mjs

# Full side-by-side comparison against a built checkout of rick-learns/factorysim
RUST_FACTORYSIM_DIR=/path/to/factorysim node scripts/benchmark.mjs
```

Optional overrides: `BAML_BIN` (defaults to `~/.baml/bin/baml` or `baml` on `PATH`) and `CHROME_BIN` (auto-discovered on `PATH`; browser timings are skipped if no Chromium/Chrome binary is present).

All measurements were taken on the same host (`x86_64` Linux, Node `v24.21.0`, BAML `0.26.0`, Chromium 1248 headless) using the exact same `fixtures/agentic-factory.json` scenario. Both engines produce **bit-for-bit identical** JSON snapshots (`fixtures/agentic-factory.expected.json`), including IEEE-754 floating-point tails (e.g., `ci.cost = 172.00000000000136`, `costPerShipped = 54.5459249486954`).

---

## 1. Execution Throughput & Latency

| Workload | Rust WASM (Node) | BAML 0.26 Native VM | BAML 0.26 Node CFFI | Relative (BAML vs Rust) |
|---|---:|---:|---:|---:|
| **5-day baseline** (2,949 events, whole run) | **0.67 ms** (4.40M ev/s) | 38.15 ms (77.3k ev/s) | 39.10 ms (75.4k ev/s) | **57–58× slower** |
| **30-day run** (17,715 events, whole run) | **2.49 ms** (7.10M ev/s) | 226.78 ms (78.1k ev/s) | 222.32 ms (79.7k ev/s) | **89–91× slower** |
| **5-day sliced playback** (`t += 13.7`, `maxEvents = 50`, ~526 boundary crossings) | **0.56 ms** (5.24M ev/s) | — | 140.80 ms (20.9k ev/s) | **250× slower** |

### Optimization impact inside BAML (5-limb PCG64 + cached sort)

| BAML Engine Revision | 5-day Median (Native VM) | Throughput | Gain |
|---|---:|---:|---:|
| Initial `bigint` `Pcg64Mcg` port | 47.7 ms | 61.8k ev/s | baseline |
| 5-limb 26-bit `int` `Pcg64Mcg` + `M²` skip + cached lead-time sort | **38.1 ms** | **77.3k ev/s** | **−20.1% latency (+25% throughput)** |

Why the gap vs Rust?
- **Bytecode interpretation (`BexVM`) vs native/WASM AOT:** BAML 0.26.0 compiles `.baml` to bytecode interpreted inside its Rust VM (`bex_vm`). Even after eliminating `bigint` heap allocations from the RNG, every heap sift, loop iteration, and field read executes VM opcodes rather than LLVM-optimized machine/WASM instructions.
- **Boundary crossing cost:** `@boundaryml/baml-bridge` serializes arguments and return values over a protobuf CFFI envelope (~0.19 ms/call in the sliced benchmark), whereas `wasm-bindgen` passes scalar arguments directly as WASM `f64`/`i32` registers. In real UI playback (`requestAnimationFrame` at 60 FPS), each frame only makes 2–3 calls (`advanceTo`, `snapshot`, `finished`), so the boundary cost is < 1 ms/frame.

---

## 2. Browser End-to-End Performance (Headless Chromium)

Measured serving the production `web/dist` bundle locally on `127.0.0.1`:

| Metric | Rust/Wasm `web/dist` | BAML 0.26 `web/dist` | Ratio |
|---|---:|---:|---:|
| Cold load → engine ready | **323 ms** | 1,111 ms | 3.4× slower |
| "Run to end" click → DOM rendered (median of 3) | **14 ms** | 113 ms | 8.1× slower |
| Console errors / page exceptions | 0 | 0 | Equal |

Despite being ~60× slower in raw event throughput, interactive 5-day runs in the browser complete in **~113 ms** — fast enough that dragging, editing, pinning baselines, and live playback feel responsive. Very large horizons or 5M-event runaway budgets, however, would take ~60+ seconds in BAML vs < 1 second in Rust.

---

## 3. Bundle & Artifact Footprint

| Artifact | Rust/Wasm (raw / gzip) | BAML 0.26 (raw / gzip) | Ratio (gzip) |
|---|---:|---:|---:|
| Engine `.wasm` binary | **299.7 KB / 90.3 KB** | 14,599.7 KB / 4,186.1 KB | **46.3× larger** |
| Engine JS glue / inlined bytecode | **11.4 KB / 2.9 KB** | 1,661.5 KB / 1,082.3 KB | **368× larger** |
| Full `web/dist` static site | **822.1 KB / 257.2 KB** | 17,570.4 KB / 5,616.0 KB | **21.8× larger** |

Why the size difference?
- `@boundaryml/baml-bridge-web` ships the complete general-purpose BAML runtime VM + stdlib (JSON, YAML, TOML, CSV, regex, crypto, HTTP, AI/LLM clients, reflection, tracing) in `bridge_web_core_bg.wasm` (14.6 MB raw / 4.19 MB gzip), plus the full compiled project + stdlib bytecode blob (`_inlinedbaml.ts`, 1.66 MB raw / 1.08 MB gzip).
- Rust + `wasm-bindgen` tree-shakes and LTO-strips the binary down to only the 921-line simulator.

---

## 4. Codebase & Toolchain Ergonomics

| Dimension | Rust/Wasm | BAML 0.26 |
|---|---|---|
| Engine source LOC | **921 LOC** (`crates/factory-sim` + `factory-wasm`) | 1,347 LOC (`baml_src/*.baml`, excl. tests) |
| Extra code needed in port | Uses `std::collections::BinaryHeap`, `VecDeque`, `rand_pcg` | Hand-written `EventHeap` + `IntQueue` (122 LOC) and 5-limb `Pcg64Mcg` (141 LOC) |
| External engine dependencies | 6 crates (`serde`, `serde_json`, `rand_core`, `rand_pcg`, `wasm-bindgen`, `serde-wasm-bindgen`) | **0 external dependencies** (pure BAML stdlib) |
| Tests | 14 tests (341 LOC) | **19 tests** (369 LOC) |
| Typecheck (`baml check`) | — | **0.78 s** |
| Full test suite (`baml test`) | — | **1.18 s** |
| Multi-target SDK codegen (`baml generate`) | Requires `wasm32` target + exact pinned `wasm-bindgen-cli 0.2.129` | **1.65 s** for both `typescript/web` and `typescript/node` (also supports Python, Go, Rust, Swift, Java, C#, C++) |
| Built-in code quality analysis | External (`clippy`) | Built-in `baml codequality --functions` + `baml fmt` |

## Bottom Line

- **When BAML wins:** Rapid multi-language SDK generation from one source of truth, sub-second typechecking/testing, zero external dependency setup, built-in JSON/schema/testing/tracing, and agent/LLM workflows where network I/O dominates CPU by orders of magnitude.
- **When Rust/Wasm wins:** Pure CPU-bound discrete-event simulation, tight numeric hot loops, parameter sweeps, high-frequency JS↔engine boundary calls, and lightweight browser bundles (< 300 KB gzip vs 5.6 MB gzip).
