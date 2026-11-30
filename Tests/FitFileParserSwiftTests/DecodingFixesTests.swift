//
//  DecodingFixesTests.swift
//  FitFileParserSwiftTests
//
//  One test per decoding bug fixed, with the value the Garmin FIT SDK gives (checked with
//  the Garmin FIT Python SDK 21.221 and fitdecode, see scripts/garmin-crosscheck.py).
//  The golden tests pin the whole output; these say what each fix is about, so a regression
//  points at the bug rather than at a line of a large reference file.
//

import XCTest
@testable import FitFileParser

final class DecodingFixesTests: XCTestCase {

    func sample(_ name: String) -> URL {
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("samples").appendingPathComponent(name)
    }

    func parse(_ name: String, _ mode: FitFile.ParsingType) throws -> FitFile {
        return try XCTUnwrap(FitFile(file: sample(name), parsingType: mode), name)
    }

    func number(_ field: FitFieldValue?) -> Double? {
        return field?.value ?? field?.valueUnit?.value
    }

    // MARK: - arrays (681aa12)

    /// Numeric arrays keep element 0 and apply scale to each element.
    /// Garmin: hr_zone_high_boundary 104,124,145,166,186,207; time_in_hr_zone 16.806, 439.531,...
    func testGenericArraysKeepFirstElementAndScale() throws {
        let fit = try parse("leftrightbalancetest.fit", .generic)
        let zone = try XCTUnwrap(fit.messages(forMessageType: .time_in_zone).first)
        XCTAssertEqual(zone.interpretedField(key: "hr_zone_high_boundary")?.name, "104|124|145|166|186|207")
        XCTAssertEqual(zone.interpretedField(key: "time_in_hr_zone")?.name, "16.806|439.531|1484.996|1733|0|0|0")
    }

    // MARK: - scale and offset as double (4951cb9)

    /// A scale above 32767 (65536) was truncated to 0 by FIT_SINT16 and not applied.
    /// gearstest raw value 3847812 / 65536 = 58.71295166015625
    func testLargeScaleApplied() throws {
        let fit = try parse("gearstest.fit", .generic)
        let session = try XCTUnwrap(fit.messages(forMessageType: .session).first)
        XCTAssertEqual(number(session.interpretedField(key: "training_load_peak")), 58.71295166015625)
    }

    /// A fractional scale (0.7111111, power phase in degrees) was dropped by the generator.
    /// Garmin: 7.031250109863283, 199.68750312011724, 192.65625301025395, 102.65625160400393
    func testFractionalScaleApplied() throws {
        let fit = try parse("leftrightbalancetest.fit", .generic)
        let session = try XCTUnwrap(fit.messages(forMessageType: .session).first)
        XCTAssertEqual(session.interpretedField(key: "avg_left_power_phase")?.name,
                       "7.031250109863283|199.68750312011724|192.65625301025395|102.65625160400393")
    }

    // MARK: - invalid floats (432385d)

    /// The invalid float is a NaN: it was compared by value (always unequal) and returned.
    /// Garmin and fitdecode drop avg_flow and total_grit, invalid in this file.
    func testInvalidFloatsDropped() throws {
        let fit = try parse("gearstest.fit", .generic)
        for message in fit.messages(forMessageType: .session) + fit.messages(forMessageType: .lap) {
            XCTAssertNil(message.interpretedField(key: "avg_flow"))
            XCTAssertNil(message.interpretedField(key: "total_grit"))
            for (key, field) in message.interpretedFields() {
                if let v = number(field) {
                    XCTAssertFalse(v.isNaN, "\(key) is NaN")
                }
            }
        }
    }

    // MARK: - developer fields (a8bd834)

    /// Units come from each field_description as it arrives. They used to be picked up only
    /// once some message had carried developer data: running.fit had none at all.
    func testDeveloperUnitsOnEveryValue() throws {
        for mode in [FitFile.ParsingType.fast, .generic] {
            let fit = try parse("running.fit", mode)
            var count = 0
            for record in fit.messages(forMessageType: .record) {
                for (key, field) in record.interpretedFields() where field.developer {
                    XCTAssertNotNil(field.valueUnit, "\(mode) \(key) has no unit")
                    count += 1
                }
            }
            XCTAssertGreaterThan(count, 0, "\(mode)")
            let first = try XCTUnwrap(fit.messages(forMessageType: .record).first)
            XCTAssertEqual(first.interpretedField(key: "developer_power")?.valueUnit?.unit, "watts", "\(mode)")
            XCTAssertEqual(first.interpretedField(key: "developer_Leg Spring Stiffness")?.valueUnit?.unit, "kN/m", "\(mode)")
        }
    }

    /// Developer values agree between .fast and .generic: in .generic, field_description used
    /// to be read as the generated struct although raw mode keeps the file's field order.
    func testDeveloperFieldsSameInBothModes() throws {
        for name in ["running.fit", "sample.fit", "devfields_synthetic.fit"] {
            let fast = try parse(name, .fast)
            let generic = try parse(name, .generic)
            // .fast only builds the messages it has a generated struct for: compare by type
            var withDeveloperData = 0
            for type in fast.messageTypes {
                let fastDev = fast.messages(forMessageType: type).map { $0.interpretedFields().filter { $0.value.developer } }
                let genericDev = generic.messages(forMessageType: type).map { $0.interpretedFields().filter { $0.value.developer } }
                XCTAssertEqual(fastDev.count, genericDev.count, "\(name) \(type)")
                for (i, (f, g)) in zip(fastDev, genericDev).enumerated() where f != g {
                    XCTFail("\(name) \(type) #\(i): fast \(f) generic \(g)")
                    break
                }
                withDeveloperData += genericDev.filter { !$0.isEmpty }.count
            }
            XCTAssertGreaterThan(withDeveloperData, 0, name)
        }
    }
}

extension DecodingFixesTests {
    // MARK: - messages larger than 254 bytes

    /// The message buffer was FIT_MESG_SIZE = 254 bytes, and .generic dropped every field past
    /// it: the 275 byte session of sample.fit lost min_temperature and
    /// total_anaerobic_training_effect. Garmin: 19 and 0.0 (sample.fit), 4 and 0.0 (large.fit).
    func testLargeMessagesKeepTrailingFields() throws {
        for (name, temperature) in [("sample.fit", 19.0), ("large.fit", 4.0)] {
            let fit = try parse(name, .generic)
            let session = try XCTUnwrap(fit.messages(forMessageType: .session).first, name)
            XCTAssertEqual(number(session.interpretedField(key: "min_temperature")), temperature, name)
            XCTAssertEqual(number(session.interpretedField(key: "total_anaerobic_training_effect")), 0, name)
        }
    }
}
