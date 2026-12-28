//
//  FitActivity.swift
//  FitJSONCore
//
//  `fitjson activity`: the whole file as one JSON document, for the ConnectStats server.
//  Faithful to FIT: messages and fields keep the names FitFileParser gives them, values
//  have scale and offset applied, nothing is derived except `efforts`, on request.
//  Choosing and summarising is the caller's job.
//
//    {
//      "schema": 1,
//      "incomplete": "truncated",          only if the file was not fully decoded (`incomplete`)
//      "messages": {                       every message except record, grouped by name
//        "session": [{"total_ascent": 258, "sport": "alpine_skiing", ...}],
//        "lap": [...], "device_info": [...], "time_in_zone": [...], ...
//      },
//      "records": {                        record messages, one array per field
//        "count": 1664,
//        "columns": {"timestamp": [...], "heart_rate": [152, null, ...], ...}
//      },
//      "efforts": {"version": 5, "sessions": [...]},   only with the option: see FitEfforts.swift
//      "units": {"session": {"total_ascent": "m"}, "record": {"heart_rate": "bpm"}}
//    }
//
//  Values:
//  - numbers as numbers, enums as their name, unknown enum values as today
//    (`garmin_product_5134`);
//  - times as UTC epoch seconds;
//  - positions in degrees, split into `<field>_lat` / `<field>_long` (`position_lat`,
//    `start_position_lat`, ...);
//  - arrays as JSON arrays, `null` for an invalid element;
//  - invalid values are left out; in records, a missing field is `null`;
//  - developer fields keep the `developer_` prefix.
//  Units are stated once per message name and field in `units`, never on each value.
//
//  Options:
//  - records: false leaves out `records` and the other high-volume messages (`streamMessages`),
//    leaving only summaries (the import step). `device_info` then has one entry per
//    `device_index`, with the latest value of each field (`lastPerDevice`).
//  - includeUnknown: true keeps fields the profile doesn't name (`*field_num_N`) and
//    messages it doesn't name (`mesg_num_N`).
//  - efforts: true adds the best effort curves. Also with `records: false`: they are calculated
//    from the file, not from the document.
//

import Foundation
import FitFileParser
import BestEfforts

public enum FitActivity {

    public static let schema = 1

    /// The `incomplete` value of a file that was not fully decoded, nil for a complete one:
    /// `truncated` (the data ends early) or `decode_error` (wrong CRC, or unreadable data).
    /// The document then has the messages read before the problem.
    public static func incomplete(_ fitFile: FitFile) -> String? {
        switch fitFile.decodeStatus {
        case .complete: return nil
        case .truncated: return "truncated"
        case .error: return "decode_error"
        }
    }

    public struct Options {
        public var records: Bool
        public var includeUnknown: Bool
        public var efforts: Bool
        public init(records: Bool = true, includeUnknown: Bool = false, efforts: Bool = false) {
            self.records = records
            self.includeUnknown = includeUnknown
            self.efforts = efforts
        }
    }

    /// Messages with one entry per second or per beat. Kept under `messages` in full output,
    /// left out with `records: false`.
    public static let streamMessages: Set<String> = [
        "hrv", "beat_intervals", "respiration_rate", "gps_metadata",
        "accelerometer_data", "gyroscope_data", "magnetometer_data", "barometer_data",
    ]

    /// Write the document for `fitFile` to `sink`.
    public static func write<Sink: JSONSink>(_ fitFile: FitFile, options: Options = Options(), to sink: inout Sink) {
        var units: [String: [String: String]] = [:]

        // Group messages by name, in file order within each name
        var groups: [String: [FitMessage]] = [:]
        var records: [FitMessage] = []
        for message in fitFile.messages {
            guard let name = messageName(message, includeUnknown: options.includeUnknown) else {
                continue
            }
            if name == "record" {
                if options.records {
                    records.append(message)
                }
            } else if options.records || !streamMessages.contains(name) {
                groups[name, default: []].append(message)
            }
        }

        sink.write("{\"schema\":\(schema),")
        if let incomplete = incomplete(fitFile) {
            sink.write("\"incomplete\":\(JSONFormat.string(incomplete)),")
        }
        sink.write("\"messages\":{")
        var firstGroup = true
        for name in JSONFormat.sortedKeys(groups.keys) {
            guard let messages = groups[name] else { continue }
            sink.write(firstGroup ? "" : ",")
            firstGroup = false
            sink.write(JSONFormat.string(name))
            sink.write(":[")
            var groupUnits = units[name] ?? [:]
            var objects = messages.map { jsonFields($0, includeUnknown: options.includeUnknown, units: &groupUnits) }
            if name == "device_info" && !options.records {
                objects = lastPerDevice(objects)
            }
            for (i, fields) in objects.enumerated() {
                var object = i == 0 ? "{" : ",{"
                for (j, field) in fields.enumerated() {
                    if j > 0 {
                        object.append(",")
                    }
                    object.append(JSONFormat.string(field.key))
                    object.append(":")
                    object.append(field.json)
                }
                object.append("}")
                sink.write(object)
            }
            sink.write("]")
            if !groupUnits.isEmpty {
                units[name] = groupUnits
            }
        }
        sink.write("}")

        if options.records {
            var recordUnits = units["record"] ?? [:]
            writeRecords(records, includeUnknown: options.includeUnknown, units: &recordUnits, to: &sink)
            if !recordUnits.isEmpty {
                units["record"] = recordUnits
            }
        }

        if options.efforts {
            sink.write(",\"efforts\":" + FitEfforts.json(BestEfforts.curves(of: BestEfforts.Activity(fitFile: fitFile))))
        }

        sink.write(",\"units\":{")
        var firstUnit = true
        for name in JSONFormat.sortedKeys(units.keys) {
            guard let fields = units[name] else { continue }
            var object = firstUnit ? "" : ","
            firstUnit = false
            object.append(JSONFormat.string(name))
            object.append(":{")
            for (j, key) in JSONFormat.sortedKeys(fields.keys).enumerated() {
                if j > 0 {
                    object.append(",")
                }
                object.append(JSONFormat.string(key))
                object.append(":")
                object.append(JSONFormat.string(fields[key] ?? ""))
            }
            object.append("}")
            sink.write(object)
        }
        sink.write("}}\n")
    }

    /// The whole document as a string.
    public static func string(_ fitFile: FitFile, options: Options = Options()) -> String {
        var sink = StringSink()
        write(fitFile, options: options, to: &sink)
        return sink.text
    }

    // MARK: - Records

    /// `"records":{"count":N,"columns":{...}}`, one array per field, `null` where a record
    /// lacks the field. Values go straight into their column; columns are written one by one.
    static func writeRecords<Sink: JSONSink>(_ records: [FitMessage], includeUnknown: Bool,
                                             units: inout [String: String], to sink: inout Sink) {
        var columnIndex: [String: Int] = [:]
        var columns: [[String]] = []
        for (row, record) in records.enumerated() {
            for field in jsonFields(record, includeUnknown: includeUnknown, sorted: false, units: &units) {
                let index: Int
                if let found = columnIndex[field.key] {
                    index = found
                } else {
                    index = columns.count
                    columnIndex[field.key] = index
                    var column = [String](repeating: "null", count: row)
                    column.reserveCapacity(records.count)
                    columns.append(column)
                }
                columns[index].append(field.json)
            }
            // records without some fields: pad their columns
            for index in columns.indices where columns[index].count == row {
                columns[index].append("null")
            }
        }

        sink.write(",\"records\":{\"count\":\(records.count),\"columns\":{")
        for (i, key) in JSONFormat.sortedKeys(columnIndex.keys).enumerated() {
            guard let index = columnIndex[key] else { continue }
            var column = i == 0 ? "" : ","
            column.append(JSONFormat.string(key))
            column.append(":[")
            column.append(columns[index].joined(separator: ","))
            column.append("]")
            sink.write(column)
        }
        sink.write("}}")
    }

    // MARK: - Devices

    /// One `device_info` per `device_index`, in order of first appearance: the fields of all its
    /// messages, each with its latest value. Some devices (Edge 840/1040/1050, fenix 8, FR570)
    /// repeat every sensor's status every few seconds, thousands of times per activity.
    /// Messages without `device_index` are kept as they are.
    static func lastPerDevice(_ objects: [[(key: String, json: String)]]) -> [[(key: String, json: String)]] {
        var merged: [[String: String]] = []
        var indexOf: [String: Int] = [:]
        for fields in objects {
            guard let device = fields.first(where: { $0.key == "device_index" })?.json else {
                merged.append(Dictionary(fields.map { ($0.key, $0.json) }, uniquingKeysWith: { _, last in last }))
                continue
            }
            if let i = indexOf[device] {
                for field in fields {
                    merged[i][field.key] = field.json
                }
            } else {
                indexOf[device] = merged.count
                merged.append(Dictionary(fields.map { ($0.key, $0.json) }, uniquingKeysWith: { _, last in last }))
            }
        }
        return merged.map { object in
            JSONFormat.sortedKeys(object.keys).map { (key: $0, json: object[$0] ?? "null") }
        }
    }

    // MARK: - Fields

    /// The message name, or nil to leave the message out
    static func messageName(_ message: FitMessage, includeUnknown: Bool) -> String? {
        let name = message.messageTypeDescription ?? "mesg_num_\(Int(message.messageType))"
        if !includeUnknown && name.hasPrefix("mesg_num_") {
            return nil
        }
        return name
    }

    /// True for a field the profile doesn't name
    static func isUnknownField(_ key: String) -> Bool {
        // byte search: String.contains goes through Foundation and is slow per field
        let needle = Array("field_num_".utf8)
        let bytes = Array(key.utf8)
        guard bytes.count >= needle.count else { return false }
        for start in 0...(bytes.count - needle.count) where bytes[start] == needle[0] {
            if bytes[start ..< start + needle.count].elementsEqual(needle) {
                return true
            }
        }
        return false
    }

    /// The message's fields as (key, JSON value), sorted by key. Units found go in `units`.
    static func jsonFields(_ message: FitMessage, includeUnknown: Bool, sorted: Bool = true,
                           units: inout [String: String]) -> [(key: String, json: String)] {
        var rv: [(key: String, json: String)] = []
        let fields = message.interpretedFields()
        rv.reserveCapacity(fields.count + 1)
        for (key, field) in fields {
            if !includeUnknown && isUnknownField(key) {
                continue
            }
            switch field.fitValue {
            case .valueUnit(let value, let unit):
                rv.append((key, JSONFormat.number(value)))
                units[key] = unit
            case .value(let value):
                rv.append((key, JSONFormat.number(value)))
            case .name(let name):
                if message.isArray(key: key) {
                    rv.append((key, array(name)))
                    if let unit = message.profileUnit(key: key) {
                        units[key] = unit
                    }
                } else {
                    rv.append((key, JSONFormat.string(name)))
                }
            case .time(let date):
                rv.append((key, JSONFormat.number(date.timeIntervalSince1970)))
            case .coordinate(let coordinate):
                rv.append((key + "_lat", JSONFormat.number(coordinate.latitude)))
                rv.append((key + "_long", JSONFormat.number(coordinate.longitude)))
                units[key + "_lat"] = "degrees"
                units[key + "_long"] = "degrees"
            case .invalid:
                continue
            }
        }
        if sorted {
            rv.sort { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
        }
        return rv
    }

    /// A "a|b|c" array as JSON: numbers stay numbers, names are strings, empty slots are null
    static func array(_ joined: String) -> String {
        var rv = "["
        for (i, element) in joined.split(separator: "|", omittingEmptySubsequences: false).enumerated() {
            if i > 0 {
                rv.append(",")
            }
            if element.isEmpty {
                rv.append("null")
            } else if let number = Double(element), number.isFinite, !element.contains("x"), !element.contains("X") {
                // numeric arrays are formatted by the C layer; Double() also reads hex, which no
                // number from it uses, so a name like "0x1f" stays a string
                rv.append(JSONFormat.number(number))
            } else {
                rv.append(JSONFormat.string(String(element)))
            }
        }
        rv.append("]")
        return rv
    }
}
