//
//  Activity+FitFile.swift
//  BestEfforts
//
//  The input of the calculation from a parsed FIT file: the same values as the columns of `fitjson activity`.
//

import FitFileParser

extension BestEfforts.Activity {

    /// The record fields that the calculation reads
    static let recordFields = ["power", "developer_power", "developer_Power", "heart_rate", "distance", "enhanced_speed", "speed",
                               "enhanced_altitude", "altitude"]

    /// Either parsing type gives the same curves. Check `fitFile.decodeStatus` for a damaged file: this has what could be read.
    public init(fitFile: FitFile) {
        func time(_ message: FitMessage, _ key: String) -> Double? {
            return message.interpretedField(key: key)?.time?.timeIntervalSince1970
        }
        func number(_ message: FitMessage, _ key: String) -> Double? {
            let field = message.interpretedField(key: key)
            return field?.valueUnit?.value ?? field?.value
        }
        func name(_ message: FitMessage, _ key: String) -> String? {
            return message.interpretedField(key: key)?.name
        }
        func messages(_ type: String) -> [FitMessage] {
            return FitFile.messageType(forDescription: type).map { fitFile.messages(forMessageType: $0) } ?? []
        }

        let records = messages("record")
        var columns: [String: [Double?]] = ["timestamp": records.map { time($0, "timestamp") }]
        for field in BestEfforts.Activity.recordFields {
            let column = records.map { number($0, field) }
            if column.contains(where: { $0 != nil }) {
                columns[field] = column
            }
        }
        self.init(
            sessions: messages("session").map {
                BestEfforts.Session(sport: name($0, "sport"), subSport: name($0, "sub_sport"),
                                    startTime: time($0, "start_time"), totalElapsedTime: number($0, "total_elapsed_time"))
            },
            events: messages("event").map {
                BestEfforts.Event(event: name($0, "event"), eventType: name($0, "event_type"), timestamp: time($0, "timestamp"))
            },
            columns: columns)
    }
}
