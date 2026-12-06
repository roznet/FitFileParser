//
//  FitUnitCache.swift
//  FitFileParser
//
//  The generated rzfit_swift_unit_for_field is a switch over every field name of the
//  profile, which Swift runs as a sequence of string comparisons. It is called for every
//  numeric value of every message, so its answers are cached per message number and field.
//  The cache is shared by all files and threads: a caller takes the table of one message
//  number, looks fields up in its copy, and merges back what it learnt.
//

import Foundation
import FitFileParserC

final class FitUnitCache {
    static let shared = FitUnitCache()

    struct Table {
        let mesg_num: FIT_UINT16
        // a nil value: looked up, no unit
        var units: [String: String?]
        var learnt = false

        mutating func unit(field: String) -> String? {
            if let cached = units[field] {
                return cached
            }
            let unit = rzfit_swift_unit_for_field(mesg_num: mesg_num, field: field)
            units[field] = .some(unit)
            learnt = true
            return unit
        }
    }

    private let lock = NSLock()
    private var tables: [FIT_UINT16: [String: String?]] = [:]

    func table(mesg_num: FIT_UINT16) -> Table {
        lock.lock()
        defer { lock.unlock() }
        return Table(mesg_num: mesg_num, units: tables[mesg_num] ?? [:])
    }

    func merge(_ table: Table) {
        guard table.learnt else { return }
        lock.lock()
        defer { lock.unlock() }
        tables[table.mesg_num, default: [:]].merge(table.units) { current, _ in current }
    }

    func unit(mesg_num: FIT_UINT16, field: String) -> String? {
        var t = table(mesg_num: mesg_num)
        let rv = t.unit(field: field)
        merge(t)
        return rv
    }
}
