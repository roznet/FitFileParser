//
//  FitDump.swift
//  FitJSONCore
//
//  `fitjson dump`: every message and every interpreted field, one JSON object per line.
//  This is also the golden-test format, so it mirrors the public Swift API exactly
//  (FitMessage.interpretedFields() and FitValue), with no renaming and no filtering.
//
//  One line per message:
//    {"index":3,"mesg_num":20,"message":"record","fields":{...}}
//  Fields are sorted by key (byte order). Each field is an object whose key says which
//  FitValue case it is:
//    {"value":152,"unit":"bpm"}     .valueUnit
//    {"value":3}                    .value
//    {"name":"running"}             .name
//    {"time":1795000000}            .time, UTC epoch seconds
//    {"lat":45.1,"long":6.2}        .coordinate, degrees
//    {"invalid":true}               .invalid
//  Developer fields add "developer":true.
//

import Foundation
import FitFileParser

public enum FitDump {

    /// Write one line per message of `fitFile` to `sink`.
    public static func write<Sink: JSONSink>(_ fitFile: FitFile, to sink: inout Sink) {
        for (index, message) in fitFile.messages.enumerated() {
            sink.write(line(index: index, message: message))
            sink.write("\n")
        }
    }

    /// The whole dump as a string.
    public static func string(_ fitFile: FitFile) -> String {
        var sink = StringSink()
        write(fitFile, to: &sink)
        return sink.text
    }

    /// The JSON line for one message, without the trailing newline.
    public static func line(index: Int, message: FitMessage) -> String {
        let fields = message.interpretedFields()
        var rv = "{\"index\":\(index),\"mesg_num\":\(Int(message.messageType)),\"message\":"
        rv.append(JSONFormat.string(message.messageTypeDescription ?? "mesg_num_\(Int(message.messageType))"))
        rv.append(",\"fields\":{")
        var first = true
        for key in JSONFormat.sortedKeys(fields.keys) {
            guard let field = fields[key] else { continue }
            if !first {
                rv.append(",")
            }
            first = false
            rv.append(JSONFormat.string(key))
            rv.append(":")
            rv.append(fieldObject(field))
        }
        rv.append("}}")
        return rv
    }

    /// The JSON object for one interpreted field.
    public static func fieldObject(_ field: FitFieldValue) -> String {
        var rv: String
        switch field.fitValue {
        case .valueUnit(let value, let unit):
            rv = "{\"value\":\(JSONFormat.number(value)),\"unit\":\(JSONFormat.string(unit))"
        case .value(let value):
            rv = "{\"value\":\(JSONFormat.number(value))"
        case .name(let name):
            rv = "{\"name\":\(JSONFormat.string(name))"
        case .time(let date):
            rv = "{\"time\":\(JSONFormat.number(date.timeIntervalSince1970))"
        case .coordinate(let coordinate):
            rv = "{\"lat\":\(JSONFormat.number(coordinate.latitude)),\"long\":\(JSONFormat.number(coordinate.longitude))"
        case .invalid:
            rv = "{\"invalid\":true"
        }
        if field.developer {
            rv.append(",\"developer\":true")
        }
        rv.append("}")
        return rv
    }
}
