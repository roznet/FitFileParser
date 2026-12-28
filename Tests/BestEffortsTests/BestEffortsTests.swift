//
//  BestEffortsTests.swift
//  BestEffortsTests
//
//  The shared cases of connectstats_server (`setup/efforts_cases/`, copied in `cases/`), a brute-force calculation on
//  random activities, and the input made from FIT files.
//
//  After a change of the definition on the server: copy its cases again, change `BestEfforts.version`, make this pass.
//

import XCTest
import Foundation
@testable import BestEfforts
import FitFileParser
@testable import FitJSONCore

final class BestEffortsTests: XCTestCase {

    static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    static let samples = tests.deletingLastPathComponent().appendingPathComponent("FitFileParserSwiftTests/samples")

    // MARK: - Shared cases

    /// `fitjson activity`'s document, or a shared case, as input
    func activity(sessions: [[String: Any]], events: [[String: Any]], columns: [String: [Any]]) -> BestEfforts.Activity {
        func number(_ v: Any?) -> Double? { return (v as? NSNumber)?.doubleValue }
        return BestEfforts.Activity(
            sessions: sessions.map {
                BestEfforts.Session(sport: $0["sport"] as? String, subSport: $0["sub_sport"] as? String,
                                    startTime: number($0["start_time"]), totalElapsedTime: number($0["total_elapsed_time"]))
            },
            events: events.map {
                BestEfforts.Event(event: $0["event"] as? String, eventType: $0["event_type"] as? String, timestamp: number($0["timestamp"]))
            },
            columns: columns.mapValues { $0.map { number($0) } })
    }

    func json(_ url: URL) throws -> [String: Any] {
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func sharedCase(_ name: String) throws -> (activity: BestEfforts.Activity, expected: [[String: Any]]) {
        let object = try json(Self.tests.appendingPathComponent("cases/\(name).json"))
        return (activity(sessions: try XCTUnwrap(object["sessions"] as? [[String: Any]]),
                         events: try XCTUnwrap(object["events"] as? [[String: Any]]),
                         columns: try XCTUnwrap(object["columns"] as? [String: [Any]])),
                try XCTUnwrap(object["expected"] as? [[String: Any]]))
    }

    /// Equal within the rounding, as the server's own test: 0.1 of a value or a start, a second standing still or paused
    func assertSame(_ got: [BestEfforts.Point], _ expected: Any?, _ label: String) {
        let expected = expected as? [[Any]] ?? [] // null when nothing is better joined
        XCTAssertEqual(got.map { $0.size }, expected.map { ($0[0] as? NSNumber)?.doubleValue ?? .nan }, label)
        guard got.count == expected.count else { return }
        for (g, e) in zip(got, expected) {
            let numbers = e.map { ($0 as? NSNumber)?.doubleValue }
            XCTAssertEqual(g.value, numbers[1] ?? .nan, accuracy: 0.11, "\(label) \(g.size): value")
            XCTAssertEqual(g.start, numbers[2] ?? .nan, accuracy: 0.11, "\(label) \(g.size): start")
            if let still = numbers[3] {
                XCTAssertEqual(g.standingStill ?? .nan, still, accuracy: 1, "\(label) \(g.size): standing still")
            } else {
                XCTAssertNil(g.standingStill, "\(label) \(g.size): standing still")
            }
            if numbers.count > 4 {
                XCTAssertEqual(g.paused, numbers[4] ?? .nan, accuracy: 1, "\(label) \(g.size): paused")
            }
        }
    }

    func testSharedCases() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.tests.appendingPathComponent("cases").path)
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
        XCTAssertEqual(names.count, 22)
        for name in names {
            let (activity, expected) = try sharedCase(name)
            let curves = BestEfforts.curves(of: activity)
            XCTAssertEqual(curves.count, expected.count, name)
            for (index, (got, wanted)) in zip(curves, expected).enumerated() {
                XCTAssertEqual(wanted.count, BestEfforts.Metric.allCases.count, name)
                for metric in BestEfforts.Metric.allCases {
                    let curve = try XCTUnwrap(got[metric])
                    let want = try XCTUnwrap(wanted[metric.rawValue] as? [String: Any])
                    assertSame(curve.points, want["points"], "\(name) session \(index) \(metric)")
                    assertSame(curve.joined, want["joined"], "\(name) session \(index) \(metric) joined")
                }
            }
        }
    }

    // MARK: - Worked out by hand

    func point(_ points: [BestEfforts.Point]?, _ size: Double) -> BestEfforts.Point? {
        return points?.first { $0.size == size }
    }

    func testByHand() throws {
        let interval = BestEfforts.curves(of: try sharedCase("one_hard_interval").activity)[0][.power]
        XCTAssertEqual(point(interval?.points, 300), BestEfforts.Point(size: 300, value: 300, start: 400, standingStill: 0))
        XCTAssertEqual(point(interval?.points, 600), BestEfforts.Point(size: 600, value: 225, start: 100, standingStill: 0))

        let pause = BestEfforts.curves(of: try sharedCase("pause").activity)[0]
        XCTAssertLessThan(try XCTUnwrap(point(pause[.power]?.points, 300)).value, 300)
        XCTAssertEqual(point(pause[.power]?.joined, 300), BestEfforts.Point(size: 300, value: 320, start: 200, standingStill: 0, paused: 100))
        XCTAssertEqual(point(pause[.pace]?.joined, 1000)?.value, 222.2)

        let redLight = BestEfforts.curves(of: try sharedCase("standing_still").activity)[0][.power]
        XCTAssertEqual(point(redLight?.points, 300), BestEfforts.Point(size: 300, value: 242.7, start: 300, standingStill: 40))
    }

    func cycling(_ columns: [String: [Double?]], events: [BestEfforts.Event] = []) -> BestEfforts.Activity {
        return BestEfforts.Activity(sessions: [BestEfforts.Session(sport: "cycling", startTime: 1000, totalElapsedTime: 900)], events: events, columns: columns)
    }

    func testNothingToCalculate() {
        let times = (0 ... 900).map { Optional(1000 + Double($0)) }
        func power(_ columns: [String: [Double?]]) -> BestEfforts.Curve? { return BestEfforts.curves(of: cycling(columns))[0][.power] }
        XCTAssertEqual(power([:]), BestEfforts.Curve())
        XCTAssertEqual(power(["timestamp": [1000], "power": [100]]), BestEfforts.Curve())
        XCTAssertEqual(power(["timestamp": times]), BestEfforts.Curve())
        XCTAssertEqual(power(["timestamp": times, "power": times.map { _ in nil }]), BestEfforts.Curve())
        XCTAssertEqual(power(["timestamp": times, "power": times.map { _ in 0 }]), BestEfforts.Curve(), "0 W all along: no power meter")
        XCTAssertEqual(power(["timestamp": times.map { _ in nil }, "power": times.map { _ in 100 }]), BestEfforts.Curve())
        XCTAssertEqual(power(["timestamp": times, "power": [100, 100]])?.points.isEmpty, true, "a column that is too short")
        XCTAssertTrue(BestEfforts.curves(of: BestEfforts.Activity(sessions: [], events: [], columns: [:])).isEmpty)
        XCTAssertEqual(power(["timestamp": times, "power": times.map { _ in 100 }])?.points.first,
                       BestEfforts.Point(size: 5, value: 100, start: 0, standingStill: nil), "no speed: standing still is not known")
        XCTAssertEqual(point(power(["timestamp": [1000, 1100, 1090, 1110, 1130], "power": [9, 9, 900, 200, 200]])?.points, 30),
                       BestEfforts.Point(size: 30, value: 200, start: 100, standingStill: nil), "a clock set back: only forward")
    }

    // MARK: - Any size, against every window

    /// Whole seconds, no pause nor hole: the best average is the largest sum of `seconds` values in a row
    func testAnyDurationIsExact() throws {
        var random = SeededGenerator(state: 186)
        for _ in 0 ..< 5 {
            var times: [Double?] = [1000]
            var watts: [Double?] = [0]
            var each: [Double] = [] // the power of each second
            while each.count < 900 {
                let step = Int.random(in: 1 ... 8, using: &random)
                let power = Double(Int.random(in: 0 ... 600, using: &random))
                times.append(1000 + Double(each.count + step))
                watts.append(power)
                each += [Double](repeating: power, count: step)
            }
            let sizes = (1 ... each.count).filter { $0 < 60 || $0 % 37 == 0 || $0 == each.count }.map(Double.init)
            let curve = BestEfforts.curves(of: cycling(["timestamp": times, "power": watts]),
                                           sizes: BestEfforts.Sizes(power: sizes, heartRate: [], climbRate: [], pace: []))[0][.power]
            let points = try XCTUnwrap(curve?.points)
            XCTAssertEqual(points.map { $0.size }, sizes)
            var sums = [0.0]
            for power in each { sums.append(sums[sums.count - 1] + power) }
            for p in points {
                let n = Int(p.size)
                let best = (0 ... each.count - n).map { sums[$0 + n] - sums[$0] }.max() ?? 0
                XCTAssertEqual(p.value, best / p.size, accuracy: 0.051, "\(n) s")
            }
        }
    }

    /// Times and sizes that aren't whole: sums of a start and a duration pass the last record by a rounding error
    func testFractionsOfSecondsStayInBounds() {
        var random = SeededGenerator(state: 7)
        for _ in 0 ..< 200 {
            var times: [Double] = [1_700_000_000.1]
            for _ in 0 ..< 60 { times.append((times[times.count - 1]) + Double.random(in: 0.05 ... 9, using: &random)) }
            let total = times[times.count - 1] - times[0]
            let session = BestEfforts.Session(sport: "running", startTime: times[0])
            let columns: [String: [Double?]] = ["timestamp": times, "power": times.map { $0 - times[0] }, "speed": times.map { _ in 3 },
                                                "distance": times.map { ($0 - times[0]) * 3 }]
            let sizes = BestEfforts.Sizes(power: [total, total / 3, total * 0.99], heartRate: [], climbRate: [total / 7], pace: [total * 3, total])
            let curves = BestEfforts.curves(of: BestEfforts.Activity(sessions: [session], events: [], columns: columns), sizes: sizes)[0]
            XCTAssertGreaterThanOrEqual(curves[.power]?.points.count ?? 0, 2)
            XCTAssertGreaterThanOrEqual(curves[.pace]?.points.count ?? 0, 1)
        }
    }

    // MARK: - FIT files

    /// The input made from a FIT file is what `fitjson activity` writes, and both parsing types give the same curves
    func testFitFilesGiveTheColumnsOfFitjson() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.samples.path).filter { $0.hasSuffix(".fit") }.sorted()
        XCTAssertFalse(files.isEmpty)
        var withPoints = 0
        for name in files {
            let data = try Data(contentsOf: Self.samples.appendingPathComponent(name))
            let generic = FitFile(data: data, parsingType: .generic)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(FitActivity.string(generic).utf8)) as? [String: Any])
            let messages = object["messages"] as? [String: [[String: Any]]] ?? [:]
            let records = object["records"] as? [String: Any]
            let expected = BestEfforts.curves(of: activity(sessions: messages["session"] ?? [], events: messages["event"] ?? [],
                                                           columns: records?["columns"] as? [String: [Any]] ?? [:]))
            XCTAssertEqual(BestEfforts.curves(of: BestEfforts.Activity(fitFile: generic)), expected, name)
            XCTAssertEqual(BestEfforts.curves(of: BestEfforts.Activity(fitFile: FitFile(data: data, parsingType: .fast))), expected, "\(name) fast")
            withPoints += expected.contains { $0.values.contains { !$0.points.isEmpty } } ? 1 : 0
        }
        XCTAssertGreaterThan(withPoints, 2)
    }

    func testTwelveHours() {
        let n = 43_200
        let times = (0 ... n).map { Optional(1000 + Double($0)) }
        let columns: [String: [Double?]] = [
            "timestamp": times, "power": (0 ... n).map { Double($0 * 7919 % 400) }, "heart_rate": (0 ... n).map { Double(100 + $0 / 60 % 70) },
            "speed": times.map { _ in 3 }, "distance": (0 ... n).map { Double($0 * 3) }, "altitude": (0 ... n).map { Double($0 / 10 % 900) }]
        let activity = BestEfforts.Activity(sessions: [BestEfforts.Session(sport: "running", startTime: 1000)], events: [], columns: columns)
        let started = Date()
        let curves = BestEfforts.curves(of: activity)[0]
        print("12 hours, 43,200 records: \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        XCTAssertEqual(curves[.power]?.points.last?.size, 10800)
        XCTAssertEqual(curves[.pace]?.points.last?.size, 42195)
    }
}

/// SplitMix64: the same activities on every run
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
