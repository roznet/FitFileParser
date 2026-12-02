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
/// Each data message is decoded with its own developer field definitions (field number,
/// size and developer data index, kept by `fit_convert`), matched to the `field_description`
/// with the same developer data index and field number, as the Garmin SDKs do. Values are
/// raw (developer fields have no profile scale), and invalid values are dropped.
public class FitDevDataParser {
    /// developer data of one message: up to 255 fields of up to 255 bytes
    private static let devDataBufferSize = Int(FIT_UINT16.max)

    private struct Key: Hashable {
        let developerDataIndex: FIT_UINT8
        let fieldNumber: FIT_UINT8
    }

    private let devDataBuffer: UnsafeMutablePointer<FIT_UINT8>
    private var descriptions: [Key: FIT_FIELD_DESCRIPTION_MESG] = [:]
    /// in the order received, for nativeFields()
    private var descriptionOrder: [Key] = []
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
    func initState(_ state: UnsafeMutablePointer<FIT_CONVERT_STATE>) {
        state.pointee.dev_data_buffer = devDataBuffer
        state.pointee.dev_data_buffer_size = FIT_UINT16(FitDevDataParser.devDataBufferSize)
    }

    /// Record a `field_description` message, in the layout of its generated struct (in
    /// .generic mode, convert it with fit_interp_to_reference first). A later one with the
    /// same developer data index and field number replaces the earlier one.
    func recordDeveloperField(_ desc: FIT_FIELD_DESCRIPTION_MESG) {
        let key = Key(developerDataIndex: desc.developer_data_index, fieldNumber: desc.field_definition_number)
        if descriptions[key] == nil {
            descriptionOrder.append(key)
        }
        descriptions[key] = desc

        guard let name = FitDevDataParser.fieldName(desc), var unit = FitDevDataParser.units(desc) else { return }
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
            cacheUnits[name] = unit
        }
    }

    /// Developer values of the message just decoded, keyed by field name, or by the native
    /// field name when the developer field declares one. Empty if it has no developer data.
    func parseData(state: UnsafePointer<FIT_CONVERT_STATE>) -> [FitFieldKey: Double] {
        var rv: [FitFieldKey: Double] = [:]
        let count = Int(FitConvert_GetDevFieldCount(state))
        guard count > 0, let defs = FitConvert_GetDevFieldDefs(state) else {
            return rv
        }
        let available = min(Int(state.pointee.dev_data_buffer_index), FitDevDataParser.devDataBufferSize)
        let swapped = FitConvert_IsDevDataSwapped(state) == FIT_TRUE
        var offset = 0
        for i in 0..<count {
            let def = defs[i]
            let size = Int(def.size)
            defer { offset += size }
            guard offset + size <= available,
                  let desc = descriptions[Key(developerDataIndex: def.developer_data_index, fieldNumber: def.field_num)],
                  let value = FitDevDataParser.value(UnsafeRawPointer(devDataBuffer + offset), size: size, baseType: desc.fit_base_type_id, swapped: swapped),
                  let name = FitDevDataParser.nativeName(desc) ?? FitDevDataParser.fieldName(desc) else {
                continue
            }
            rv[name] = value
        }
        return rv
    }

    /// A numeric value (the first element of an array), nil if invalid, or for strings and
    /// unknown types.
    /// Invalid values are the FIT ones for each base type (0 for the z types).
    /// swapped: the bytes are in the other byte order.
    private static func value(_ raw: UnsafeRawPointer, size: Int, baseType: FIT_UINT8, swapped: Bool) -> Double? {
        func bytes<T: FixedWidthInteger>(_ type: T.Type) -> T {
            let v = raw.loadUnaligned(as: T.self)
            return swapped ? v.byteSwapped : v
        }
        func load<T: FixedWidthInteger>(_ type: T.Type, invalid: T) -> Double? {
            guard size >= MemoryLayout<T>.size else { return nil }
            let v = bytes(T.self)
            return v == invalid ? nil : Double(v)
        }
        switch baseType {
        case FIT_FIT_BASE_TYPE_ENUM, FIT_FIT_BASE_TYPE_UINT8, FIT_FIT_BASE_TYPE_BYTE:
            return load(FIT_UINT8.self, invalid: 0xFF)
        case FIT_FIT_BASE_TYPE_UINT8Z:
            return load(FIT_UINT8.self, invalid: 0)
        case FIT_FIT_BASE_TYPE_SINT8:
            return load(FIT_SINT8.self, invalid: FIT_SINT8.max)
        case FIT_FIT_BASE_TYPE_SINT16:
            return load(FIT_SINT16.self, invalid: FIT_SINT16.max)
        case FIT_FIT_BASE_TYPE_UINT16:
            return load(FIT_UINT16.self, invalid: FIT_UINT16.max)
        case FIT_FIT_BASE_TYPE_UINT16Z:
            return load(FIT_UINT16.self, invalid: 0)
        case FIT_FIT_BASE_TYPE_SINT32:
            return load(FIT_SINT32.self, invalid: FIT_SINT32.max)
        case FIT_FIT_BASE_TYPE_UINT32:
            return load(FIT_UINT32.self, invalid: FIT_UINT32.max)
        case FIT_FIT_BASE_TYPE_UINT32Z:
            return load(FIT_UINT32.self, invalid: 0)
        case FIT_FIT_BASE_TYPE_SINT64:
            return load(FIT_SINT64.self, invalid: FIT_SINT64.max)
        case FIT_FIT_BASE_TYPE_UINT64:
            return load(FIT_UINT64.self, invalid: FIT_UINT64.max)
        case FIT_FIT_BASE_TYPE_UINT64Z:
            return load(FIT_UINT64.self, invalid: 0)
        case FIT_FIT_BASE_TYPE_FLOAT32:
            // invalid is all bits set (a NaN): compare the bits
            guard size >= 4 else { return nil }
            let bits = bytes(FIT_UINT32.self)
            return bits == FIT_UINT32.max ? nil : Double(Float(bitPattern: bits))
        case FIT_FIT_BASE_TYPE_FLOAT64:
            guard size >= 8 else { return nil }
            let bits = bytes(FIT_UINT64.self)
            return bits == FIT_UINT64.max ? nil : Double(bitPattern: bits)
        default:
            return nil
        }
    }

    /// Native field number for each developer field that declares one, by field name.
    /// `nil` before any developer field description.
    public func nativeFields() -> [FitFieldKey: Int]? {
        if descriptions.isEmpty {
            return nil
        }
        var rv: [FitFieldKey: Int] = [:]
        for key in descriptionOrder {
            guard let desc = descriptions[key], desc.native_field_num != FIT_FIELD_NUM_INVALID else { continue }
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
    /// profile does not define (MESG_NUM_x_FIELD_y).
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
