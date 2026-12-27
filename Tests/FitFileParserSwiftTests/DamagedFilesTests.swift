//
//  DamagedFilesTests.swift
//  FitFileParserSwiftTests
//
//  Damaged files: definitions read from the wrong position have odd field sizes, and truncated
//  files end in the middle of a message. Parsing must end, stay inside its buffers and not
//  invent data. Every file here is made up.
//  Run with `swift test --sanitize=address` to see reads past a buffer.
//

import XCTest
@testable import FitFileParser
@testable import FitJSONCore

final class DamagedFilesTests: XCTestCase {

    struct BaseType {
        let name: String
        let id: UInt8
        let size: Int
        /// little-endian bytes of a small value
        let bytes: (Int) -> [UInt8]
    }

    static func integer(_ size: Int) -> (Int) -> [UInt8] {
        return { value in (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
    }

    let baseTypes: [BaseType] = [
        BaseType(name: "uint8", id: 0x02, size: 1, bytes: integer(1)),
        BaseType(name: "sint16", id: 0x83, size: 2, bytes: integer(2)),
        BaseType(name: "uint16", id: 0x84, size: 2, bytes: integer(2)),
        BaseType(name: "sint32", id: 0x85, size: 4, bytes: integer(4)),
        BaseType(name: "uint32", id: 0x86, size: 4, bytes: integer(4)),
        BaseType(name: "float32", id: 0x88, size: 4, bytes: { v in withUnsafeBytes(of: Float(v).bitPattern.littleEndian) { Array($0) } }),
        BaseType(name: "float64", id: 0x89, size: 8, bytes: { v in withUnsafeBytes(of: Double(v).bitPattern.littleEndian) { Array($0) } }),
        BaseType(name: "sint64", id: 0x8E, size: 8, bytes: integer(8)),
        BaseType(name: "uint64", id: 0x8F, size: 8, bytes: integer(8)),
    ]

    /// A file with one record message. The CRC is left at 0: it is only checked at the end,
    /// after the messages.
    func file(fields: [(num: UInt8, baseType: UInt8, data: [UInt8])]) -> Data {
        var body: [UInt8] = [0x40, 0, 0, 20, 0, UInt8(fields.count)]
        for field in fields {
            body += [field.num, UInt8(field.data.count), field.baseType]
        }
        body.append(0x00)
        for field in fields {
            body += field.data
        }
        let length = (0..<4).map { UInt8(truncatingIfNeeded: body.count >> (8 * $0)) }
        return Data([14, 0x20, 0, 0] + length + Array(".FIT".utf8) + [0, 0] + body + [0, 0])
    }

    /// Field 200 of record is not in the profile: no scale, no type.
    func unknownField(_ message: FitMessage) -> FitFieldValue? {
        let fields = message.interpretedFields()
        return fields.first { $0.key.contains("field_num_200") }?.value
    }

    /// Any size: whole elements are read, the bytes left over are ignored, and the next field is
    /// read from its own position. Sizes 253 to 255 of 2, 4 and 8 byte types used to wrap an
    /// 8-bit counter and never end; others read past the field and shifted the next ones.
    func testFieldSizesNotMultipleOfTheType() throws {
        for type in baseTypes {
            for size in Array(1...40) + Array(240...255) {
                let name = "\(type.name) size \(size)"
                let count = size / type.size
                let values = (0..<count).map { $0 % 100 + 1 }
                var data = values.flatMap(type.bytes)
                data += [UInt8](repeating: 0x55, count: size - data.count)

                let fit = FitFile(data: file(fields: [(200, type.id, data), (3, 0x02, [150])]), parsingType: .generic)
                XCTAssertEqual(fit.messages.count, 1, name)
                let message = try XCTUnwrap(fit.messages.first, name)
                XCTAssertEqual(message.interpretedField(key: "heart_rate")?.valueUnit?.value, 150, name)

                let field = unknownField(message)
                switch count {
                case 0: XCTAssertNil(field, name)
                case 1: XCTAssertEqual(field?.value, 1, name)
                default: XCTAssertEqual(field?.name, values.map(String.init).joined(separator: "|"), name)
                }
            }
        }
    }

    /// The same sizes as the last field, and for a field .fast knows with another size.
    func testOddSizesInEveryPosition() {
        for type in baseTypes {
            for size in [1, 3, 5, 7, 9, 253, 254, 255] {
                let odd = (num: UInt8(253), baseType: type.id, data: [UInt8](repeating: 1, count: size))
                let heartRate = (num: UInt8(3), baseType: UInt8(0x02), data: [UInt8(150)])
                for fields in [[odd], [odd, heartRate], [heartRate, odd]] {
                    for mode in [FitFile.ParsingType.generic, .fast] {
                        let fit = FitFile(data: file(fields: fields), parsingType: mode)
                        let name = "\(type.name) size \(size) \(mode)"
                        XCTAssertEqual(fit.messages.count, 1, name)
                        if fields.count == 2 {
                            XCTAssertEqual(fit.messages.first?.interpretedField(key: "heart_rate")?.valueUnit?.value, 150, name)
                        }
                    }
                }
            }
        }
    }

    /// A field with an unknown base type is skipped, and doesn't shift the next one.
    func testUnknownBaseTypeDoesNotShiftNextField() {
        let fit = FitFile(data: file(fields: [(200, 0x1F, [1, 2, 3]), (3, 0x02, [150])]), parsingType: .generic)
        XCTAssertEqual(fit.messages.first?.interpretedField(key: "heart_rate")?.valueUnit?.value, 150)
    }

    /// A file cut anywhere gives the messages before the cut, once. It used to be decoded again
    /// from its first byte.
    func testTruncatedFileIsNotDecodedTwice() throws {
        let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("samples")
        for name in ["devfields_synthetic.fit", "arrays_synthetic.fit", "bigendian_synthetic.fit"] {
            let data = try Data(contentsOf: samples.appendingPathComponent(name))
            for mode in [FitFile.ParsingType.generic, .fast] {
                let whole = FitDump.string(FitFile(data: data, parsingType: mode))
                var previous = 0
                for length in 0...data.count {
                    let cut = FitFile(data: data.prefix(length), parsingType: mode)
                    XCTAssert(whole.hasPrefix(FitDump.string(cut)), "\(name) \(mode) cut at \(length)")
                    XCTAssertGreaterThanOrEqual(cut.messages.count, previous, "\(name) \(mode) cut at \(length)")
                    previous = cut.messages.count
                }
                // only the CRC is missing: every message is there
                XCTAssertEqual(FitDump.string(FitFile(data: data.dropLast(2), parsingType: mode)), whole, "\(name) \(mode)")
            }
        }
    }

    /// No data at all used to loop forever.
    func testEmptyData() {
        XCTAssertTrue(FitFile(data: Data()).messages.isEmpty)
        XCTAssertEqual(FitFile(data: Data()).decodeStatus, .truncated)
    }

    /// Whole files are complete, a file cut anywhere is truncated, a wrong CRC is an error, and
    /// `activity` says so only for the last two.
    func testDecodeStatus() throws {
        let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("samples")
        let data = try Data(contentsOf: samples.appendingPathComponent("devfields_synthetic.fit"))
        for mode in [FitFile.ParsingType.generic, .fast] {
            XCTAssertEqual(FitFile(data: data, parsingType: mode).decodeStatus, .complete)
            for length in 0..<data.count {
                XCTAssertEqual(FitFile(data: data.prefix(length), parsingType: mode).decodeStatus, .truncated, "\(mode) cut at \(length)")
            }
            var wrongCRC = data
            wrongCRC[data.count - 1] ^= 0xFF
            let fit = FitFile(data: wrongCRC, parsingType: mode)
            XCTAssertEqual(fit.decodeStatus, .error, "\(mode)")
            XCTAssertEqual(fit.messages.count, FitFile(data: data, parsingType: mode).messages.count, "\(mode)")
        }
        XCTAssertEqual(FitFile(messages: []).decodeStatus, .complete)

        func incomplete(_ data: Data) throws -> String? {
            let text = FitActivity.string(FitFile(data: data, parsingType: .generic))
            let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            XCTAssertEqual(document["schema"] as? Int, 1)
            return document["incomplete"] as? String
        }
        XCTAssertNil(try incomplete(data))
        XCTAssertEqual(try incomplete(data.dropLast(1)), "truncated")
        XCTAssertEqual(try incomplete(file(fields: [(3, 0x02, [150])])), "decode_error")
    }
}
