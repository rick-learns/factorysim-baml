class SimRegistry {
    next_id: int,
    sims: map<int, Sim>,

    function create() -> SimRegistry {
        let empty: map<int, Sim> = {};
        SimRegistry {
            next_id: 1,
            sims: empty,
        }
    }
}

const SIM_REGISTRY = SimRegistry.create();

function parse_scenario_json(scenario_json: string) -> Scenario throws InvalidScenario {
    baml.json.decode<Scenario>(scenario_json) catch (e) {
        baml.json.ParseError => throw InvalidScenario {
            message: `invalid scenario JSON: ${e.message}`,
        },
        baml.json.DecodeError => throw InvalidScenario {
            message: `invalid scenario JSON: ${e.message}`,
        },
    }
}

function get_sim(handle: int) -> Sim throws InvalidHandle {
    let sim = SIM_REGISTRY.sims.get(handle);
    if (sim == null) {
        throw InvalidHandle {
            message: `unknown simulation handle ${handle}`,
        };
    }
    sim
}

function model_version() -> int {
    MODEL_VERSION
}

function validate(scenario_json: string) -> ValidationError[] {
    let parsed = parse_scenario_json(scenario_json) catch (e) {
        InvalidScenario => {
            return [
                ValidationError {
                    target: null,
                    message: e.message,
                },
            ];
        },
    };
    validate_scenario(parsed)
}

function sim_create(scenario_json: string) -> int throws InvalidScenario {
    let scenario = parse_scenario_json(scenario_json);
    let sim = Sim.create(scenario);
    let id = SIM_REGISTRY.next_id;
    SIM_REGISTRY.next_id += 1;
    SIM_REGISTRY.sims.set(id, sim);
    id
}

function sim_advance_to(handle: int, minutes: float | int, max_events: int) -> int
    throws InvalidHandle
{
    let sim = get_sim(handle);
    let mins = match (minutes) {
        let m: int => m + 0.0,
        let m: float => m,
    };
    sim.advance_to(mins, max_events)
}

function sim_run_to_end(handle: int) -> void throws InvalidHandle {
    let sim = get_sim(handle);
    sim.run_to_end();
}

function sim_finished(handle: int) -> bool throws InvalidHandle {
    let sim = get_sim(handle);
    sim.finished()
}

function sim_snapshot(handle: int) -> Snapshot throws InvalidHandle {
    let sim = get_sim(handle);
    sim.snapshot()
}

function sim_series(handle: int) -> Series throws InvalidHandle {
    let sim = get_sim(handle);
    sim.series()
}

function sim_free(handle: int) -> void {
    SIM_REGISTRY.sims.delete(handle);
}

function run_scenario_json(scenario_json: string) -> Snapshot throws InvalidScenario {
    let scenario = parse_scenario_json(scenario_json);
    let sim = Sim.create(scenario);
    sim.run_to_end();
    sim.snapshot()
}

function bench_scenario_json(scenario_json: string, iterations: int) -> float
    throws InvalidScenario
{
    let scenario = parse_scenario_json(scenario_json);
    let start = baml.time.Instant.now();
    let i = 0;
    while (i < iterations) {
        let sim = Sim.create(scenario);
        sim.run_to_end();
        let _snap = sim.snapshot();
        i += 1;
    }
    let elapsed_ns = start.elapsed().to_nanoseconds().to_int() catch (e) {
        baml.errors.InvalidArgument => 0,
    };
    (elapsed_ns + 0.0) / 1_000_000.0
}
