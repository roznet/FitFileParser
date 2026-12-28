//
//  Records.swift
//  BestEfforts
//
//  The records of one session, its pauses, and the rule for standing still. The same as `session_records()`,
//  `moves()` and `pauses()` of `api/lib/ActivityMetrics.php` in connectstats_server.
//

struct Records {
    /// Their indexes in the columns, forward in time only
    private(set) var keep: [Int] = []
    private(set) var times: [Double] = []
    /// The seconds the timer ran since the record before
    private(set) var active: [Double] = []
    /// The pauses since the record before, only for records with one
    private(set) var paused: [Int: [ClosedRange<Double>]] = [:]

    /// nil when the session has none
    init?(session: BestEfforts.Session, columns: [String: [Double?]], pauses: [ClosedRange<Double>], single: Bool) {
        guard let start = session.startTime, let timestamps = columns["timestamp"], timestamps.count >= 2 else {
            return nil
        }
        let end = single ? Double.infinity : start + (session.totalElapsedTime ?? .infinity)
        var p = 0
        for (i, timestamp) in timestamps.enumerated() {
            guard let t = timestamp, t.isFinite, t >= start, t < end else { continue }
            var step = 0.0
            if let last = times.last {
                guard t > last else { continue }
                step = t - last
                while p < pauses.count && pauses[p].lowerBound < t {
                    let from = max(last, pauses[p].lowerBound)
                    let to = min(t, pauses[p].upperBound)
                    if to > from {
                        step -= to - from
                        paused[keep.count, default: []].append(from...to)
                    }
                    if pauses[p].upperBound > t {
                        break
                    }
                    p += 1
                }
            }
            keep.append(i)
            times.append(t)
            active.append(max(0, step))
        }
    }

    /// When the timer was stopped and started again, in order
    static func pauses(_ events: [BestEfforts.Event]) -> [ClosedRange<Double>] {
        let timer = events.enumerated()
            .compactMap { offset, e in e.event == "timer" ? e.timestamp.map { (at: $0, offset: offset, type: e.eventType ?? "") } : nil }
            .sorted { ($0.at, $0.offset) < ($1.at, $1.offset) }
        var pauses: [ClosedRange<Double>] = []
        var stopped: Double?
        for e in timer {
            if e.type.hasPrefix("stop") {
                stopped = stopped ?? e.at
            } else if e.type == "start", let from = stopped {
                if e.at > from {
                    pauses.append(from...e.at)
                }
                stopped = nil
            }
        }
        return pauses
    }

    // MARK: - Standing still

    /// Moving is at least this fast, in m/s
    static let movingCycling = 0.5
    static let movingTrail = 0.5
    static let movingOnFoot = 0.3
    /// or, on foot, climbs or descends this fast: a steep climb on skis is slow on the map
    static let movingVertical = 0.05
    static let verticalWindow = 60.0
    /// Beyond this between two records, a speed at the end says nothing: distance over time does
    static let longestStep = 30.0
    static let onFoot: Set<String> = ["hiking", "walking", "mountaineering", "snowshoeing", "cross_country_skiing"]

    /// The speed from which it is moving, nil without a rule for the sport, and whether going up or down counts too
    static func movingRule(_ session: BestEfforts.Session) -> (atLeast: Double?, climbs: Bool) {
        let sport = session.sport ?? ""
        if onFoot.contains(sport) || (isSkiing(session) && !isResortSkiing(session)) {
            return (movingOnFoot, true)
        }
        if sport == "running" {
            return (movingTrail, false)
        }
        return (sport == "cycling" || sport == "e_biking" ? movingCycling : nil, false)
    }

    private static func isSkiing(_ session: BestEfforts.Session) -> Bool {
        return session.sport == "alpine_skiing" || session.sport == "snowboarding"
    }

    /// With lifts, which climb too
    static func isResortSkiing(_ session: BestEfforts.Session) -> Bool {
        return isSkiing(session) && session.subSport != "backcountry"
    }

    /// The first of these columns that has a value
    static func column(_ columns: [String: [Double?]], _ names: [String]) -> [Double?]? {
        for name in names {
            if let column = columns[name], column.contains(where: { $0 != nil }) {
                return column
            }
        }
        return nil
    }

    /// For each record, whether the time since the one before was in movement: at least `atLeast` m/s or, with `climbs`,
    /// going up or down. nil for one without a speed or a distance. nil for all when neither was measured: an indoor ride
    /// without a sensor, for which the watch writes a distance of 0 in every record.
    func moves(columns: [String: [Double?]], atLeast: Double, climbs: Bool) -> [Bool?]? {
        func kept(_ names: String...) -> [Double?] {
            let column = Records.column(columns, names)
            return keep.map { i in column.flatMap { i < $0.count ? $0[i] : nil } }
        }
        let speeds = kept("enhanced_speed", "speed")
        let distances = kept("distance")
        let altitudes = climbs ? kept("enhanced_altitude", "altitude") : []

        let firstDistance = distances.first { $0 != nil } ?? nil
        guard speeds.contains(where: { ($0 ?? 0) > 0 }) || distances.contains(where: { $0 != nil && $0 != firstDistance }) else {
            return nil
        }
        var moves: [Bool?] = [false]
        var from = 0
        var to = 0
        for k in keep.indices.dropFirst() {
            let step = active[k]
            if step <= 0 {
                moves.append(false)
                continue
            }
            var speed = step <= Records.longestStep ? speeds[k] : nil
            if speed == nil, let here = distances[k], let before = distances[k - 1] {
                speed = (here - before) / step
            }
            var isMoving = speed.map { $0 >= atLeast }
            if isMoving != true && climbs && step <= Records.longestStep {
                // The height over about a minute around this record
                let half = Records.verticalWindow / 2
                while times[k] - times[from] > half {
                    from += 1
                }
                to = max(to, k)
                while to + 1 < keep.count && times[to + 1] - times[k] <= half {
                    to += 1
                }
                let seconds = times[to] - times[from]
                if seconds >= half, let high = altitudes[to], let low = altitudes[from], abs(high - low) / seconds >= Records.movingVertical {
                    isMoving = true
                }
            }
            moves.append(isMoving)
        }
        return moves
    }
}
