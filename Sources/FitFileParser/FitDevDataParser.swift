//  MIT License
//
//  Created on 02/01/2019 for ConnectStats
//
//  Copyright (c) 2019 Brice Rosenzweig
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import Foundation
import FitFileParserC

/// Developer fields: their definitions (from `field_description` messages) and their
/// values in each data message.
///
/// Ported from the Objective-C `FitDevDataParser` so the library builds on Linux. The
/// output is kept identical, including these behaviours of the original:
/// - `fit_convert` only resets its developer data buffer for messages that carry developer
///   data, so a message without any gets the values of the last one that had some.
/// - Values are converted as `NSNumber` did: 32-bit unsigned values wrap through `Int32`,
///   64-bit values through `Int64`.
/// - If a 64-bit value is not exactly representable as a `Double`, the message gets no
///   developer values at all (the old `as? [String:Double]` bridge failed as a whole).
public class FitDevDataParser {
    private static let maxDevFields = 64
    private static let devDataBufferSize = 256

    private let devDataBuffer: UnsafeMutablePointer<FIT_UINT8>
    private var descriptions: [FIT_FIELD_DESCRIPTION_MESG] = []
    private var cacheUnits: [String: String] = [:]
    private let knownUnits: [String]

    init(knownUnits: [String]) {
        self.knownUnits = knownUnits
        self.devDataBuffer = UnsafeMutablePointer<FIT_UINT8>.allocate(capacity: FitDevDataParser.devDataBufferSize)
        self.devDataBuffer.initialize(repeating: 0, count: FitDevDataParser.devDataBufferSize)
    }

    deinit {
        devDataBuffer.deallocate()
    }

    /// Give `fit_convert` the buffer it fills with the developer data of each message.
    func initState(_ state: inout FIT_CONVERT_STATE) {
        state.dev_data_buffer = devDataBuffer
        state.dev_data_buffer_size = FIT_UINT16(FitDevDataParser.devDataBufferSize)
    }

    /// Record a `field_description` message.
    func recordDeveloperField(_ mesg: UnsafePointer<UInt8>) {
        guard descriptions.count < FitDevDataParser.maxDevFields else { return }
        let desc = UnsafeRawPointer(mesg).loadUnaligned(as: FIT_FIELD_DESCRIPTION_MESG.self)
        descriptions.append(desc)

        guard let key = FitDevDataParser.fieldName(desc), var unit = FitDevDataParser.units(desc) else { return }
        // if it matches a known unit, use that spelling for consistency (last match wins)
        let lower = unit.lowercased()
        for one in knownUnits where one.lowercased() == lower {
            unit = one
        }
        if !unit.isEmpty {
            if let native = FitDevDataParser.nativeName(desc) {
                // record both so later we can find it as native as well
                cacheUnits[native] = unit
            }
            cacheUnits[key] = unit
        }
    }

    /// Developer values of the current message, keyed by field name, or by the native field
    /// name when the developer field declares one. `nil` in the one case described above.
    /// - Parameters:
    ///   - mesgNum: the current message number
    ///   - devDataLength: `dev_data_buffer_index` of the convert state
    func parseData(mesgNum: FIT_MESG_NUM, devDataLength: Int) -> [FitFieldKey: Double]? {
        var rv: [FitFieldKey: Double] = [:]
        if devDataLength == 0 {
            return rv
        }
        var index = 0
        for desc in descriptions {
            guard (desc.native_mesg_num == mesgNum || desc.native_mesg_num == FIT_MESG_NUM_INVALID) && index < devDataLength else {
                continue
            }
            let size: Int
            switch desc.fit_base_type_id {
            case FIT_FIT_BASE_TYPE_ENUM, FIT_FIT_BASE_TYPE_SINT8, FIT_FIT_BASE_TYPE_BYTE,
                 FIT_FIT_BASE_TYPE_UINT8Z, FIT_FIT_BASE_TYPE_UINT8:
                size = 1
            case FIT_FIT_BASE_TYPE_SINT16, FIT_FIT_BASE_TYPE_UINT16Z, FIT_FIT_BASE_TYPE_UINT16:
                size = 2
            case FIT_FIT_BASE_TYPE_SINT32, FIT_FIT_BASE_TYPE_UINT32Z, FIT_FIT_BASE_TYPE_UINT32, FIT_FIT_BASE_TYPE_FLOAT32:
                size = 4
            case FIT_FIT_BASE_TYPE_FLOAT64, FIT_FIT_BASE_TYPE_SINT64, FIT_FIT_BASE_TYPE_UINT64Z, FIT_FIT_BASE_TYPE_UINT64:
                size = 8
            default:
                // strings and unknown types are skipped without moving the index
                continue
            }
            // the original read past the buffer here; stop instead
            guard index + size <= FitDevDataParser.devDataBufferSize else {
                break
            }
            let raw = UnsafeRawPointer(devDataBuffer + index)
            index += size

            var value: Double? = nil
            switch desc.fit_base_type_id {
            case FIT_FIT_BASE_TYPE_ENUM:
                let v = raw.load(as: FIT_ENUM.self)
                if v != FIT_ENUM_INVALID { value = Double(v) }
            case FIT_FIT_BASE_TYPE_SINT8:
                let v = raw.load(as: FIT_SINT8.self)
                if v != FIT_SINT8_INVALID { value = Double(v) }
            case FIT_FIT_BASE_TYPE_BYTE, FIT_FIT_BASE_TYPE_UINT8Z, FIT_FIT_BASE_TYPE_UINT8:
                let v = raw.load(as: FIT_UINT8.self)
                if v != FIT_UINT8_INVALID { value = Double(v) }
            case FIT_FIT_BASE_TYPE_SINT16:
                let v = raw.loadUnaligned(as: FIT_SINT16.self)
                if v != FIT_SINT16_INVALID { value = Double(v) }
            case FIT_FIT_BASE_TYPE_UINT16Z, FIT_FIT_BASE_TYPE_UINT16:
                let v = raw.loadUnaligned(as: FIT_UINT16.self)
                if v != FIT_UINT16_INVALID { value = Double(v) }
            case FIT_FIT_BASE_TYPE_SINT32:
                let v = raw.loadUnaligned(as: FIT_SINT32.self)
                if v != FIT_SINT32_INVALID { value = Double(v) }
            case FIT_FIT_BASE_TYPE_UINT32Z, FIT_FIT_BASE_TYPE_UINT32:
                let v = raw.loadUnaligned(as: FIT_UINT32.self)
                // numberWithInt: wrapped values above 2^31
                if v != FIT_UINT32_INVALID { value = Double(Int32(truncatingIfNeeded: v)) }
            case FIT_FIT_BASE_TYPE_FLOAT32:
                // invalid is all bits set (a NaN): compare the bits
                let bits = raw.loadUnaligned(as: FIT_UINT32.self)
                if bits != FIT_UINT32_INVALID { value = Double(Float(bitPattern: bits)) }
            case FIT_FIT_BASE_TYPE_FLOAT64:
                let bits = raw.loadUnaligned(as: FIT_UINT64.self)
                if bits != FIT_UINT64_INVALID { value = Double(bitPattern: bits) }
            case FIT_FIT_BASE_TYPE_SINT64:
                let v = raw.loadUnaligned(as: FIT_SINT64.self)
                if v != FIT_SINT64_INVALID {
                    guard let d = Double(exactly: v) else { return nil }
                    value = d
                }
            case FIT_FIT_BASE_TYPE_UINT64Z, FIT_FIT_BASE_TYPE_UINT64:
                let v = raw.loadUnaligned(as: FIT_UINT64.self)
                if v != FIT_UINT64_INVALID {
                    // numberWithLong: reinterpreted the value as signed
                    guard let d = Double(exactly: Int64(bitPattern: v)) else { return nil }
                    value = d
                }
            default:
                break
            }
            if let value = value, let name = FitDevDataParser.nativeName(desc) ?? FitDevDataParser.fieldName(desc) {
                rv[name] = value
            }
        }
        return rv
    }

    /// Native field number for each developer field that declares one, by field name.
    /// `nil` before any developer field description.
    public func nativeFields() -> [FitFieldKey: Int]? {
        if descriptions.isEmpty {
            return nil
        }
        var rv: [FitFieldKey: Int] = [:]
        for desc in descriptions where desc.native_field_num != FIT_FIELD_NUM_INVALID {
            if let name = FitDevDataParser.fieldName(desc) {
                rv[name] = Int(desc.native_field_num)
            }
        }
        return rv
    }

    /// Unit of each developer field, by field name and by native field name.
    /// `nil` before any developer field description.
    public func units() -> [FitFieldKey: String]? {
        if descriptions.isEmpty {
            return nil
        }
        return cacheUnits
    }

    // MARK: - helpers

    /// A NUL-terminated C string stored in a fixed-size array (imported as a tuple),
    /// read without going past the array. `nil` if it is not valid UTF-8.
    private static func string<T>(_ tuple: T) -> String? {
        var tuple = tuple
        return withUnsafeBytes(of: &tuple) { bytes -> String? in
            let utf8 = bytes[0..<(bytes.firstIndex(of: 0) ?? bytes.count)]
            // decoding replaces invalid sequences, so a round trip tells if it was valid
            // (String(validating:) needs a newer OS than the package supports)
            let decoded = String(decoding: utf8, as: UTF8.self)
            return decoded.utf8.elementsEqual(utf8) ? decoded : nil
        }
    }

    private static func fieldName(_ desc: FIT_FIELD_DESCRIPTION_MESG) -> String? {
        return string(desc.field_name)
    }

    private static func units(_ desc: FIT_FIELD_DESCRIPTION_MESG) -> String? {
        return string(desc.units)
    }

    /// The profile name of the native field this developer field duplicates, if any.
    /// Names match the removed Objective-C table, including its fallback for a message the
    /// profile does not define.
    private static func nativeName(_ desc: FIT_FIELD_DESCRIPTION_MESG) -> String? {
        guard desc.native_mesg_num != FIT_MESG_NUM_INVALID && desc.native_field_num != FIT_FIELD_NUM_INVALID else {
            return nil
        }
        let mesg = desc.native_mesg_num
        let field = FIT_UINT16(desc.native_field_num)
        let name = rzfit_swift_field_num_to_string(mesg_num: mesg, field_num: field, strings: [:])
        if name == "mesg_num_\(mesg)_field_num_\(field)" {
            return "MESG_NUM_\(mesg)_FIELD_\(field)"
        }
        return name
    }
}
