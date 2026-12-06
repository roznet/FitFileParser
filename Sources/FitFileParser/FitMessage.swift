//
//  fit_message.swift
//  fittestswift
//
//  Created by Brice Rosenzweig on 19/12/2018.
//  Copyright © 2018 Brice Rosenzweig. All rights reserved.
//

import Foundation
import FitFileParserC

/// This object contains all the information about a message in a FitFile
/// It will interpret the different fit types into the most relevant swift type
/// The key function will be interpretedFields()
///
/// It will keep tracks and can provide units as well as developer fields
///
public class FitMessage : Codable {
    
    /// The message type, which is the fit message number
    public let messageType : FitMessageType
    private let values : [FitFieldKey:Double]
    private let strings : [FitFieldKey:String]
    private let dates : [FitFieldKey:Date]
    private var devfields : [FitFieldKey:Double]?
    private var devunits : [FitFieldKey:String]?
    /// Keys of the string fields that hold an array (.generic only), nil when there are none
    private var arrayKeys : Set<FitFieldKey>?
       
    private enum CodingKeys: String, CodingKey {
            case messageType,values,strings,dates,devfields,devunits,arrayKeys
    }
    
    public var messageTypeDescription : String?{
        return rzfit_swift_string_from_mesg_num(messageType)
    }

    private var cacheInterpretation : [FitFieldKey:FitFieldValue]
    
    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.messageType = try FitMessageType(container.decode(Int.self, forKey: .messageType))
        self.values = try container.decode([String:Double].self, forKey: .values)
        self.strings = try container.decode([String:String].self, forKey: .strings)
        self.dates = try container.decode([String:Date].self, forKey: .dates)
        self.devfields = try container.decodeIfPresent([String:Double].self, forKey: .devfields)
        self.devunits = try container.decodeIfPresent([String:String].self, forKey: .devunits)
        self.arrayKeys = try container.decodeIfPresent(Set<String>.self, forKey: .arrayKeys)
        
        self.cacheInterpretation = [:]
    }

    public init(mesg_num  : FIT_MESG_NUM, mesg_values : [FitFieldKey:Double], mesg_enums : [FitFieldKey:String], mesg_dates : [FitFieldKey:Date]) {
        messageType = mesg_num
        values = mesg_values
        strings = mesg_enums
        dates = mesg_dates
        cacheInterpretation = [:]
        devfields = nil
        devunits = nil
    }
    
    
    public convenience init(mesg_num : FIT_MESG_NUM, withFitFields:[FitFieldKey:FitFieldValue]) {
        var ivalues : [FitFieldKey:Double] = [:]
        var ienums  : [FitFieldKey:String] = [:]
        var idates  : [FitFieldKey:Date]   = [:]
        
        for (key,field) in withFitFields {
            if let coord = field.coordinate{
                ivalues[ key + "_lat" ] = coord.latitude
                ivalues[ key + "_long" ] = coord.longitude
            }else if let d = field.value {
                ivalues[ key ] = d
            }else if let e = field.name {
                ienums[ key ] = e
            }else if let du = field.valueUnit {
                ivalues[ key ] = du.value
            }else if let da = field.time {
                idates[ key ] = da
            }
        }
        self.init(mesg_num: mesg_num, mesg_values: ivalues, mesg_enums: ienums, mesg_dates: idates)
    }
    
    func setArrayKeys(_ keys: Set<FitFieldKey>) {
        self.arrayKeys = keys
    }

    /// True if the field held several values in the file (`.generic` only). Its interpreted
    /// value is then a `.name` with the elements joined by "|", and an empty slot for an
    /// invalid element: numbers for a numeric array, names for an array of enums.
    public func isArray(key: FitFieldKey) -> Bool {
        return arrayKeys?.contains(key) ?? false
    }

    /// The unit the FIT profile gives a field, whatever its interpreted value: also for arrays,
    /// which are interpreted as `.name`. Nil for developer fields and fields without a unit.
    public func profileUnit(key: FitFieldKey) -> String? {
        return FitUnitCache.shared.unit(mesg_num: self.messageType, field: key)
    }

    func addDevFieldValues(fields:[FitFieldKey:Double],units:[FitFieldKey:String],native:[FitFieldKey:Int]) {
        self.devfields = fields
        self.devunits = units
    }
    
    public func interpretedFieldKeys() -> [FitFieldKey] {
        let interp = self.interpretedFields()
        var rv : [FitFieldKey] = []
        
        for (key,_) in interp {
            rv.append(key)
        }
        return rv
    }
    
    /// Returns the best swift interpretation for a specific the field in the message as a FitFieldValue
    public func interpretedField(key:FitFieldKey) -> FitFieldValue? {
        let interp = self.interpretedFields()
        return interp[key]
    }

    /// Returns the best swift interpretation for a specific the field in the message as a FitValue
    public func interpretedValue(key:FitFieldKey) -> FitValue? {
        let interp = self.interpretedFields()
        return interp[key]?.fitValue
    }

    /// Clear all cached value when memory need to be reclaimed. All value will then be recalculated if needed
    public func purgeCache() {
        self.cacheInterpretation = [:]
    }
    
    /// Returns the best swift interpretation of each of the field in the message
    /// Some of the interpration is generic or a function of knowledge on the field, for example times or coordinates
    /// the returned FitFieldValue
    /// - Returns: Array of keys to FitFieldValue
    public func interpretedFields() -> [FitFieldKey:FitFieldValue] {
        if self.cacheInterpretation.count > 0 {
            return self.cacheInterpretation
        }
        
        var rv :[String:FitFieldValue] = [:]
        rv.reserveCapacity(dates.count + values.count + strings.count + (devfields?.count ?? 0))
        // one lock and lookup per message, not per field
        var unitTable = FitUnitCache.shared.table(mesg_num: self.messageType)

        for (key,val) in dates {
            rv[key] = FitFieldValue(withTime: val)
        }
        for (key,val) in values {
            if( key.hasSuffix("_lat") ) {
                // field names hold "_lat" once, at the end (position_lat, start_position_lat...)
                let newkey = String(key.dropLast(4))
                let lon = newkey + "_long"
                let latitude = val * 180.0/2147483648.0 // SEMICIRCLE_TO_DEGREE
                if var longitude = values[lon] {
                    longitude = longitude * 180.0/2147483648.0 // SEMICIRCLE_TO_DEGREE
                    rv[ newkey ] = FitFieldValue(latitude: latitude, longitude: longitude)
                }
            }else if( key.hasSuffix( "_long") ){
                // handled by _lat
                continue
            }else if let unit = unitTable.unit(field: key) {
                rv[key] =  FitFieldValue(withValue: val, andUnit: unit)
            }else if( self.messageType == FitMessageType.field_description && key == "native_field_num" ){
                if let mesgnumstr = strings["native_mesg_num"], let fieldnum = FIT_UINT16(exactly: val) {
                    let mesgnum = rzfit_swift_string_to_mesg_num(mesgnumstr)
                    let native = rzfit_swift_field_num_to_string(mesg_num: mesgnum, field_num:fieldnum, strings: self.strings)
                    
                    rv[key] = FitFieldValue(withName: native)
                }else{
                    rv[key] = FitFieldValue(withValue: val)
                }
            }else{
                rv[key] = FitFieldValue(withValue: val )
            }
        }
        
        for (key,val) in strings {
            rv[ key ] = FitFieldValue(withName: val )
        }
        if let dev = self.devfields,
            let units = self.devunits{
            for (key,val) in dev {
                var useKey = "developer_"+key
                if rv[key] != nil {
                    useKey = "developer_"+key
                }
                if let unit = units[key] {
                    rv[ useKey ] = FitFieldValue(withValue: val, andUnit: unit, developer: true)
                }else{
                    rv[ useKey ] = FitFieldValue(withValue: val, developer: true)
                }
            }
        }
        FitUnitCache.shared.merge(unitTable)
        self.cacheInterpretation = rv
        return self.cacheInterpretation
    }
    
    public func units() -> [FitFieldKey:String] {
        var rv : [String:String] = [:]
        
        for field in values.keys {
            if let unit = FitUnitCache.shared.unit(mesg_num: self.messageType, field: field) {
                rv[field] = unit
            }
        }
        return rv
    }
}

extension FitMessage : CustomStringConvertible {
    public var description : String{
        var rv = [ "FitMessage<" ]
        if let name = self.messageTypeDescription {
            rv.append(name)
        }else{
            rv.append("mesg_num:\(self.messageType)")
        }
        var empty : Bool = true
        if self.dates.count > 0 {
            rv.append( " dates[\(self.dates.count)]" )
            empty = false
        }
        if self.strings.count > 0 {
            rv.append( " enums[\(self.strings.count)]" )
            empty = false
        }
        if self.values.count > 0 {
            rv.append( " values[\(self.values.count)]" )
            empty = false
        }
        if let devfields = self.devfields {
            if devfields.count > 0 {
                rv.append( " devfields[\(devfields.count)]")
            }
            empty = false
        }
        if empty {
            rv.append("empty")
        }
        rv.append(">")
        return rv.joined(separator: "")
    }

}

extension FitMessage : Equatable {
    public static func == (lhs: FitMessage, rhs: FitMessage) -> Bool {
        return
            lhs.messageType == rhs.messageType &&
            lhs.values == rhs.values &&
            lhs.strings == rhs.strings &&
            lhs.dates == rhs.dates &&
            lhs.devfields == rhs.devfields &&
            lhs.devunits == rhs.devunits
    }
}
