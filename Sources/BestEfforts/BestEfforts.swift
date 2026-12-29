//
//  BestEfforts.swift
//  BestEfforts
//
//  The best average over each duration, or the shortest time over each distance, of an activity.
//
//  The definition and its reasons are in connectstats_server, `designs/best-efforts.md`. The server takes its curves
//  from here, through `fitjson`. Proved by its files (`setup/efforts_cases/`, a copy is in Tests/BestEffortsTests/cases).
//  A change starts with the definition there.
//
//  Pure: no Foundation, no I/O. The input is what `fitjson activity` writes: the records column by column, the
//  sessions and the timer events. `Activity(fitFile:)` makes it from a FIT file.
//

public enum BestEfforts {

    /// The definition's version. The server stores nothing when it isn't its `ActivityEfforts::VERSION`. Curves of two
    /// versions don't compare.
    public static let version = 6

    public enum Metric: String, CaseIterable {
        /// W, over seconds
        case power
        /// W, over seconds: a developer field, such as a foot pod's (Stryd). Only running. Another measure than `power`,
        /// so never mixed with it: a file with both has two curves
        case developerPower = "developer_power"
        /// bpm, over seconds
        case heartRate = "hr"
        /// Seconds, over metres. Only on foot
        case pace
        /// Net climb in m/h, over seconds
        case climbRate = "climb_rate"
    }

    // MARK: - Input

    /// What the calculation reads of a FIT file, with FIT names and units, times in seconds since 1970.
    public struct Activity {
        public var sessions: [Session]
        public var events: [Event]
        /// One array per field, all of the same length, nil where a record lacks the field. Read: `timestamp`,
        /// `power`, `developer_power` or `developer_Power`, `heart_rate`, `distance`, `enhanced_speed` or `speed`, `enhanced_altitude` or `altitude`.
        public var columns: [String: [Double?]]

        public init(sessions: [Session], events: [Event], columns: [String: [Double?]]) {
            self.sessions = sessions
            self.events = events
            self.columns = columns
        }
    }

    public struct Session {
        /// FIT names: `running`, `cycling`, `hiking`... They decide which metrics are calculated, and the limits
        public var sport: String?
        public var subSport: String?
        public var startTime: Double?
        public var totalElapsedTime: Double?

        public init(sport: String?, subSport: String? = nil, startTime: Double?, totalElapsedTime: Double? = nil) {
            self.sport = sport
            self.subSport = subSport
            self.startTime = startTime
            self.totalElapsedTime = totalElapsedTime
        }
    }

    /// Only the `timer` events count: `start`, and any type that begins with `stop`
    public struct Event {
        public var event: String?
        public var eventType: String?
        public var timestamp: Double?

        public init(event: String?, eventType: String?, timestamp: Double?) {
            self.event = event
            self.eventType = eventType
            self.timestamp = timestamp
        }
    }

    // MARK: - Output

    public struct Point: Equatable {
        /// Seconds, or metres for `pace`
        public var size: Double
        /// W, bpm, seconds or m/h, to one decimal
        public var value: Double
        /// Where it starts: seconds from the start of the session, pauses included
        public var start: Double
        /// How many of its seconds were standing still. nil when neither speed nor distance says
        public var standingStill: Double?
        /// Seconds paused inside it. 0 for a point that crosses no pause
        public var paused: Double

        public init(size: Double, value: Double, start: Double, standingStill: Double?, paused: Double = 0) {
            self.size = size
            self.value = value
            self.start = start
            self.standingStill = standingStill
            self.paused = paused
        }
    }

    public struct Curve: Equatable {
        /// Never across a pause. Empty when the metric wasn't recorded, isn't for this sport, or the activity is too short
        public var points: [Point]
        /// Only the sizes for which joining across pauses is better. Never across a hole in the recording
        public var joined: [Point]

        public init(points: [Point] = [], joined: [Point] = []) {
            self.points = points
            self.joined = joined
        }
    }

    /// The durations and distances to calculate. Any will do: each is exact, and doesn't depend on the others.
    public struct Sizes {
        /// Seconds. For `developerPower` too
        public var power: [Double]
        public var heartRate: [Double]
        public var climbRate: [Double]
        /// Metres
        public var pace: [Double]

        public init(power: [Double], heartRate: [Double], climbRate: [Double], pace: [Double]) {
            self.power = power
            self.heartRate = heartRate
            self.climbRate = climbRate
            self.pace = pace
        }

        /// The server's
        public static let standard = Sizes(
            power: [5, 15, 30, 60, 120, 180, 300, 480, 600, 720, 1200, 1800, 2700, 3600, 5400, 7200, 10800],
            heartRate: [60, 120, 180, 300, 480, 600, 720, 1200, 1800, 2700, 3600, 5400, 7200, 10800],
            climbRate: [600, 1200, 1800, 3600, 5400, 7200],
            pace: [400, 1000, 1609.344, 5000, 10000, 21097.5, 30000, 42195])
    }

    // MARK: - Limits of the definition

    /// No window goes over a longer hole in the recording
    static let longestHole = 30.0
    /// W. A sensor error above this
    static let maxPower = 2500.0
    /// bpm. The sensor is wrong above this, and in the high readings around, down to `highHeartRate`
    static let maxHeartRate = 220.0
    static let highHeartRate = 185.0
    /// The FIT value 0, "not set": altitudes are stored with an offset of 500 m
    static let noAltitude = -500.0
    static let developerPowerSports: Set<String> = ["running"]
    static let paceSports: Set<String> = ["running", "walking", "hiking"]
    /// m/s. Nobody keeps this up on foot for `tooFastWindow`: a vehicle, or a ride recorded as the wrong sport
    static let tooFast: [String: Double] = ["running": 7, "walking": 5, "hiking": 5, "mountaineering": 5, "snowshoeing": 5]
    static let tooFastWindow = 60.0
    /// The slower parts of the same trip: around it, as long as every minute is faster than this
    static let tooFastAround = 4.0
    /// A step faster than any sprinter is a jump of the distance. For `tooFast` it counts as this
    static let fastestStep = 12.5
    /// m/s. Nobody climbs this fast for `liftedWindow`: a lift, a cable car, or a jump of the altitude
    static let lifted = 0.6
    static let liftedWindow = 300.0
    static let liftedAround = 0.5
    /// Two efforts closer than this are equal, and the first one is kept (W x s, beats, m, s)
    static let equal = 1e-6

    // MARK: - Calculation

    /// The curves of every session, in order.
    public static func curves(of activity: Activity, sizes: Sizes = .standard) -> [[Metric: Curve]] {
        let pauses = Records.pauses(activity.events)
        return activity.sessions.map {
            curves(session: $0, columns: activity.columns, pauses: pauses, single: activity.sessions.count == 1, sizes: sizes)
        }
    }

    private static func curves(session: Session, columns: [String: [Double?]], pauses: [ClosedRange<Double>],
                               single: Bool, sizes: Sizes) -> [Metric: Curve] {
        var curves = Dictionary(uniqueKeysWithValues: Metric.allCases.map { ($0, Curve()) })
        guard let start = session.startTime,
              let records = Records(session: session, columns: columns, pauses: pauses, single: single),
              records.keep.count >= 2 else {
            return curves
        }
        let line = Timeline(records: records, start: start)

        let rule = Records.movingRule(session)
        let still = records.moves(columns: columns, atLeast: rule.atLeast ?? Records.movingOnFoot, climbs: rule.climbs).map {
            totals(line.rises(ofRates: $0.map { $0 == false ? 1 : 0 }))
        }

        func values(_ names: String..., valid: (Double) -> Bool) -> [Double?] {
            let column = Records.column(columns, names)
            return records.keep.map { i in
                guard let column = column, i < column.count, let v = column[i], v.isFinite, valid(v) else { return nil }
                return v
            }
        }
        func overDurations(_ rises: [Double?], _ durations: [Double], scale: Double = 1) -> Curve {
            return curve(line, still, rises, durations, moreIsBetter: true) { stretches, total, seconds in
                largestRise(stretches, line.clock, total, over: seconds).map {
                    Window(value: $0.rise / seconds * scale, from: $0.from, to: $0.from + seconds)
                }
            }
        }

        func overPower(_ watts: [Double?]) -> Curve {
            // 0 in every record is a device without a power meter, not an effort of 0 W
            guard watts.contains(where: { ($0 ?? 0) > 0 }) else { return Curve() }
            return overDurations(line.rises(ofRates: watts), sizes.power)
        }
        func isPower(_ watts: Double) -> Bool { return watts >= 0 && watts <= maxPower }

        let sport = session.sport ?? ""
        curves[.power] = overPower(values("power", valid: isPower))
        if developerPowerSports.contains(sport) {
            // The FIT name when the field says that it is a power, else the name that the app gave it
            curves[.developerPower] = overPower(values("developer_power", "developer_Power", valid: isPower))
        }

        let heartRate = values("heart_rate") { $0 > 0 }
        var beats = line.rises(ofRates: heartRate)
        for n in line.wrongHeartRate(heartRate) {
            beats[n] = nil
        }
        curves[.heartRate] = overDurations(beats, sizes.heartRate)

        var distance = values("distance") { $0 >= 0 }
        var furthest = 0.0
        for k in distance.indices { // never backwards
            if let d = distance[k] {
                furthest = max(furthest, d)
                distance[k] = furthest
            }
        }
        let limit = tooFast[sport]
        let carried = limit.map {
            line.tooFast(distance, limit: $0, around: tooFastAround, window: tooFastWindow, fastestStep: fastestStep, stopsWithTimer: true)
        } ?? []

        if let limit = limit, paceSports.contains(sport) {
            let speed = values("enhanced_speed", "speed") { $0 >= 0 }
            var rises = line.rises(ofLevels: distance, stopsWithTimer: true)
            line.correctJumps(&rises, distance: distance, speed: speed, limit: limit)
            for n in carried {
                rises[n] = nil
            }
            curves[.pace] = curve(line, still, rises, sizes.pace, moreIsBetter: false) { stretches, total, metres in
                shortestTime(stretches, line.clock, total, over: metres).map { Window(value: $0.to - $0.from, from: $0.from, to: $0.to) }
            }
        }

        if !Records.isResortSkiing(session) {
            let altitude = values("enhanced_altitude", "altitude") { $0 > noAltitude }
            var rises = line.rises(ofLevels: altitude, stopsWithTimer: false)
            let lifts = line.tooFast(altitude, limit: lifted, around: liftedAround, window: liftedWindow, fastestStep: .infinity, stopsWithTimer: false)
            for n in carried.union(lifts) {
                rises[n] = nil
            }
            // Only down or flat is no climb
            let climb = overDurations(rises, sizes.climbRate, scale: 3600)
            curves[.climbRate] = Curve(points: climb.points.filter { $0.value > 0 }, joined: climb.joined.filter { $0.value > 0 })
        }
        return curves
    }

    // MARK: - Curves

    private struct Window {
        var value: Double
        /// On the timer's clock
        var from: Double
        var to: Double
    }

    /// Nodes, first and last, without a hole between them
    private typealias Stretch = (first: Int, last: Int)

    private static func curve(_ line: Timeline, _ still: [Double]?, _ rises: [Double?], _ sizes: [Double], moreIsBetter: Bool,
                              find: ([Stretch], [Double], Double) -> Window?) -> Curve {
        let total = totals(rises)
        let unbroken = stretches(line, rises, acrossPauses: false)
        let across = stretches(line, rises, acrossPauses: true)
        var curve = Curve()
        for size in sizes where size > 0 {
            var best: Point?
            if let window = find(unbroken, total, size) {
                var point = self.point(line, still, size, window)
                point.paused = 0
                curve.points.append(point)
                best = point
            }
            if across.count != unbroken.count, let window = find(across, total, size) {
                let other = point(line, still, size, window)
                if best.map({ moreIsBetter ? other.value > $0.value : other.value < $0.value }) ?? true {
                    curve.joined.append(other)
                }
            }
        }
        return curve
    }

    private static func point(_ line: Timeline, _ still: [Double]?, _ size: Double, _ window: Window) -> Point {
        let clock = line.clock
        // The sum of a start and a duration can pass the last node by a rounding error
        let to = min(window.to, clock[clock.count - 1])
        let a = lastAtOrBefore(clock, window.from)
        let b = lastAtOrBefore(clock, to)
        // The end is before a pause that starts there, the start after one that ends there
        let start = line.left[a] + window.from - clock[a]
        let end = to > clock[b] ? line.left[b] + to - clock[b] : line.reached[b]
        let stood = still.map { rounded(interpolated(clock, $0, at: to, node: b) - interpolated(clock, $0, at: window.from, node: a), 1) }
        return Point(size: size, value: rounded(window.value, 10), start: rounded(start, 10), standingStill: stood,
                     paused: rounded(end - start - (to - window.from), 1))
    }

    private static func stretches(_ line: Timeline, _ rises: [Double?], acrossPauses: Bool) -> [Stretch] {
        var stretches: [Stretch] = []
        var first = 0
        for n in rises.indices.dropFirst() {
            if rises[n] == nil {
                stretches.append((first, n - 1))
                first = n
            } else if !acrossPauses && line.left[n] > line.reached[n] {
                stretches.append((first, n))
                first = n
            }
        }
        stretches.append((first, rises.count - 1))
        return stretches.filter { $0.last > $0.first }
    }

    /// The largest rise of the total over `seconds` of the timer. Between two nodes the total is a straight line, so
    /// the best window starts or ends on a node: checking those is exact.
    private static func largestRise(_ stretches: [Stretch], _ clock: [Double], _ total: [Double], over seconds: Double) -> (rise: Double, from: Double)? {
        var best: (rise: Double, from: Double)?
        func keep(_ rise: Double, _ from: Double) {
            guard let b = best else {
                best = (rise, from)
                return
            }
            if rise > b.rise + equal || (rise > b.rise - equal && from < b.from) {
                best = (rise, from)
            }
        }
        for (first, last) in stretches where clock[last] - clock[first] >= seconds {
            var m = first // the node before the end of a window that starts on a node
            var w = first // the node before the start of a window that ends on one
            for n in first...last {
                let end = clock[n] + seconds
                if end <= clock[last] {
                    while clock[m + 1] < end {
                        m += 1
                    }
                    keep(total[m] + (total[m + 1] - total[m]) * (end - clock[m]) / (clock[m + 1] - clock[m]) - total[n], clock[n])
                }
                let start = clock[n] - seconds
                if start >= clock[first] {
                    while clock[w + 1] <= start {
                        w += 1
                    }
                    keep(total[n] - total[w] - (total[w + 1] - total[w]) * (start - clock[w]) / (clock[w + 1] - clock[w]), start)
                }
            }
        }
        return best
    }

    /// The shortest time in which the total, a distance, rises by `metres`. The same, with the time as a function of
    /// the distance.
    private static func shortestTime(_ stretches: [Stretch], _ clock: [Double], _ total: [Double], over metres: Double) -> (from: Double, to: Double)? {
        var best: (from: Double, to: Double)?
        func keep(_ from: Double, _ to: Double) {
            guard let b = best else {
                best = (from, to)
                return
            }
            let less = b.to - b.from - (to - from)
            if less > equal || (less > -equal && from < b.from) {
                best = (from, to)
            }
        }
        let metres = metres - equal // sums of decimals: 5 km exactly must not be missed by a nanometre
        for (first, last) in stretches where total[last] - total[first] >= metres {
            var m = first
            var w = first
            for n in first...last {
                let end = total[n] + metres
                if end <= total[last] {
                    while total[m] < end {
                        m += 1
                    }
                    keep(clock[n], clock[m] - (clock[m] - clock[m - 1]) * (total[m] - end) / (total[m] - total[m - 1]))
                }
                let start = total[n] - metres
                if start >= total[first] {
                    while total[w + 1] <= start {
                        w += 1
                    }
                    keep(clock[w] + (clock[w + 1] - clock[w]) * (start - total[w]) / (total[w + 1] - total[w]), clock[n])
                }
            }
        }
        return best
    }

    // MARK: - Helpers

    static func totals(_ rises: [Double?]) -> [Double] {
        var total = 0.0
        return rises.map {
            total += $0 ?? 0
            return total
        }
    }

    /// The value at `x` of a line through (`xs`, `ys`), where `node` is the last of `xs` at or before it
    static func interpolated(_ xs: [Double], _ ys: [Double], at x: Double, node n: Int) -> Double {
        guard x > xs[n], n + 1 < xs.count else { return ys[n] }
        return ys[n] + (ys[n + 1] - ys[n]) * (x - xs[n]) / (xs[n + 1] - xs[n])
    }

    static func lastAtOrBefore(_ sorted: [Double], _ value: Double) -> Int {
        var low = 0
        var high = sorted.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if sorted[middle] <= value {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    private static func rounded(_ v: Double, _ per: Double) -> Double {
        let r = (v * per).rounded() / per
        return r == 0 ? 0 : r // never -0
    }
}
