class Item {
    arrived: int,
    enqueued: int,
    defect: bool,
    awaiting_fix: bool,
    reworks: int,
    waved_through: bool,
}

class StationState {
    id: string,
    rng: Pcg64Mcg,
    workers: int,
    service: Service,
    cost_per_task: float,
    cost_per_hour: float,
    defect_rate: float,
    detection_rate: float,
    pass_edge: int,
    pass_to: int,
    rework_edge: int,
    rework_to: int,

    queue: IntQueue,
    busy: int,
    busy_seconds: int,
    last_change: int,
    started: int,
    completed: int,
    wait_seconds: int,
    caught: int,
    task_cost: float,

    function busy_seconds_at(self, now: int) -> int {
        self.busy_seconds + self.busy * (now - self.last_change)
    }

    function cost_at(self, now: int) -> float {
        self.task_cost + (self.busy_seconds_at(now) + 0.0) / 3600.0 * self.cost_per_hour
    }
}

function to_seconds(minutes: float) -> int {
    (minutes * 60.0).iround() catch (e) {
        baml.errors.InvalidArgument => 0,
    }
}

function percentile(sorted: int[], p: float) -> float? {
    let n = sorted.length();
    if (n == 0) {
        return null;
    }
    let rank = (p * (n + 0.0)).iceil() catch (e) {
        baml.errors.InvalidArgument => n,
    };
    let clamped = if (rank < 1) {
        1
    } else if (rank > n) {
        n
    } else {
        rank
    };
    (sorted[clamped - 1] + 0.0) / 60.0
}

class Sim {
    scenario: Scenario,
    events: EventHeap,
    seq: int,
    now: int,
    horizon: int,
    arrival_interval: int,
    entry: int,
    stations: StationState[],
    edge_moved: int[],
    items: Item[],
    backlog: IntQueue,
    lead_times: int[],
    sorted_lead_times: int[],
    sorted_lead_count: int,

    arrived: int,
    shipped: int,
    wip: int,
    defects_introduced: int,
    defects_caught: int,
    defects_escaped: int,
    rework_cap_hits: int,
    reworks: int,

    processed: int,
    event_budget: int,
    done: bool,
    truncated: bool,
    sample_every: int,
    next_sample: int,

    series_time_minutes: float[],
    series_wip: int[],
    series_backlog: int[],
    series_shipped: int[],
    series_cost: float[],
    series_queues: int[][],

    function create(scenario: Scenario) -> Sim throws InvalidScenario {
        Sim.create_with_budget(scenario, EVENT_BUDGET)
    }

    function create_with_budget(scenario: Scenario, event_budget: int) -> Sim
        throws InvalidScenario
    {
        let errors = validate_scenario(scenario);
        if (errors.length() > 0) {
            let lines = errors.map((e) -> { format_validation_error(e) });
            throw InvalidScenario {
                message: lines.join("\n"),
            };
        }

        let station_index: map<string, int> = {};
        let stations: StationState[] = [];
        let i = 0;
        for (let s in scenario.stations) {
            station_index.set(s.id, i);
            stations.push(StationState {
                id: s.id,
                rng: Pcg64Mcg.from_station(scenario.seed, s.id),
                workers: s.workers,
                service: s.service,
                cost_per_task: s.costPerTask ?? 0.0,
                cost_per_hour: s.costPerHour ?? 0.0,
                defect_rate: s.defectRate ?? 0.0,
                detection_rate: s.detectionRate ?? 0.0,
                pass_edge: -1,
                pass_to: -1,
                rework_edge: -1,
                rework_to: -1,
                queue: IntQueue.create(),
                busy: 0,
                busy_seconds: 0,
                last_change: 0,
                started: 0,
                completed: 0,
                wait_seconds: 0,
                caught: 0,
                task_cost: 0.0,
            });
            i += 1;
        }

        let ei = 0;
        for (let e in scenario.edges) {
            let from_idx = station_index.get(e.from) ?? 0;
            let to_idx = station_index.get(e.to) ?? 0;
            if (e.kind == "pass") {
                stations[from_idx].pass_edge = ei;
                stations[from_idx].pass_to = to_idx;
            } else {
                stations[from_idx].rework_edge = ei;
                stations[from_idx].rework_to = to_idx;
            }
            ei += 1;
        }

        let horizon = to_seconds(scenario.horizonMinutes);
        let raw_sample = horizon / SAMPLES_PER_RUN;
        let sample_every = if (raw_sample > 60) { raw_sample } else { 60 };
        let raw_arrival = if (scenario.arrivalIntervalMinutes >= scenario.horizonMinutes) {
            horizon
        } else {
            to_seconds(scenario.arrivalIntervalMinutes)
        };
        let arrival_interval = if (raw_arrival > 1) { raw_arrival } else { 1 };
        let entry_idx = station_index.get(scenario.entry) ?? 0;

        let edge_moved = baml.Array.filled(scenario.edges.length(), 0);
        let queues: int[][] = [];
        let qi = 0;
        while (qi < stations.length()) {
            let q: int[] = [];
            queues.push(q);
            qi += 1;
        }

        let empty_items: Item[] = [];
        let empty_leads: int[] = [];
        let empty_sorted_leads: int[] = [];
        let empty_f: float[] = [];
        let empty_i1: int[] = [];
        let empty_i2: int[] = [];
        let empty_i3: int[] = [];
        let empty_fc: float[] = [];

        let sim = Sim {
            scenario: scenario,
            events: EventHeap.create(),
            seq: 0,
            now: 0,
            horizon: horizon,
            arrival_interval: arrival_interval,
            entry: entry_idx,
            stations: stations,
            edge_moved: edge_moved,
            items: empty_items,
            backlog: IntQueue.create(),
            lead_times: empty_leads,
            sorted_lead_times: empty_sorted_leads,
            sorted_lead_count: 0,
            arrived: 0,
            shipped: 0,
            wip: 0,
            defects_introduced: 0,
            defects_caught: 0,
            defects_escaped: 0,
            rework_cap_hits: 0,
            reworks: 0,
            processed: 0,
            event_budget: event_budget,
            done: false,
            truncated: false,
            sample_every: sample_every,
            next_sample: 0,
            series_time_minutes: empty_f,
            series_wip: empty_i1,
            series_backlog: empty_i2,
            series_shipped: empty_i3,
            series_cost: empty_fc,
            series_queues: queues,
        };
        sim.schedule(0, EVENT_ARRIVAL, 0, 0);
        sim
    }

    function finished(self) -> bool {
        self.done
    }

    function schedule(self, time: int, kind: int, station: int, item: int) -> void {
        self.seq += 1;
        self.events.push(SimEvent {
            time: time,
            seq: self.seq,
            kind: kind,
            station: station,
            item: item,
        });
    }

    function advance_to(self, minutes: float, max_events: int) -> int {
        let clamped_min = if (minutes.is_nan() || minutes <= 0.0) {
            0.0
        } else if (minutes > self.scenario.horizonMinutes) {
            self.scenario.horizonMinutes
        } else {
            minutes
        };
        let target_raw = to_seconds(clamped_min);
        let target = if (target_raw > self.horizon) {
            self.horizon
        } else {
            target_raw
        };
        let count = 0;

        while (count < max_events && !self.done) {
            let peeked = self.events.peek();
            let more_due = peeked != null && peeked.time <= self.horizon;
            if (self.processed >= self.event_budget && more_due) {
                self.truncated = true;
                self.done = true;
                break;
            }
            if (peeked != null && peeked.time <= target) {
                let ev = self.events.pop();
                if (ev != null) {
                    self.record_samples_before(ev.time);
                    self.now = ev.time;
                    if (ev.kind == EVENT_ARRIVAL) {
                        self.arrive();
                    } else {
                        self.finish(ev.station, ev.item);
                    }
                    count += 1;
                    self.processed += 1;
                }
            } else {
                self.record_samples_before(target + 1);
                if (target > self.now) {
                    self.now = target;
                }
                self.done = target == self.horizon;
                break;
            }
        }
        count
    }

    function run_to_end(self) -> void {
        let max_budget = self.event_budget + 1;
        while (!self.done) {
            self.advance_to(self.scenario.horizonMinutes, max_budget);
        }
    }

    function chance(self, station: int, p: float) -> bool {
        let u = self.stations[station].rng.uniform();
        u < p
    }

    function service_seconds(self, station: int) -> int {
        let st = self.stations[station];
        let minutes = match (st.service) {
            ServiceConstant { minutes: let m } => m,
            ServiceTriangular {
                min: let lo,
                mode: let md,
                max: let hi,
            } => {
                let u = st.rng.uniform();
                let span = hi - lo;
                if (span <= 0.0) {
                    lo
                } else {
                    let split = (md - lo) / span;
                    if (u < split) {
                        lo + (u * span * (md - lo)).sqrt()
                    } else {
                        hi - ((1.0 - u) * span * (hi - md)).sqrt()
                    }
                }
            },
        };
        to_seconds(minutes)
    }

    function arrive(self) -> void {
        let item_idx = self.items.length();
        self.items.push(Item {
            arrived: self.now,
            enqueued: self.now,
            defect: false,
            awaiting_fix: false,
            reworks: 0,
            waved_through: false,
        });
        self.arrived += 1;
        let next = self.now + self.arrival_interval;
        if (next < self.horizon) {
            self.schedule(next, EVENT_ARRIVAL, 0, 0);
        }
        let wip_limit = self.scenario.wipLimit;
        if (wip_limit != null && self.wip >= wip_limit) {
            self.backlog.push_back(item_idx);
        } else {
            self.admit(item_idx);
        }
    }

    function admit(self, item: int) -> void {
        self.wip += 1;
        self.enqueue(self.entry, item);
    }

    function enqueue(self, station: int, item: int) -> void {
        self.items[item].enqueued = self.now;
        self.stations[station].queue.push_back(item);
        self.start_work(station);
    }

    function set_busy(self, station: int, busy: int) -> void {
        let st = self.stations[station];
        st.busy_seconds += st.busy * (self.now - st.last_change);
        st.last_change = self.now;
        st.busy = busy;
    }

    function start_work(self, station: int) -> void {
        let st = self.stations[station];
        while (st.busy < st.workers) {
            let next_item = st.queue.pop_front();
            if (next_item == null) {
                break;
            }
            self.set_busy(station, st.busy + 1);
            let duration = self.service_seconds(station);
            st.started += 1;
            st.wait_seconds += self.now - self.items[next_item].enqueued;
            st.task_cost += st.cost_per_task;
            self.schedule(self.now + duration, EVENT_DONE, station, next_item);
        }
    }

    function finish(self, station: int, item: int) -> void {
        let st = self.stations[station];
        self.set_busy(station, st.busy - 1);
        st.completed += 1;

        let it = self.items[item];
        if (it.awaiting_fix) {
            it.awaiting_fix = false;
            it.defect = false;
        }

        let can_catch = it.defect && !it.waved_through && st.detection_rate > 0.0;
        let can_introduce = !it.defect && st.defect_rate > 0.0;
        let draw_detection = can_catch && st.detection_rate < 1.0;
        let draw_defect = can_introduce && st.defect_rate < 1.0;
        let caught = can_catch;
        let introduced = can_introduce;
        let rng = st.rng;
        if (!draw_detection && !draw_defect) {
            rng.skip(true);
        } else {
            if (draw_detection) {
                caught = rng.uniform() < st.detection_rate;
            } else {
                rng.skip(false);
            }
            if (draw_defect) {
                introduced = rng.uniform() < st.defect_rate;
            } else {
                rng.skip(false);
            }
        }

        if (caught) {
            self.defects_caught += 1;
            st.caught += 1;
        }

        if (caught && it.reworks < self.scenario.maxRework) {
            it.reworks += 1;
            it.awaiting_fix = true;
            self.reworks += 1;
            self.edge_moved[st.rework_edge] += 1;
            self.enqueue(st.rework_to, item);
        } else {
            if (caught) {
                self.rework_cap_hits += 1;
                it.waved_through = true;
            }
            if (introduced && !it.defect) {
                it.defect = true;
                self.defects_introduced += 1;
            }
            if (st.pass_to >= 0) {
                self.edge_moved[st.pass_edge] += 1;
                self.enqueue(st.pass_to, item);
            } else {
                self.ship(item);
            }
        }

        self.start_work(station);
    }

    function ship(self, item: int) -> void {
        self.shipped += 1;
        self.wip -= 1;
        if (self.items[item].defect) {
            self.defects_escaped += 1;
        }
        self.lead_times.push(self.now - self.items[item].arrived);
        let next = self.backlog.pop_front();
        if (next != null) {
            self.admit(next);
        }
    }

    function record_samples_before(self, time: int) -> void {
        while (self.next_sample < time && self.next_sample <= self.horizon) {
            self.series_time_minutes.push((self.next_sample + 0.0) / 60.0);
            self.series_wip.push(self.wip);
            self.series_backlog.push(self.backlog.len());
            self.series_shipped.push(self.shipped);
            let total_cost = 0.0;
            let si = 0;
            let n = self.stations.length();
            while (si < n) {
                let st = self.stations[si];
                total_cost += st.cost_at(self.next_sample);
                self.series_queues[si].push(st.queue.len());
                si += 1;
            }
            self.series_cost.push(total_cost);
            self.next_sample += self.sample_every;
        }
    }

    function series(self) -> Series {
        Series {
            timeMinutes: self.series_time_minutes.slice(0, self.series_time_minutes.length()),
            wip: self.series_wip.slice(0, self.series_wip.length()),
            backlog: self.series_backlog.slice(0, self.series_backlog.length()),
            shipped: self.series_shipped.slice(0, self.series_shipped.length()),
            cost: self.series_cost.slice(0, self.series_cost.length()),
            queues: self.series_queues.map((q) -> { q.slice(0, q.length()) }),
        }
    }

    function snapshot(self) -> Snapshot {
        let now_denom = if (self.now > 1) { self.now } else { 1 };
        let total_cost = 0.0;
        let station_snaps: StationSnapshot[] = [];

        for (let st in self.stations) {
            let busy_secs = st.busy_seconds_at(self.now);
            let st_cost = st.cost_at(self.now);
            total_cost += st_cost;
            let avg_wait: float? = if (st.started > 0) {
                (st.wait_seconds + 0.0) / (st.started + 0.0) / 60.0
            } else {
                null
            };
            station_snaps.push(StationSnapshot {
                id: st.id,
                queue: st.queue.len(),
                busy: st.busy,
                workers: st.workers,
                started: st.started,
                completed: st.completed,
                caught: st.caught,
                utilization: (busy_secs + 0.0) / ((st.workers * now_denom) + 0.0),
                avgWaitMinutes: avg_wait,
                cost: st_cost,
            });
        }

        if (self.sorted_lead_count != self.lead_times.length()) {
            let lead = self.lead_times.slice(0, self.lead_times.length());
            lead.sort_by_key((x) -> { x });
            self.sorted_lead_times = lead;
            self.sorted_lead_count = self.lead_times.length();
        }
        let lead = self.sorted_lead_times;

        let cost_per_shipped: float? = if (self.shipped > 0) {
            total_cost / (self.shipped + 0.0)
        } else {
            null
        };

        let totals = Totals {
            arrived: self.arrived,
            shipped: self.shipped,
            backlog: self.backlog.len(),
            wip: self.wip,
            defectsIntroduced: self.defects_introduced,
            defectsCaught: self.defects_caught,
            defectsEscaped: self.defects_escaped,
            reworkCapHits: self.rework_cap_hits,
            reworks: self.reworks,
            cost: total_cost,
            costPerShipped: cost_per_shipped,
            leadTimeP50Minutes: percentile(lead, 0.50),
            leadTimeP95Minutes: percentile(lead, 0.95),
            throughputPerDay: (self.shipped + 0.0) * 86400.0 / (now_denom + 0.0),
        };

        let edge_snaps: EdgeSnapshot[] = [];
        let ei = 0;
        for (let e in self.scenario.edges) {
            edge_snaps.push(EdgeSnapshot {
                id: e.id,
                moved: self.edge_moved[ei],
            });
            ei += 1;
        }

        Snapshot {
            modelVersion: MODEL_VERSION,
            timeMinutes: (self.now + 0.0) / 60.0,
            horizonMinutes: self.scenario.horizonMinutes,
            finished: self.done,
            truncated: self.truncated,
            events: self.processed,
            totals: totals,
            stations: station_snaps,
            edges: edge_snaps,
        }
    }
}
