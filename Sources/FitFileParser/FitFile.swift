//
//  fit_file.swift
//  fittestswift
//
//  Created by Brice Rosenzweig on 16/12/2018.
//  Copyright © 2018 Brice Rosenzweig. All rights reserved.
//

import Foundation
import FitFileParserC

public typealias FitMessageType = FIT_MESG_NUM
public typealias FitFieldKey = String

extension String {
    public func isFitDeveloperField() -> Bool {
        return self.hasPrefix("developer_")
    }
}

/// The class FitFile will hold the parsed representation of a fit file
/// It will contains the messages that can be queries and organized by messages type
///   FitMessageType is an Int corresponding to the original Fit Message Number
///   FitMessage is an object containing the keys and values for the message
/// In addition while parsing the object will keep track of the superset of keys and a sample
/// for each message type
public class FitFile {
    public typealias Sample = (count:Int,one:FitFieldValue)
    
    public enum ParsingType { case generic, fast }
    
    /// How far decoding went. Messages read before a problem are kept in every case.
    public enum DecodeStatus {
        /// The end of the file was reached, and its CRC matches
        case complete
        /// The data ends before the length given in the file header
        case truncated
        /// Wrong CRC, or something the decoder can't read
        case error
    }
    
    /// The list of messages in the order they appeared in the original file
    public private(set) var messages : [FitMessage]
    /// The message Type contained in the file, in the order in which they appeared
    public private(set) var messageTypes : [FitMessageType]
    /// Whether the whole file was decoded. `.complete` when built from messages.
    /// Not a proof that the content is right: a file damaged before its CRC was computed is
    /// `.complete`, and some tools write a wrong CRC after good data.
    public private(set) var decodeStatus : DecodeStatus = .complete
    /// The messages in the order they appeared grouped by message type
    public private(set) var messagesByType : [FitMessageType:[FitMessage]]
    /// Information about the developer fields found in the files, like units and names
    public private(set) var devDataParser : FitDevDataParser?
    /// A holder of original file location if provided, nil if created from Data
    public private(set) var sourceURL : URL? = nil
    
    /// Construction to organize the data from alredy constructure fit structures
    /// - Parameter input: list of raw messages
    public init(  messages input: [FitMessage] ){
        var bldmsgnum : Set<FitMessageType> = []
        var bldmsgnumorder :[FitMessageType] = []
        var bldmsgbytype : [FitMessageType:[FitMessage]] = [:]
        for one in input {
            if !bldmsgnum.contains(one.messageType){
                bldmsgnum.insert(one.messageType)
                bldmsgnumorder.append(one.messageType)
            }
            if var prev = bldmsgbytype[one.messageType] {
                prev.append(one)
                bldmsgbytype[one.messageType] = prev
            }else{
                bldmsgbytype[one.messageType] = [ one ]
            }
        }
        messages = input
        messageTypes = bldmsgnumorder
        messagesByType = bldmsgbytype
        devDataParser = nil
    }
    
    /// Main constructor  that will parse the fit file and organize all the data in swift structures
    /// - Parameter data: data in fit format
    public init( data : Data, parsingType : ParsingType = .fast){
        // FIT_CONVERT_STATE holds a 64 KB message buffer: keep it off the stack
        let state = UnsafeMutablePointer<FIT_CONVERT_STATE>.allocate(capacity: 1)
        UnsafeMutableRawPointer(state).initializeMemory(as: UInt8.self, repeating: 0, count: MemoryLayout<FIT_CONVERT_STATE>.size)
        defer { state.deallocate() }
        var convert_return : FIT_CONVERT_RETURN = FIT_CONVERT_CONTINUE
        
        let dev_parser = FitDevDataParser(knownUnits: rzfit_swift_known_units())
        
        fit_set_reference_mesg_defs()
        
        FitConvert_Init(state, FIT_TRUE)
        dev_parser.initState(state)
        switch parsingType {
        case .fast:
            state.pointee.raw_mesg = 0;
        case .generic:
            state.pointee.raw_mesg = 1;
        }
        
        var bldmsg : [FitMessage] = []
        var bldmsgnum : Set<FitMessageType> = []
        var bldmsgnumorder : [FitMessageType] = []
        
        var devnative : [FitFieldKey:Int] = [:]
        var devunits : [FitFieldKey:String] = [:]
        let interp = FitInterpretMesg()
        // The whole file is passed at once: FIT_CONVERT_CONTINUE means the data ended before the
        // file did (truncated). Don't call again with the same data, it would be decoded a second
        // time from its first byte.
        data.withUnsafeBytes({ (ptrBuffer: UnsafeRawBufferPointer) in
            if let ptr = ptrBuffer.baseAddress {
                repeat {
                    convert_return = FitConvert_Read(state, ptr, FIT_UINT32(data.count))
                    
                    switch convert_return {
                    case FIT_CONVERT_MESSAGE_AVAILABLE:
                        let mesg = FitConvert_GetMessageNumber(state)
                        if !bldmsgnum.contains(mesg){
                            bldmsgnum.insert(mesg)
                            bldmsgnumorder.append(mesg)
                        }
                        if let uptr : UnsafePointer<UInt8> = FitConvert_GetMessageData(state) {
                            if( mesg == FitMessageType.field_description){
                                if state.pointee.raw_mesg == 1 {
                                    // raw mode keeps the fields in file order: rebuild the struct
                                    var desc = FIT_FIELD_DESCRIPTION_MESG()
                                    if fit_interp_to_reference(state, &desc, FIT_UINT16(MemoryLayout<FIT_FIELD_DESCRIPTION_MESG>.size)) == FIT_TRUE {
                                        dev_parser.recordDeveloperField(desc)
                                    }
                                } else {
                                    dev_parser.recordDeveloperField(UnsafeRawPointer(uptr).loadUnaligned(as: FIT_FIELD_DESCRIPTION_MESG.self))
                                }
                                if let _devunits = dev_parser.units(),
                                   let _devnative = dev_parser.nativeFields() {
                                    devunits = _devunits
                                    devnative = _devnative
                                }
                            }
                            if( state.pointee.raw_mesg == 1){
                                if interp.interpret(state){
                                    let fmesg = interp.build_fit_message()
                                    fmesg.addDevFieldValues(fields: dev_parser.parseData(state: state), units: devunits, native: devnative)
                                    
                                    bldmsg.append(fmesg)
                                }
                            }else{
                                if let fmesg = rzfit_swift_build_mesg(mesg_num: mesg, uptr: uptr)
                                {
                                    fmesg.addDevFieldValues(fields: dev_parser.parseData(state: state), units: devunits, native: devnative)
                                    
                                    bldmsg.append(fmesg)
                                }
                            }
                        }
                    default:
                    break
                }
            } while convert_return == FIT_CONVERT_MESSAGE_AVAILABLE
            }
        } )
        switch convert_return {
        case FIT_CONVERT_END_OF_FILE:
            decodeStatus = .complete
        case FIT_CONVERT_CONTINUE:
            decodeStatus = .truncated
        default:
            decodeStatus = .error
        }
        messages = bldmsg
        messageTypes = bldmsgnumorder
        messagesByType = [:]
        devDataParser = dev_parser
    }
    
    /// contructor that parses the data and keep record of the corresponding file path/name
    /// - Parameters:
    ///   - data: Data in fit file format
    ///   - fileURL: a url of the file the data came from
    public convenience init?(data: Data, fileURL:URL, parsingType : ParsingType = .fast){
        self.init(data: data, parsingType: parsingType)
        self.sourceURL = fileURL
    }
    
    /// Open and parse a file in fit format
    /// - Parameter file: URL pointing to a fit file
    public convenience init?( file :URL, parsingType : ParsingType = .fast){
        if let data = try? Data(contentsOf: file) {
            self.init(data: data, parsingType: parsingType)
            self.sourceURL = file
            
        }else{
            return nil
        }
    }
    
    /// Convenience function to find the number of messges for each FitMessageType
    /// - Returns: a  dictionary mapping FitMessageType to the count
    public func countByMessageType() -> [FitMessageType:Int] {
        var rv : [FitMessageType:Int] = [:]
        
        for message in messages {
            if let prev = rv[message.messageType] {
                rv[message.messageType] = prev + 1
            }else{
                rv[message.messageType] = 1
            }
        }
        return rv
    }
    
    /// array of messages for a given FitMessageType
    /// - Parameter forMessageType: the FitMessageType
    /// - Returns: Array
    public func messages(forMessageType:FitMessageType) -> [FitMessage] {
        if let found = self.messagesByType[forMessageType] {
            return found
        }
        var all : [FitMessage] = []
        for message in messages {
            
            if message.messageType == forMessageType {
                all.append(message)
            }
        }
        self.messagesByType[forMessageType] = all

        return all
    }
    
    /// Description for the message type
    /// - Parameter messageType: FitMessageType, the int of the message type i the file
    /// - Returns: description string extracted from the sdk name.
    public func messageTypeDescription( messageType:FitMessageType) -> String? {
        return rzfit_swift_string_from_mesg_num(messageType)
    }
    
    /// List of Message Type converted to its description String in the order received in the file
    /// - Returns: array of strings
    public func messageTypesDescriptions() -> [String] {
        var rv : [String] = []
        for one in messageTypes {
            let oneStr = rzfit_swift_string_from_mesg_num(one)
            rv.append(oneStr)
        }
        return rv
    }
    
    /// Reverse a description string to the original FitMessageType
    /// - Parameter forDescription: a string
    /// - Returns: FitMessageType or nil if string does not correspond to any type
    public static func messageType( forDescription : String) -> FitMessageType? {
        return rzfit_swift_string_to_mesg_num(forDescription)
    }
    
    /// Check if message type is available in the file
    /// - Parameter messageType: FitMessageType
    /// - Returns: true if at least one message of FitMessageType in the file
    public func hasMessageType( messageType:FitMessageType) -> Bool{
        return self.messageTypes.contains(messageType)
    }
    
    /// List of all the field keys encountered while parsing FitMessageType
    /// as the file is parsed, FitFile keeps track for each message of the superset
    /// of FitFieldKey with valid values
    /// - Parameter messageType: The FitMessageType
    /// - Returns: list of FieldKeys found
    public func fieldKeys( messageType: FitMessageType ) -> [FitFieldKey] {
        return Array(self.sampleValues(messageType: messageType).keys)
    }
    
    /// List a sample for each fieldkey encountered while parsing for a FitMessageType
    /// - Parameter messageType: The message type to look at
    /// - Returns: a Tuple with the number of valid value and a sample as FitFieldValue
    public func sampleValues( messageType: FitMessageType) -> [FitFieldKey:Sample] {
        var rv : [FitFieldKey:Sample] = [:]
        let forMessages = self.messages(forMessageType: messageType)
        for one in forMessages {
            for (key,val) in one.interpretedFields() {
                
                if rv[key] == nil {
                    rv[key] = (count:1,one:val)
                }else{
                    rv[key]?.count += 1
                }
            }
        }
        return rv
    }
    
    /// Clear all cached value when memory need to be reclaimed. All value will then be recalculated if needed
    public func purgeCache() {
        for message in self.messages {
            message.purgeCache()
        }
    }

}
