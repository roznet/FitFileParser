//
//  JSONWriter.swift
//  FitJSONCore
//
//  A small streaming JSON writer. It exists instead of JSONEncoder for two reasons:
//  - the output must be byte-identical on every platform (golden tests compare macOS and
//    Linux), so number and string formatting only use the Swift standard library, never
//    Foundation;
//  - large files must stream instead of building one big object graph in memory.
//

/// Where the JSON text goes. `String` conforms through `TextOutputStream`.
public protocol JSONSink {
    mutating func write(_ string: String)
}

/// Writes to the process standard output through libc buffering.
public struct StandardOutputSink: JSONSink {
    public init() {}
    public mutating func write(_ string: String) {
        print(string, terminator: "")
    }
}

/// Collects the output in memory.
public struct StringSink: JSONSink {
    public private(set) var text: String = ""
    public init() {}
    public mutating func write(_ string: String) {
        text.append(string)
    }
}

public enum JSONFormat {
    /// Format a double the same way on every platform.
    /// - Integral values within 2^53 print as integers (`12`, not `12.0`).
    /// - Others use Swift's shortest round-trip representation, which is exact.
    /// - NaN and infinity are not valid JSON and become `null`.
    public static func number(_ value: Double) -> String {
        if !value.isFinite {
            return "null"
        }
        if value == value.rounded(.towardZero) && Swift.abs(value) < 9_007_199_254_740_992.0 {
            if value == 0 {
                // keep -0 and 0 identical, both print as 0
                return "0"
            }
            return String(Int64(value))
        }
        return value.description
    }

    /// Quote and escape a string as JSON. Non-ASCII characters are written as UTF-8.
    public static func string(_ value: String) -> String {
        var rv = "\""
        rv.reserveCapacity(value.utf8.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": rv.append("\\\"")
            case "\\": rv.append("\\\\")
            case "\n": rv.append("\\n")
            case "\r": rv.append("\\r")
            case "\t": rv.append("\\t")
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16)
                    rv.append("\\u" + String(repeating: "0", count: 4 - hex.count) + hex)
                } else {
                    rv.unicodeScalars.append(scalar)
                }
            }
        }
        rv.append("\"")
        return rv
    }

    /// Byte order, so that sorting gives the same result on every platform.
    public static func sortedKeys<S: Sequence>(_ keys: S) -> [String] where S.Element == String {
        return keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }
}
