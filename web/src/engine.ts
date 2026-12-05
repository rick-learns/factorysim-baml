import type { Scenario, Series, Snapshot, ValidationError } from "./types";

type BamlSdk = typeof import("./baml_sdk/index.js");

let sdk: BamlSdk | null = null;
let ready: Promise<BamlSdk> | null = null;

function requireSdk(): BamlSdk {
  if (!sdk) {
    throw new Error("BAML engine not initialized; await loadEngine() first.");
  }
  return sdk;
}

export function loadEngine(): Promise<unknown> {
  ready ??= import("./baml_sdk/index.js").then((mod) => {
    sdk = mod;
    return mod;
  });
  return ready;
}

export function validate(scenario: Scenario): ValidationError[] {
  const errs = requireSdk().validate_sync(JSON.stringify(scenario));
  return errs.map((e) => ({ target: e.target ?? null, message: e.message }));
}

/** Thin typed wrapper backed by the BAML engine handle registry; call `free()` when replacing it. */
export class Run {
  private handle: number;
  private freed = false;

  constructor(scenario: Scenario) {
    this.handle = requireSdk().sim_create_sync(JSON.stringify(scenario));
  }

  advanceTo(minutes: number, maxEvents: number): number {
    return requireSdk().sim_advance_to_sync(this.handle, minutes, maxEvents);
  }

  runToEnd(): void {
    requireSdk().sim_run_to_end_sync(this.handle);
  }

  get finished(): boolean {
    return requireSdk().sim_finished_sync(this.handle);
  }

  snapshot(): Snapshot {
    return requireSdk().sim_snapshot_sync(this.handle) as unknown as Snapshot;
  }

  series(): Series {
    return requireSdk().sim_series_sync(this.handle) as unknown as Series;
  }

  free(): void {
    if (this.freed) return;
    this.freed = true;
    requireSdk().sim_free_sync(this.handle);
  }
}
