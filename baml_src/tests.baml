class FixtureDocument {
    scenario: Scenario,
}

function make_station(id: string, workers: int, service: Service) -> Station {
    Station {
        id: id,
        name: id,
        kind: "agent",
        workers: workers,
        service: service,
        costPerTask: 0.0,
        costPerHour: 0.0,
        defectRate: 0.0,
        detectionRate: 0.0,
    }
}

function make_edge(from: string, to: string, kind: EdgeKind) -> Edge {
    Edge {
        id: `${from}-${to}`,
        from: from,
        to: to,
        kind: kind,
    }
}

function make_constant(minutes: float) -> Service {
    ServiceConstant {
        type: "constant",
        minutes: minutes,
    }
}

function make_triangular(min: float, mode: float, max: float) -> Service {
    ServiceTriangular {
        type: "triangular",
        min: min,
        mode: mode,
        max: max,
    }
}

function make_scenario(stations: Station[], edges: Edge[]) -> Scenario {
    Scenario {
        modelVersion: MODEL_VERSION,
        seed: 7,
        horizonMinutes: 100.0,
        arrivalIntervalMinutes: 10.0,
        wipLimit: null,
        maxRework: 3,
        entry: stations[0].id,
        stations: stations,
        edges: edges,
    }
}

function make_factory(seed: int) -> Scenario {
    let code = make_station("code", 3, make_triangular(20.0, 45.0, 120.0));
    code.defectRate = 0.3;
    code.costPerTask = 2.0;

    let review = make_station("review", 1, make_triangular(5.0, 15.0, 40.0));
    review.detectionRate = 0.6;
    review.costPerHour = 90.0;

    let ci = make_station("ci", 4, make_triangular(8.0, 10.0, 25.0));
    ci.detectionRate = 0.5;

    let s = make_scenario(
        [
            make_station("spec", 1, make_triangular(5.0, 10.0, 30.0)),
            code,
            review,
            ci,
        ],
        [
            make_edge("spec", "code", "pass"),
            make_edge("code", "review", "pass"),
            make_edge("review", "ci", "pass"),
            make_edge("review", "code", "rework"),
            make_edge("ci", "code", "rework"),
        ],
    );
    s.seed = seed;
    s.horizonMinutes = 60.0 * 24.0 * 5.0;
    s.arrivalIntervalMinutes = 18.0;
    s
}

function run_sim(s: Scenario) -> Sim throws InvalidScenario {
    let sim = Sim.create(s);
    sim.run_to_end();
    sim
}

test "constant single station has exact throughput" {
    let sim = run_sim(
        make_scenario([make_station("a", 1, make_constant(5.0))], []),
    );
    let snap = sim.snapshot();
    assert.equal(snap.totals.arrived, 10);
    assert.equal(snap.totals.shipped, 10);
    assert.equal(snap.totals.leadTimeP50Minutes, 5.0);
    assert.approx_equal(snap.stations[0].utilization, 0.5, eps = 1e-9);
    assert.is_true(snap.finished);
}

test "slow station builds a queue" {
    let sim = run_sim(
        make_scenario([make_station("a", 1, make_constant(25.0))], []),
    );
    let snap = sim.snapshot();
    assert.equal(snap.totals.shipped, 4);
    assert.is_true(snap.stations[0].queue > 0);
    assert.equal(snap.totals.wip, snap.totals.arrived - snap.totals.shipped);
}

test "same seed same outcome and different seed differs" {
    let a = run_sim(make_factory(1)).snapshot();
    let b = run_sim(make_factory(1)).snapshot();
    let c = run_sim(make_factory(2)).snapshot();
    assert.equal(a, b);
    assert.is_true(a.totals != c.totals);
}

test "stepping in small slices matches one big run" {
    let whole = run_sim(make_factory(3));
    let sliced = Sim.create(make_factory(3));
    let t = 0.0;
    while (!sliced.finished()) {
        t += 7.5;
        sliced.advance_to(t, 3);
        sliced.advance_to(t, EVENT_BUDGET);
    }
    assert.equal(whole.snapshot(), sliced.snapshot());
    assert.equal(whole.series(), sliced.series());
}

test "wip limit holds extra work in the backlog" {
    let s = make_factory(4);
    s.wipLimit = 5;
    let sim = Sim.create(s);
    let t = 0.0;
    let saw_backlog = false;
    while (!sim.finished()) {
        t += 30.0;
        sim.advance_to(t, EVENT_BUDGET);
        let snap = sim.snapshot();
        assert.is_true(snap.totals.wip <= 5);
        if (snap.totals.backlog > 0) {
            saw_backlog = true;
        }
    }
    assert.is_true(saw_backlog);
    assert.is_true(sim.series().wip.every((w) -> { w <= 5 }));
}

test "caught defects loop until the rework cap then escape" {
    let code = make_station("code", 1, make_constant(1.0));
    code.defectRate = 1.0;
    let review = make_station("review", 1, make_constant(1.0));
    review.detectionRate = 1.0;
    let ci = make_station("ci", 1, make_constant(1.0));
    ci.detectionRate = 1.0;

    let s = make_scenario([code, review, ci], [
        make_edge("code", "review", "pass"),
        make_edge("review", "code", "rework"),
        make_edge("review", "ci", "pass"),
        make_edge("ci", "code", "rework"),
    ]);
    s.horizonMinutes = 1000.0;
    s.arrivalIntervalMinutes = 100.0;
    s.maxRework = 2;

    let snap = run_sim(s).snapshot();
    let t = snap.totals;
    assert.equal(t.shipped, 10);
    assert.equal(t.reworks, 20);
    assert.equal(t.reworkCapHits, 10);
    assert.equal(t.defectsCaught, 30);
    assert.equal(snap.stations[2].caught, 0);
    assert.equal(t.wip, 0);
    assert.equal(t.defectsEscaped, 10);
    assert.equal(snap.stations[0].completed, 30);
    assert.equal(snap.edges[1].moved, 20);
}

test "costs add up" {
    let a = make_station("a", 1, make_constant(30.0));
    a.costPerTask = 1.0;
    a.costPerHour = 10.0;
    let s = make_scenario([a], []);
    s.arrivalIntervalMinutes = 40.0;
    let snap = run_sim(s).snapshot();
    assert.approx_equal(snap.totals.cost, 3.0 + 10.0 * 80.0 / 60.0, eps = 1e-9);
}

test "validation rejects broken graphs but allows rework cycles" {
    assert.equal(validate_scenario(make_factory(1)).length(), 0);

    let s1 = make_factory(1);
    s1.edges.push(make_edge("ci", "spec", "pass"));
    let errs1 = validate_scenario(s1);
    assert.is_true(errs1.some((e) -> { e.message.includes("loop") }));

    let s2 = make_factory(1);
    s2.edges = s2.edges.filter((e) -> { e.id != "ci-code" });
    assert.is_true(validate_scenario(s2).some((e) -> { e.target == "ci" }));

    let s3 = make_factory(1);
    s3.edges.push(make_edge("code", "nowhere", "pass"));
    assert.is_true(validate_scenario(s3).length() > 0);

    let s4 = make_factory(1);
    s4.edges.push(make_edge("code", "ci", "pass"));
    assert.is_true(
        validate_scenario(s4).some((e) -> { e.message.includes("more than one") }),
    );

    let s5 = make_factory(1);
    s5.stations[0].workers = 0;
    s5.entry = "missing";
    assert.equal(validate_scenario(s5).length(), 2);
}

test "scenario json round trips" {
    let s = make_factory(9);
    let raw = baml.json.stringify(s);
    let back = baml.json.decode<Scenario>(raw);
    assert.equal(s, back);
}

test "editing one station does not reshuffle another stations luck" {
    let base = run_sim(make_factory(5)).snapshot();
    let changed = make_factory(5);
    changed.stations[3].service = make_constant(9.0);
    let after = run_sim(changed).snapshot();
    assert.equal(base.stations[0], after.stations[0]);
    assert.is_true(base.stations[3] != after.stations[3]);
}

test "events at the horizon are drained however playback is sliced" {
    let s = make_scenario(
        [
            make_station("a", 1, make_constant(5.0)),
            make_station("b", 1, make_constant(5.0)),
        ],
        [make_edge("a", "b", "pass")],
    );
    s.horizonMinutes = 10.0;
    s.arrivalIntervalMinutes = 5.0;
    let whole = run_sim(s);
    let sliced = Sim.create(s);
    while (!sliced.finished()) {
        sliced.advance_to(10.0, 1);
    }
    assert.equal(whole.snapshot().totals.shipped, 1);
    assert.equal(whole.snapshot(), sliced.snapshot());
    assert.equal(whole.series(), sliced.series());
}

test "a horizon shorter than a second still runs" {
    let s = make_scenario([make_station("a", 1, make_constant(0.0))], []);
    s.horizonMinutes = 0.001;
    let snap = run_sim(s).snapshot();
    assert.is_true(snap.finished);
    assert.equal(snap.totals.shipped, 1);
}

test "runaway models stop at the event budget" {
    let code = make_station("code", 1, make_constant(0.0));
    code.defectRate = 1.0;
    let review = make_station("review", 1, make_constant(0.0));
    review.detectionRate = 1.0;
    let s = make_scenario([code, review], [
        make_edge("code", "review", "pass"),
        make_edge("review", "code", "rework"),
    ]);
    s.maxRework = 1_000_000;
    let budget = 2000;
    let sim = Sim.create_with_budget(s, budget);
    sim.run_to_end();
    let snap = sim.snapshot();
    assert.is_true(snap.finished && snap.truncated);
    assert.equal(snap.events, budget);
}

test "a run that ends exactly at the budget is not truncated" {
    let budget = 2000;
    let s = make_scenario([make_station("a", 1, make_constant(0.0))], []);
    s.arrivalIntervalMinutes = 1.0 / 60.0;
    s.horizonMinutes = ((budget / 2) + 0.0) / 60.0;
    let sim = Sim.create_with_budget(s, budget);
    sim.run_to_end();
    let snap = sim.snapshot();
    assert.equal(snap.events, budget);
    assert.is_true(snap.finished && !snap.truncated);
}

test "agentic template matches golden snapshot" {
    let doc_text = baml.fs.read("fixtures/agentic-factory.json");
    let doc = baml.json.decode<FixtureDocument>(doc_text);
    let expected_text = baml.fs.read("fixtures/agentic-factory.expected.json");
    let expected = baml.json.decode<Snapshot>(expected_text);
    let actual = run_sim(doc.scenario).snapshot();
    assert.equal(actual, expected);
}

test "huge arrival interval only produces initial arrival" {
    let s = make_scenario([make_station("a", 1, make_constant(0.0))], []);
    s.horizonMinutes = 3.0 / 60.0;
    s.arrivalIntervalMinutes = 1e100;
    let snap = run_sim(s).snapshot();
    assert.equal(snap.totals.arrived, 1);
    assert.equal(snap.totals.shipped, 1);
}

test "nan minutes clamps to zero instead of horizon" {
    let sim = Sim.create(
        make_scenario([make_station("a", 1, make_constant(5.0))], []),
    );
    sim.advance_to(float.nan(), 100);
    let snap = sim.snapshot();
    assert.equal(snap.timeMinutes, 0.0);
    assert.is_true(!snap.finished);
}

test "validation enforces u32 integer bounds" {
    let s = make_factory(1);
    s.seed = -1;
    s.maxRework = -5;
    s.stations[0].workers = 5_000_000_000;
    let errs = validate_scenario(s);
    assert.equal(errs.length(), 3);
}

test "limb pcg64 matches bigint reference across seeds and utf8 ids" {
    let mult = 0x2360_ED05_1FC6_5DA4_4385_DF64_9FCC_F645n;
    for (let seed in [0, 1, 42, 2147483648, 4294967295]) {
        for (let name in ["", "spec", "review", "üñî 🏭"]) {
            let rng = Pcg64Mcg.from_station(seed, name);
            let h = FNV_OFFSET_64;
            let bytes = name.to_utf8();
            let bi = 0;
            while (bi < bytes.length()) {
                h = ((h ^ (0n + bytes[bi])) * FNV_PRIME_64) & MASK_64;
                bi += 1;
            }
            let ref_state = ((((0n + seed) & MASK_32) << 64) | h | 1n) & MASK_128;
            let step = 0;
            while (step < 50) {
                ref_state = (ref_state * mult) & MASK_128;
                let rot = (ref_state >> 122).to_int() catch (e) {
                    baml.errors.InvalidArgument => 0,
                };
                let xsl = ((ref_state >> 64) ^ (ref_state & MASK_64)) & MASK_64;
                let expected_u64 = if (rot == 0) {
                    xsl
                } else {
                    ((xsl >> rot) | ((xsl << (64 - rot)) & MASK_64)) & MASK_64
                };
                assert.equal(rng.next_u64(), expected_u64);
                step += 1;
            }
        }
    }
}
