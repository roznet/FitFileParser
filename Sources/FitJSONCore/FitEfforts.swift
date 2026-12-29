//
//  FitEfforts.swift
//  FitJSONCore
//
//  The best effort curves of `fitjson`, in the form the ConnectStats server stores them:
//
//    {
//      "version": 6,                       BestEfforts.version, of the definition
//      "sessions": [                       one per session message, in the same order
//        {"climb_rate": {"joined": null, "points": []},
//         "developer_power": {...}, "hr": {...}, "pace": {...},
//         "power": {"joined": [[300, 320, 200, 0, 100]], "points": [[5, 410, 1203, 0], ...]}}
//      ]
//    }
//
//  - a point is [seconds or metres, value, start_s, standing_still_s or null]; one of `joined` has paused_s too;
//  - every session has every metric. `points` [] was not recorded, is too short or isn't for that sport;
//  - `joined` is null when joining across pauses is never better;
//  - "not calculated" is no curves at all, never empty ones: without the option there is no `efforts`, and for a
//    document without its records (`--no-records`) `efforts` has "sessions": null.
//

import Foundation
import FitFileParser
import BestEfforts

public enum FitEfforts {

    /// The object above. nil is "not calculated".
    public static func json(_ curves: [[BestEfforts.Metric: BestEfforts.Curve]]?) -> String {
        let sessions = curves.map { "[" + $0.map(session).joined(separator: ",") + "]" } ?? "null"
        return "{\"version\":\(BestEfforts.version),\"sessions\":\(sessions)}"
    }

    static func session(_ curves: [BestEfforts.Metric: BestEfforts.Curve]) -> String {
        let metrics = JSONFormat.sortedKeys(BestEfforts.Metric.allCases.map { $0.rawValue })
        return "{" + metrics.map { name in
            let curve = BestEfforts.Metric(rawValue: name).flatMap { curves[$0] } ?? BestEfforts.Curve()
            let joined = curve.joined.isEmpty ? "null" : points(curve.joined, paused: true)
            return "\(JSONFormat.string(name)):{\"joined\":\(joined),\"points\":\(points(curve.points, paused: false))}"
        }.joined(separator: ",") + "}"
    }

    static func points(_ points: [BestEfforts.Point], paused: Bool) -> String {
        return "[" + points.map { p in
            let still = p.standingStill.map(JSONFormat.number) ?? "null"
            let values = [JSONFormat.number(p.size), JSONFormat.number(p.value), JSONFormat.number(p.start), still]
            return "[" + (values + (paused ? [JSONFormat.number(p.paused)] : [])).joined(separator: ",") + "]"
        }.joined(separator: ",") + "]"
    }

    // MARK: - From a document

    /// The curves of a document of `fitjson activity`: `messages.session`, `messages.event` and `records.columns`, all
    /// that is read. Test files that are no FIT files, such as the shared cases, go through the same calculation.
    /// - Returns: nil when it isn't such a document
    public static func json(document data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = object["messages"] as? [String: Any] else {
            return nil
        }
        guard let records = object["records"] as? [String: Any] else {
            return json(nil)
        }
        return json(BestEfforts.curves(of: activity(sessions: messages["session"] as? [[String: Any]] ?? [],
                                                    events: messages["event"] as? [[String: Any]] ?? [],
                                                    columns: records["columns"] as? [String: [Any]] ?? [:])))
    }

    static func activity(sessions: [[String: Any]], events: [[String: Any]], columns: [String: [Any]]) -> BestEfforts.Activity {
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
}
