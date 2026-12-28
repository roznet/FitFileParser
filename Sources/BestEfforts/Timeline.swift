//
//  Timeline.swift
//  BestEfforts
//
//  The timer's time as nodes, and what a rate or a level adds from one node to the next.
//

/// One node per record, and one more where a pause starts between two records.
struct Timeline {
    /// The timer at each node
    private(set) var clock: [Double]
    /// When, in seconds from the start of the session. Not the same where there is a pause
    private(set) var reached: [Double]
    private(set) var left: [Double]
    /// The node of each kept record, and its time
    private(set) var node: [Int] = []
    private(set) var at: [Double] = []

    init(records: Records, start: Double) {
        let first = records.times[0] - start
        clock = [0]
        reached = [first]
        left = [first]
        for (k, time) in records.times.enumerated() {
            for step in (records.paused[k] ?? []) + [time...time] {
                let n = clock.count - 1
                let from = step.lowerBound - start
                if from > left[n] {
                    clock.append(clock[n] + from - left[n])
                    reached.append(from)
                    left.append(from)
                }
                left[clock.count - 1] = max(left[clock.count - 1], step.upperBound - start)
            }
            node.append(clock.count - 1)
            at.append(time - start)
        }
    }

    private var holes: [Double?] {
        return [Double?](repeating: nil, count: clock.count)
    }

    /// How much the total of a rate per second rises up to each node from the one before, nil in a hole. A record
    /// stands for the time since the last one that had a value.
    func rises(ofRates rates: [Double?]) -> [Double?] {
        var rises = holes
        var before: Int?
        for (k, value) in rates.enumerated() {
            guard let rate = value else { continue }
            let first = node[before ?? max(0, k - 1)]
            before = k
            let last = node[k]
            if last > first && clock[last] - clock[first] <= BestEfforts.longestHole {
                for n in first + 1 ... last {
                    rises[n] = rate * (clock[n] - clock[n - 1])
                }
            }
        }
        return rises
    }

    /// The same for a level, the distance or the altitude, in proportion to the timer's time between two records.
    /// - Parameter stopsWithTimer: the device doesn't count what happens in a pause. False: it does, so nothing is known
    ///   between the records on both sides of one, and that counts for no rise (a cable car taken in a pause).
    func rises(ofLevels levels: [Double?], stopsWithTimer: Bool, longestHole: Double = BestEfforts.longestHole) -> [Double?] {
        var rises = holes
        forEachStep(of: levels) { k, before, rise in
            let first = node[before]
            let last = node[k]
            let seconds = clock[last] - clock[first]
            guard seconds > 0 && seconds <= longestHole else { return }
            let paused = at[k] - at[before] > seconds
            let rate = paused && !stopsWithTimer ? 0 : rise / seconds
            for n in first + 1 ... last {
                rises[n] = rate * (clock[n] - clock[n - 1])
            }
        }
        return rises
    }

    /// Where the distance runs ahead of the watch's own speed: when the GPS is found again, it goes up faster than anyone
    /// keeps up on foot while the watch still says a running speed. That speed counts then. A hole, for a step faster than
    /// any sprinter that no such speed explains.
    ///
    /// A record without a speed explains nothing, on purpose: better an effort too few than a false one.
    func correctJumps(_ rises: inout [Double?], distance: [Double?], speed: [Double?], limit: Double) {
        forEachStep(of: distance) { k, before, rise in
            let first = node[before]
            let last = node[k]
            let seconds = clock[last] - clock[first]
            guard seconds > 0 && seconds <= BestEfforts.longestHole else { return }
            let rate = rise / seconds
            let watch = speed[k].flatMap { $0 <= limit ? $0 : nil }
            if rate > limit + BestEfforts.equal && (watch != nil || rate > BestEfforts.fastestStep + BestEfforts.equal) {
                for n in first + 1 ... last {
                    rises[n] = watch.map { $0 * (clock[n] - clock[n - 1]) }
                }
            }
        }
    }

    /// The nodes that end a time when the heart rate sensor was wrong
    func wrongHeartRate(_ heartRate: [Double?]) -> Set<Int> {
        let known = heartRate.enumerated().compactMap { k, value in value.map { (k: k, bpm: $0) } }
        guard known.contains(where: { $0.bpm > BestEfforts.maxHeartRate }) else { return [] }
        var wrong: Set<Int> = []
        for order in [known, known.reversed()] {
            var error = false
            for (k, bpm) in order {
                error = bpm > BestEfforts.maxHeartRate || (error && bpm > BestEfforts.highHeartRate)
                if error {
                    wrong.insert(k)
                }
            }
        }
        var nodes: Set<Int> = []
        var before: Int?
        for (k, _) in known {
            // A record stands for the time since the last one that had a value
            let first = node[before ?? max(0, k - 1)]
            if wrong.contains(k) && node[k] > first {
                nodes.formUnion(first + 1 ... node[k])
            }
            before = k
        }
        return nodes
    }

    /// The nodes that end a time spent going (or, for the altitude, climbing) faster than anyone does by themselves: a hole,
    /// in which nothing is known about the effort. Decided on every window that overlaps the time between two nodes, never on
    /// one record: above `limit`, and the parts around it as long as every window stays above `around`. Pauses don't count in
    /// a window, and a long hole counts with its average speed.
    func tooFast(_ levels: [Double?], limit: Double, around: Double, window: Double, fastestStep: Double, stopsWithTimer: Bool) -> Set<Int> {
        let last = clock.count - 1
        var rises = self.rises(ofLevels: levels, stopsWithTimer: stopsWithTimer, longestHole: .infinity)
        for n in rises.indices.dropFirst() {
            rises[n] = min(rises[n] ?? 0, fastestStep * (clock[n] - clock[n - 1]))
        }
        let total = BestEfforts.totals(rises)
        func height(at c: Double) -> Double {
            return BestEfforts.interpolated(clock, total, at: c, node: BestEfforts.lastAtOrBefore(clock, c))
        }
        // As for the best efforts, the fastest windows start or end on a node
        func overlapped(_ speed: Double) -> Set<Int> {
            var nodes: Set<Int> = []
            for before in [0, window] {
                var marked = 0 // the windows come in order: no need to mark twice
                for n in 0 ... last {
                    let from = clock[n] - before
                    let to = from + window
                    guard from >= 0 && to <= clock[last] && height(at: to) - height(at: from) > speed * window + BestEfforts.equal else { continue }
                    var k = BestEfforts.lastAtOrBefore(clock, from)
                    k = max(1, clock[k] < from ? k + 1 : k, marked + 1)
                    while k <= last && clock[k - 1] <= to {
                        nodes.insert(k)
                        marked = k
                        k += 1
                    }
                }
            }
            return nodes
        }
        var tooFast = overlapped(limit)
        guard !tooFast.isEmpty else { return [] }
        let slower = overlapped(around)
        for n in 1 ... last where slower.contains(n) && tooFast.contains(n - 1) {
            tooFast.insert(n)
        }
        for n in (1 ... last).reversed() where slower.contains(n) && tooFast.contains(n + 1) {
            tooFast.insert(n)
        }
        return tooFast
    }

    /// For each record with a level and one before it: both, and how much it rose
    private func forEachStep(of levels: [Double?], _ body: (_ k: Int, _ before: Int, _ rise: Double) -> Void) {
        var before: (k: Int, level: Double)?
        for (k, value) in levels.enumerated() {
            guard let level = value else { continue }
            if let b = before {
                body(k, b.k, level - b.level)
            }
            before = (k, level)
        }
    }
}
