# factorysim-baml

Port of [`rick-learns/factorysim`](https://github.com/rick-learns/factorysim) — a deterministic discrete-event software factory simulator — from **Rust + wasm-bindgen** to the **BAML language (`0.26.0`)**, running in the browser via `@boundaryml/baml-bridge-web`.

No LLMs at runtime: the entire simulation model, graph validator, binary min-heap, amortized O(1) FIFO queue, and 128-bit `Pcg64Mcg` RNG are implemented purely in `.baml` and produce **bit-for-bit identical** results to the original Rust engine (`fixtures/agentic-factory.expected.json`).

![Baseline run powered by BAML 0.26](docs/screenshot-baml-run.png)

![Interactive baseline comparison powered by BAML 0.26](docs/screenshot-baml-compare.png)

## Quick start

Requires [BAML 0.26.0](https://boundaryml.com) (`curl -fsSL https://pkg.boundaryml.com/install.sh | sh`) and Node 24+.

```sh
# Type-check, format-check, and run all 19 native BAML unit + golden tests
baml check
baml test

# Install JS deps for the Node bridge and React editor, build, and run the golden parity test
(cd bench/node && npm ci)
(cd web && npm ci && npm run build && npm test)

# Start dev server
cd web && npm run dev
```

## Project layout

```
baml.toml                BAML project manifest (typescript/web + typescript/node generators)
baml_src/
  model.baml             Wire types (Scenario, Station, Edge, Snapshot, Series, ValidationError)
  rng.baml               Bit-exact Pcg64Mcg using 5x 26-bit int limbs + M^2 draw skipping
  heap.baml              Binary min-heap ordered by (time, seq) + amortized O(1) IntQueue
  validate.baml          Scenario & graph validator (u32 bounds, Kahn indegree cycle detection)
  engine.baml            Discrete-event Sim engine, triangular/constant sampling, cached percentiles
  api.baml               Exported handle-based SDK API + CLI benchmark entrypoints
  tests.baml             19 tests (full port of Rust engine tests + golden + RNG parity tests)
fixtures/                Bundled agentic factory template + bit-exact Rust golden snapshot
web/                     React + React Flow editor wired to BAML typescript/web WASM bridge
scripts/
  benchmark.mjs          Reproducible Rust/Wasm vs BAML benchmark suite
  capture-screenshot.mjs Headless Chromium CDP verification & screenshot capture
docs/                    Live screenshots of the BAML-powered web app
BENCHMARKS.md            Full Rust/Wasm vs BAML 0.26 efficiency comparison
```

## Efficiency summary (Rust/Wasm vs BAML 0.26)

See [BENCHMARKS.md](BENCHMARKS.md) for methodology, full tables, and reproduction steps.

| Metric | Rust/Wasm | BAML 0.26 | Ratio |
|---|---:|---:|---:|
| 5-day run (2,949 events, Node) | **0.67 ms** (4.40M ev/s) | 38.1 ms VM / 39.1 ms Node (75–77k ev/s) | ~58× slower |
| 30-day run (17,715 events, Node) | **2.49 ms** (7.10M ev/s) | 222–227 ms (78–80k ev/s) | ~89× slower |
| Sliced playback (526 FFI calls) | **0.56 ms** | 140.8 ms | ~250× slower |
| Browser cold load + WASM init | **323 ms** | 1,111 ms | 3.4× slower |
| Browser "Run to end" click → DOM | **14 ms** | 113 ms | 8.1× slower |
| Engine WASM size (raw / gzip) | **300 KB / 90 KB** | 14.6 MB / 4.19 MB | 46× larger gzip |
| Total `web/dist` (raw / gzip) | **822 KB / 257 KB** | 17.6 MB / 5.62 MB | 21.8× larger gzip |
| Engine source LOC | **921 LOC** (4 crates) | 1,347 LOC (0 deps) | 1.46× more LOC |
| Golden parity (`agentic-factory`) | Exact | **Bit-for-bit exact** | 100% match |

## License

MIT, see [LICENSE](LICENSE).
