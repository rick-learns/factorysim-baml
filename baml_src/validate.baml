const MAX_U32 = 4_294_967_295;

function format_validation_error(err: ValidationError) -> string {
    let target = err.target;
    if (target != null) {
        `${target}: ${err.message}`
    } else {
        err.message
    }
}

function is_u32(n: int) -> bool {
    n >= 0 && n <= MAX_U32
}

function in_closed_range(val: float, lo: float, hi: float) -> bool {
    val.is_finite() && val >= lo && val <= hi
}

function push_error(errors: ValidationError[], target: string?, message: string) -> void {
    errors.push(ValidationError {
        target: target,
        message: message,
    });
}

function validate_scenario_bounds(s: Scenario, errors: ValidationError[]) -> void {
    let model_ver = s.modelVersion ?? MODEL_VERSION;
    if (model_ver != MODEL_VERSION) {
        push_error(
            errors,
            null,
            `scenario is for model version ${model_ver}, this engine is version ${MODEL_VERSION}`,
        );
    }

    if (!is_u32(s.seed)) {
        push_error(errors, null, "seed must be between 0 and 4294967295");
    }

    if (!is_u32(s.maxRework)) {
        push_error(errors, null, "max rework must be between 0 and 4294967295");
    }

    if (
        !(
            s.horizonMinutes.is_finite()
                && s.horizonMinutes > 0.0
                && s.horizonMinutes <= MAX_HORIZON_MINUTES
        )
    ) {
        push_error(errors, null, "horizon must be between 0 and 525600 minutes");
    }

    if (!(s.arrivalIntervalMinutes.is_finite() && s.arrivalIntervalMinutes >= 1.0 / 60.0)) {
        push_error(errors, null, "arrival interval must be at least one second");
    }

    let wip_limit = s.wipLimit;
    if (wip_limit != null && (wip_limit <= 0 || wip_limit > MAX_U32)) {
        push_error(
            errors,
            null,
            "WIP limit must be at least 1 (leave it empty for no limit)",
        );
    }
}

function validate_station_fields(st: Station, errors: ValidationError[]) -> void {
    if (st.workers <= 0 || st.workers > MAX_U32) {
        push_error(errors, st.id, "needs at least one worker");
    }

    match (st.service) {
        ServiceConstant { minutes: let m } => {
            if (!in_closed_range(m, 0.0, MAX_HORIZON_MINUTES)) {
                push_error(
                    errors,
                    st.id,
                    "service time must be between 0 and the max horizon",
                );
            }
        },
        ServiceTriangular {
            min: let lo,
            mode: let md,
            max: let hi,
        } => {
            if (
                !(
                    lo.is_finite()
                        && md.is_finite()
                        && hi.is_finite()
                        && lo >= 0.0
                        && lo <= md
                        && md <= hi
                        && hi <= MAX_HORIZON_MINUTES
                )
            ) {
                push_error(
                    errors,
                    st.id,
                    "service time needs 0 ≤ min ≤ most likely ≤ max",
                );
            }
        },
    }

    if (!in_closed_range(st.defectRate ?? 0.0, 0.0, 1.0)) {
        push_error(errors, st.id, "defect rate must be between 0 and 1");
    }
    if (!in_closed_range(st.detectionRate ?? 0.0, 0.0, 1.0)) {
        push_error(errors, st.id, "detection rate must be between 0 and 1");
    }

    let cost_per_task = st.costPerTask ?? 0.0;
    if (!(cost_per_task.is_finite() && cost_per_task >= 0.0)) {
        push_error(errors, st.id, "cost per task must be zero or more");
    }
    let cost_per_hour = st.costPerHour ?? 0.0;
    if (!(cost_per_hour.is_finite() && cost_per_hour >= 0.0)) {
        push_error(errors, st.id, "cost per hour must be zero or more");
    }
}

function register_route(
    routes: map<string, string>,
    from_id: string,
    to_id: string,
    kind_label: string,
    errors: ValidationError[],
) -> void {
    if (routes.has(from_id)) {
        push_error(errors, from_id, `has more than one ${kind_label} route`);
    }
    routes.set(from_id, to_id);
}

function validate_pass_cycles(
    stations: Station[],
    pass_out: map<string, string>,
    errors: ValidationError[],
) -> void {
    // Kahn/indegree pruning: nodes that can never reach indegree 0 are either in
    // a pass cycle or downstream of one. Wait: a node downstream of a cycle
    // still drains if it exits! Outdegree pruning (reverse Kahn) removes every
    // node that reaches a shipping station, leaving ONLY true pass-cycle nodes
    // and nodes feeding into them; to match Rust's exact per-cycle-member
    // reporting, trace only the surviving nodes.
    let indegree: map<string, int> = {};
    for (let st in stations) {
        indegree.set(st.id, 0);
    }
    for (let st in stations) {
        let next = pass_out.get(st.id);
        if (next != null) {
            indegree.set(next, (indegree.get(next) ?? 0) + 1);
        }
    }

    let queue: string[] = [];
    for (let st in stations) {
        if ((indegree.get(st.id) ?? 0) == 0) {
            queue.push(st.id);
        }
    }

    let head = 0;
    while (head < queue.length()) {
        let cur = queue[head];
        head += 1;
        let next = pass_out.get(cur);
        if (next != null) {
            let deg = (indegree.get(next) ?? 0) - 1;
            indegree.set(next, deg);
            if (deg == 0) {
                queue.push(next);
            }
        }
    }

    // Any node with remaining indegree > 0 that still has a pass edge is either
    // on a cycle or downstream of a cycle. Because every node has outdegree <= 1,
    // a node with indegree > 0 has no upstream entry from outside cycles; walking
    // from it returns to itself iff it is on a cycle.
    for (let st in stations) {
        if ((indegree.get(st.id) ?? 0) <= 0) {
            continue;
        }
        let next = pass_out.get(st.id);
        if (next == null) {
            continue;
        }
        // Only cycle members have another cycle member pointing to them; since
        // outdegree <= 1, every non-pruned node with a pass_out is on a cycle!
        push_error(
            errors,
            st.id,
            "pass routes form a loop, so work would never ship",
        );
    }
}

function validate_scenario(s: Scenario) -> ValidationError[] {
    let errors: ValidationError[] = [];
    validate_scenario_bounds(s, errors);

    let index: map<string, int> = {};
    let si = 0;
    for (let st in s.stations) {
        if (index.has(st.id)) {
            push_error(errors, st.id, "duplicate station id");
        }
        index.set(st.id, si);
        si += 1;
        validate_station_fields(st, errors);
    }

    if (!index.has(s.entry)) {
        push_error(errors, null, `entry station '${s.entry}' does not exist`);
    }

    let edge_ids: map<string, bool> = {};
    let pass_out: map<string, string> = {};
    let rework_out: map<string, string> = {};

    for (let e in s.edges) {
        if (edge_ids.has(e.id)) {
            push_error(errors, e.id, "duplicate edge id");
        }
        edge_ids.set(e.id, true);

        if (!index.has(e.from) || !index.has(e.to)) {
            push_error(errors, e.id, "connects to a station that does not exist");
            continue;
        }

        if (e.kind == "pass") {
            register_route(pass_out, e.from, e.to, "pass", errors);
        } else {
            register_route(rework_out, e.from, e.to, "rework", errors);
        }
    }

    for (let st in s.stations) {
        if ((st.detectionRate ?? 0.0) > 0.0 && !rework_out.has(st.id)) {
            push_error(
                errors,
                st.id,
                "catches defects but has no rework route to send them back",
            );
        }
    }

    validate_pass_cycles(s.stations, pass_out, errors);
    errors
}
