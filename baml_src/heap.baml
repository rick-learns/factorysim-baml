const EVENT_ARRIVAL = 0;
const EVENT_DONE = 1;

class SimEvent {
    time: int,
    seq: int,
    kind: int,
    station: int,
    item: int,
}

function event_less(a: SimEvent, b: SimEvent) -> bool {
    a.time < b.time || (a.time == b.time && a.seq < b.seq)
}

/// Binary min-heap ordered by `(time, seq)`.
class EventHeap {
    data: SimEvent[],

    function create() -> EventHeap {
        let items: SimEvent[] = [];
        EventHeap { data: items }
    }

    function peek(self) -> SimEvent? {
        if (self.data.length() == 0) {
            null
        } else {
            self.data[0]
        }
    }

    function push(self, ev: SimEvent) -> void {
        self.data.push(ev);
        let idx = self.data.length() - 1;
        while (idx > 0) {
            let parent = (idx - 1) / 2;
            let cur = self.data[idx];
            let par = self.data[parent];
            if (event_less(cur, par)) {
                self.data[idx] = par;
                self.data[parent] = cur;
                idx = parent;
            } else {
                break;
            }
        }
    }

    function pop(self) -> SimEvent? {
        let len = self.data.length();
        if (len == 0) {
            return null;
        }
        let top = self.data[0];
        let last = self.data.pop();
        let new_len = self.data.length();
        if (new_len > 0 && last != null) {
            self.data[0] = last;
            let idx = 0;
            while (true) {
                let left = idx * 2 + 1;
                if (left >= new_len) {
                    break;
                }
                let right = left + 1;
                let smallest = left;
                if (right < new_len && event_less(self.data[right], self.data[left])) {
                    smallest = right;
                }
                if (event_less(self.data[smallest], self.data[idx])) {
                    let tmp = self.data[idx];
                    self.data[idx] = self.data[smallest];
                    self.data[smallest] = tmp;
                    idx = smallest;
                } else {
                    break;
                }
            }
        }
        top
    }
}

/// Amortized O(1) FIFO queue of integer item indices.
class IntQueue {
    data: int[],
    head: int,

    function create() -> IntQueue {
        let empty: int[] = [];
        IntQueue {
            data: empty,
            head: 0,
        }
    }

    function len(self) -> int {
        self.data.length() - self.head
    }

    function push_back(self, item: int) -> void {
        self.data.push(item);
    }

    function pop_front(self) -> int? {
        let n = self.data.length();
        if (self.head >= n) {
            return null;
        }
        let val = self.data[self.head];
        self.head += 1;
        if (self.head >= n) {
            self.data.clear();
            self.head = 0;
        } else if (self.head >= 256 && self.head * 2 >= n) {
            self.data = self.data.slice(self.head, n);
            self.head = 0;
        }
        val
    }
}
