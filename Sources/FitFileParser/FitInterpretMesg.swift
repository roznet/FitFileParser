//
//  FitInterpretMesg.swift
//  FitFileParser
//
//  Swift side of the generic interpreter (fit_interpret.c): owns the C state and turns the
//  interpreted fields of each message into a FitMessage.
//
//  Created by Brice Rosenzweig on 19/12/2020.
//

import Foundation
import FitFileParserC

final class FitInterpretMesg {
    private let state: UnsafeMutablePointer<FIT_INTERP_STATE>
    private let dynamicOffsets: UnsafePointer<FIT_UINT32>
    private let dynamicLengths: UnsafePointer<FIT_UINT32>

    init() {
        state = UnsafeMutablePointer<FIT_INTERP_STATE>.allocate(capacity: 1)
        fit_interp_init(state)
        let base = UnsafeRawPointer(state)
        dynamicOffsets = (base + MemoryLayout<FIT_INTERP_STATE>.offset(of: \FIT_INTERP_STATE.dynamic_offsets)!).assumingMemoryBound(to: FIT_UINT32.self)
        dynamicLengths = (base + MemoryLayout<FIT_INTERP_STATE>.offset(of: \FIT_INTERP_STATE.dynamic_lengths)!).assumingMemoryBound(to: FIT_UINT32.self)
    }

    deinit {
        fit_interp_free(state)
        state.deallocate()
    }

    /// Interpret the message `convert` just decoded.
    func interpret(_ convert: UnsafePointer<FIT_CONVERT_STATE>) -> Bool {
        return fit_interp_message(state, convert) == FIT_TRUE
    }

    /// The fields of the last interpreted message, valid until the next `interpret`.
    func fieldsPointer() -> UnsafePointer<FIT_INTERP_FIELD> {
        // fields is the first member of FIT_INTERP_STATE, so it starts at the same address
        return UnsafeRawPointer(state).assumingMemoryBound(to: FIT_INTERP_FIELD.self)
    }

    /// Dynamic string `index` of the last message. Invalid UTF-8 gives "", as the
    /// Objective-C version did (NSString returned nil).
    func dynamicString(_ index: Int) -> String {
        let count = Int(state.pointee.dynamic_count)
        guard index >= 0 && index < count, let bytes = state.pointee.dynamic_bytes else {
            return ""
        }
        let offset = Int(dynamicOffsets[index])
        let length = Int(dynamicLengths[index])
        let utf8 = UnsafeRawBufferPointer(start: UnsafeRawPointer(bytes) + offset, count: length)
        let decoded = String(decoding: utf8, as: UTF8.self)
        return decoded.utf8.elementsEqual(utf8) ? decoded : ""
    }

    func build_fit_message() -> FitMessage{
        var doubles : [String:Double] = [:]
        var strings : [String:String] = [:]
        var dates   : [String:Date]   = [:]
        var arrays  : Set<String>     = []
        
        // Read the fields in place: copying FIT_INTERP_FIELD (several KB) per message is slow
        let fields_ptr = self.fieldsPointer()
        let global_mesg_num = fields_ptr.pointee.global_mesg_num
        let string_count = fields_ptr.pointee.string_count
        let double_count = fields_ptr.pointee.double_count
        let date_count = fields_ptr.pointee.date_count
        let base = UnsafeRawPointer(fields_ptr)
        func lookup<T>(_ path: PartialKeyPath<FIT_INTERP_FIELD>, _ type: T.Type) -> UnsafePointer<T> {
            return (base + MemoryLayout<FIT_INTERP_FIELD>.offset(of: path)!).assumingMemoryBound(to: T.self)
        }

        let string_fields_lookup = lookup(\FIT_INTERP_FIELD.string_fields, FIT_UINT16.self)
        let double_fields_lookup = lookup(\FIT_INTERP_FIELD.double_fields, FIT_UINT16.self)
        let date_fields_lookup = lookup(\FIT_INTERP_FIELD.date_fields, FIT_UINT16.self)

        let string_values_lookup = lookup(\FIT_INTERP_FIELD.string_values, FIT_UINT32.self)
        let string_types_lookup = lookup(\FIT_INTERP_FIELD.string_types, FIT_UINT8.self)
        let string_is_array_lookup = lookup(\FIT_INTERP_FIELD.string_is_array, FIT_UINT8.self)
        let double_values_lookup = lookup(\FIT_INTERP_FIELD.double_values, Double.self)
        let date_values_lookup = lookup(\FIT_INTERP_FIELD.date_values, TimeInterval.self)

        // A typed value as .fast gives it: the name, and for masked types (message_index,
        // left_right_balance) the masked value in <field>_value; for offset types (workout_hr,
        // workout_power) the value in <field> and the unit name in <field>_unit
        func setTyped(_ field: String, _ fit_type: FIT_UINT8, _ val: FIT_UINT32) {
            if let scaled = rzfit_swift_scaled_value_for_type(fit_type: fit_type, val: val) {
                // a number (weight), unless it is one of the named values of the type
                doubles[field] = scaled
                return
            }
            let name = rzfit_swift_string_for_type(fit_type: fit_type, val: val)
            if let typed = rzfit_swift_value_for_type(fit_type: fit_type, val: val) {
                if typed.offset {
                    doubles[field] = typed.value
                    strings[field + "_unit"] = name
                } else {
                    strings[field] = name
                    doubles[field + "_value"] = typed.value
                }
            } else {
                strings[field] = name
            }
        }

        // String field i: a string from the file or a numeric array (dynamic string), an
        // array of typed values (raw values "a|b|c" to name, empty slots stay empty), or a
        // typed value
        func setString(_ field: String, _ i: Int) {
            let fit_type : FIT_UINT8 = string_types_lookup[i]
            let val : FIT_UINT32 = string_values_lookup[i]
            if fit_type == FIT_TYPE_DYNAMIC_STRING {
                strings[field] = self.dynamicString(Int(val))
                if string_is_array_lookup[i] == 2 {
                    arrays.insert(field)
                }
            } else if string_is_array_lookup[i] == 1 {
                arrays.insert(field)
                strings[field] = self.dynamicString(Int(val))
                    .split(separator: "|", omittingEmptySubsequences: false)
                    .map { raw -> String in
                        guard let v = FIT_UINT32(raw) else { return "" }
                        return rzfit_swift_string_for_type(fit_type: fit_type, val: v)
                    }
                    .joined(separator: "|")
            } else {
                setTyped(field, fit_type, val)
            }
        }

        var incomplete : [Int] = []
        for ii  in 0..<string_count{
            let i = Int(ii)
            let field = rzfit_swift_field_num_to_string(mesg_num: global_mesg_num,
                                                        field_num: string_fields_lookup[i],
                                                        strings: strings)
            if field != "__INCOMPLETE__" {
                setString(field, i)
            }
            else{
                incomplete.append( i )
            }
        }
        for i in incomplete{
            let field = rzfit_swift_field_num_to_string(mesg_num: global_mesg_num,
                                                        field_num: string_fields_lookup[i],
                                                        strings: strings)
            if field != "__INCOMPLETE__" {
                setString(field, i)
            }
        }
        
        for ii in 0..<double_count{
            let i = Int(ii)
            let field = rzfit_swift_field_num_to_string(mesg_num: global_mesg_num,
                                                        field_num: double_fields_lookup[i],
                                                        strings: strings)
            doubles[field] = double_values_lookup[i]
        }
        for ii in 0..<date_count{
            let i = Int(ii)
            let field = rzfit_swift_field_num_to_string(mesg_num: global_mesg_num,
                                                        field_num: date_fields_lookup[i],
                                                        strings: strings)
            dates[field] = Date(timeIntervalSinceReferenceDate: date_values_lookup[i])
        }


        let fmesg = FitMessage(mesg_num: global_mesg_num, mesg_values: doubles, mesg_enums: strings, mesg_dates: dates)
        if !arrays.isEmpty {
            fmesg.setArrayKeys(arrays)
        }
        return fmesg
    }
}
