const MODEL_VERSION = 1;
const MAX_HORIZON_MINUTES = 525600.0;
const SAMPLES_PER_RUN = 300;
const EVENT_BUDGET = 5_000_000;

type StationKind = "human" | "agent" | "automation";

type EdgeKind = "pass" | "rework";

class ServiceConstant {
    type: "constant",
    minutes: float,
}

class ServiceTriangular {
    type: "triangular",
    min: float,
    mode: float,
    max: float,
}

type Service = ServiceConstant | ServiceTriangular;

class Station {
    id: string,
    name: string,
    kind: StationKind?,
    workers: int,
    service: Service,
    costPerTask: float?,
    costPerHour: float?,
    defectRate: float?,
    detectionRate: float?,
}

class Edge {
    id: string,
    from: string,
    to: string,
    kind: EdgeKind,
}

class Scenario {
    modelVersion: int?,
    seed: int,
    horizonMinutes: float,
    arrivalIntervalMinutes: float,
    wipLimit: int?,
    maxRework: int,
    entry: string,
    stations: Station[],
    edges: Edge[],
}

class ValidationError {
    target: string?,
    message: string,
}

class Totals {
    arrived: int,
    shipped: int,
    backlog: int,
    wip: int,
    defectsIntroduced: int,
    defectsCaught: int,
    defectsEscaped: int,
    reworkCapHits: int,
    reworks: int,
    cost: float,
    costPerShipped: float?,
    leadTimeP50Minutes: float?,
    leadTimeP95Minutes: float?,
    throughputPerDay: float,
}

class StationSnapshot {
    id: string,
    queue: int,
    busy: int,
    workers: int,
    started: int,
    completed: int,
    caught: int,
    utilization: float,
    avgWaitMinutes: float?,
    cost: float,
}

class EdgeSnapshot {
    id: string,
    moved: int,
}

class Snapshot {
    modelVersion: int,
    timeMinutes: float,
    horizonMinutes: float,
    finished: bool,
    truncated: bool,
    events: int,
    totals: Totals,
    stations: StationSnapshot[],
    edges: EdgeSnapshot[],
}

class Series {
    timeMinutes: float[],
    wip: int[],
    backlog: int[],
    shipped: int[],
    cost: float[],
    queues: int[][],
}

class InvalidScenario {
    message: string,
}

class InvalidHandle {
    message: string,
}
