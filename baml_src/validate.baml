function format_validation_error(err: ValidationError) -> string {
    let target = err.target;
    if (target != null) {
        `${target}: ${err.message}`
    } else {
        err.message
    }
}

function validate_scenario(s: Scenario) -> ValidationError[] {
    let errors: ValidationError[] = [];

    let model_ver = s.modelVersion ?? MODEL_VERSION;
    if (model_ver != MODEL_VERSION) {
        errors.push(ValidationError {
            target: null,
            message: `scenario is for model version ${model_ver}, this engine is version ${MODEL_VERSION}`,
        });
    }

    if (
        !(
            s.horizonMinutes.is_finite()
                && s.horizonMinutes > 0.0
                && s.horizonMinutes <= MAX_HORIZON_MINUTES
        )
    ) {
        errors.push(ValidationError {
            target: null,
            message: "horizon must be between 0 and 525600 minutes",
        });
    }

    if (!(s.arrivalIntervalMinutes.is_finite() && s.arrivalIntervalMinutes >= 1.0 / 60.0)) {
        errors.push(ValidationError {
            target: null,
            message: "arrival interval must be at least one second",
        });
    }

    let wip_limit = s.wipLimit;
    if (wip_limit != null && wip_limit <= 0) {
        errors.push(ValidationError {
            target: null,
            message: "WIP limit must be at least 1 (leave it empty for no limit)",
        });
    }

    let index: map<string, int> = {};
    let si = 0;
    for (let st in s.stations) {
        if (index.has(st.id)) {
            errors.push(ValidationError {
                target: st.id,
                message: "duplicate station id",
            });
        }
        index.set(st.id, si);
        si += 1;

        if (st.workers <= 0) {
            errors.push(ValidationError {
                target: st.id,
                message: "needs at least one worker",
            });
        }

        match (st.service) {
            ServiceConstant { minutes: let m } => {
                if (!(m.is_finite() && m >= 0.0 && m <= MAX_HORIZON_MINUTES)) {
                    errors.push(ValidationError {
                        target: st.id,
                        message: "service time must be between 0 and the max horizon",
                    });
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
                    errors.push(ValidationError {
                        target: st.id,
                        message: "service time needs 0 ≤ min ≤ most likely ≤ max",
                    });
                }
            },
        }

        let defect_rate = st.defectRate ?? 0.0;
        if (!(defect_rate.is_finite() && defect_rate >= 0.0 && defect_rate <= 1.0)) {
            errors.push(ValidationError {
                target: st.id,
                message: "defect rate must be between 0 and 1",
            });
        }

        let detection_rate = st.detectionRate ?? 0.0;
        if (!(detection_rate.is_finite() && detection_rate >= 0.0 && detection_rate <= 1.0)) {
            errors.push(ValidationError {
                target: st.id,
                message: "detection rate must be between 0 and 1",
            });
        }

        let cost_per_task = st.costPerTask ?? 0.0;
        if (!(cost_per_task.is_finite() && cost_per_task >= 0.0)) {
            errors.push(ValidationError {
                target: st.id,
                message: "cost per task must be zero or more",
            });
        }

        let cost_per_hour = st.costPerHour ?? 0.0;
        if (!(cost_per_hour.is_finite() && cost_per_hour >= 0.0)) {
            errors.push(ValidationError {
                target: st.id,
                message: "cost per hour must be zero or more",
            });
        }
    }

    if (!index.has(s.entry)) {
        errors.push(ValidationError {
            target: null,
            message: `entry station '${s.entry}' does not exist`,
        });
    }

    let edge_ids: map<string, bool> = {};
    let pass_out: map<string, string> = {};
    let rework_out: map<string, string> = {};

    for (let e in s.edges) {
        if (edge_ids.has(e.id)) {
            errors.push(ValidationError {
                target: e.id,
                message: "duplicate edge id",
            });
        }
        edge_ids.set(e.id, true);

        if (!index.has(e.from) || !index.has(e.to)) {
            errors.push(ValidationError {
                target: e.id,
                message: "connects to a station that does not exist",
            });
            continue;
        }

        if (e.kind == "pass") {
            if (pass_out.has(e.from)) {
                errors.push(ValidationError {
                    target: e.from,
                    message: "has more than one pass route",
                });
            }
            pass_out.set(e.from, e.to);
        } else {
            if (rework_out.has(e.from)) {
                errors.push(ValidationError {
                    target: e.from,
                    message: "has more than one rework route",
                });
            }
            rework_out.set(e.from, e.to);
        }
    }

    for (let st in s.stations) {
        let det = st.detectionRate ?? 0.0;
        if (det > 0.0 && !rework_out.has(st.id)) {
            errors.push(ValidationError {
                target: st.id,
                message: "catches defects but has no rework route to send them back",
            });
        }
    }

    for (let st in s.stations) {
        let seen: string[] = [st.id];
        let at = st.id;
        while (true) {
            let next = pass_out.get(at);
            if (next == null) {
                break;
            }
            if (seen.includes(next)) {
                if (next == st.id) {
                    errors.push(ValidationError {
                        target: st.id,
                        message: "pass routes form a loop, so work would never ship",
                    });
                }
                break;
            }
            seen.push(next);
            at = next;
        }
    }

    errors
}
