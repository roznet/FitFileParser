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

extension DecodingFixesTests {
    // MARK: - masked and offset types

    /// Masked types gave only the flag name in .generic ("message_index_0" for every lap).
    /// Now <field>_value holds the masked value, as in .fast. Garmin: laps 0...11, and
    /// time_in_zone references lap 0...11 then session 0.
    func testMaskedTypesGiveValue() throws {
        for mode in [FitFile.ParsingType.fast, .generic] {
            let fit = try parse("running.fit", mode)
            let laps = fit.messages(forMessageType: .lap)
            XCTAssertEqual(laps.map { number($0.interpretedField(key: "message_index_value")) }, (0..<12).map { Double($0) }, "\(mode)")
        }
        let fit = try parse("running.fit", .generic)
        let zones = fit.messages(forMessageType: .time_in_zone)
        XCTAssertEqual(zones.map { number($0.interpretedField(key: "reference_index_value")) }, (0..<13).map { Double($0 == 12 ? 0 : $0) })
        XCTAssertEqual(zones.last?.interpretedField(key: "reference_mesg")?.name, "session")

        // left_right_balance: Garmin lap 37621 = right flag + 4853, record 228 = right flag + 100
        let balance = try parse("leftrightbalancetest.fit", .generic)
        let lap = try XCTUnwrap(balance.messages(forMessageType: .lap).first)
        XCTAssertEqual(lap.interpretedField(key: "left_right_balance")?.name, "right")
        XCTAssertEqual(number(lap.interpretedField(key: "left_right_balance_value")), 4853)
        let record = balance.messages(forMessageType: .record)[8]
        XCTAssertEqual(number(record.interpretedField(key: "left_right_balance_value")), 100)
    }

    /// Offset types (workout_hr: above 100 is bpm + 100) gave only the unit name in .generic.
    /// Now the value and <field>_unit, as in .fast. Garmin raw 240 and 260: 140 and 160 bpm.
    func testOffsetTypesGiveValueAndUnit() throws {
        for mode in [FitFile.ParsingType.fast, .generic] {
            let fit = try parse("2023-01-13_heartratef.fit", mode)
            let step = try XCTUnwrap(fit.messages(forMessageType: .workout_step).first, "\(mode)")
            XCTAssertEqual(number(step.interpretedField(key: "custom_target_heart_rate_low")), 140, "\(mode)")
            XCTAssertEqual(number(step.interpretedField(key: "custom_target_heart_rate_high")), 160, "\(mode)")
            XCTAssertEqual(step.interpretedField(key: "custom_target_heart_rate_high_unit")?.name, "bpm", "\(mode)")
        }
    }

    // MARK: - invalid values and base types

    /// The z types (uint8z, uint16z, uint32z, uint64z) are invalid at 0, not 0xFF: .generic
    /// reported serial_number, ant_device_number... as 0. Garmin: device 0 serial 3970455303,
    /// devices 1 to 6 none.
    func testZTypesInvalidAtZero() throws {
        let fit = try parse("running.fit", .generic)
        let devices = fit.messages(forMessageType: .device_info)
        XCTAssertEqual(number(devices[0].interpretedField(key: "serial_number")), 3970455303)
        for (i, device) in devices.enumerated() {
            XCTAssertNotEqual(number(device.interpretedField(key: "serial_number")), 0, "device \(i)")
            XCTAssertNotEqual(number(device.interpretedField(key: "ant_device_number")), 0, "device \(i)")
        }
    }

    /// The byte base type is unsigned (it was read as sint8), and a byte array is invalid only
    /// when every byte is 0xFF. Garmin application_id: 102, 10, 88, ..., 143, ..., 139, 109, 201, 15.
    func testByteArraysUnsigned() throws {
        let fit = try parse("running.fit", .generic)
        let id = try XCTUnwrap(fit.messages(forMessageType: .developer_data_id).first)
        XCTAssertEqual(id.interpretedField(key: "application_id")?.name, "102|10|88|30|83|1|70|12|143|47|3|76|139|109|201|15")
        // developer_id is all 0xFF: invalid
        XCTAssertNil(id.interpretedField(key: "developer_id"))
    }

    /// An empty string is the FIT invalid string: no field, as with the Garmin SDK.
    func testEmptyStringsDropped() throws {
        for name in ["running.fit", "gearstest.fit", "2023-01-13_heartratef.fit"] {
            let fit = try parse(name, .generic)
            for message in fit.messages {
                for (key, field) in message.interpretedFields() {
                    XCTAssertNotEqual(field.name, "", "\(name) \(message.messageTypeDescription ?? "") \(key)")
                }
            }
        }
    }
}

extension DecodingFixesTests {
    // MARK: - arrays and sub-fields (arrays_synthetic.fit, scripts/make-synthetic-samples.py)

    /// Enum arrays kept only their last valid element (set.category gave "squat"), and an
    /// invalid element inside a numeric array was dropped, shifting the positions after it.
    /// Garmin: category [deadlift, None, squat], category_subtype [0, None, 25],
    /// time_in_hr_zone [1.0, None, 2.5, 0.0], hr_zone_high_boundary [100, None, 150, None].
    func testArraysKeepPositionsAndNames() throws {
        let fit = try parse("arrays_synthetic.fit", .generic)
        let set = try XCTUnwrap(fit.messages(forMessageType: .set).first)
        XCTAssertEqual(set.interpretedField(key: "category")?.name, "deadlift||squat")
        XCTAssertEqual(set.interpretedField(key: "category_subtype")?.name, "0||25")
        let zone = try XCTUnwrap(fit.messages(forMessageType: .time_in_zone).first)
        XCTAssertEqual(zone.interpretedField(key: "time_in_hr_zone")?.name, "1||2.5|0")
        // trailing invalid elements are dropped
        XCTAssertEqual(zone.interpretedField(key: "hr_zone_high_boundary")?.name, "100||150")
    }

    /// A sub-field has its own scale: duration_time is duration_value / 1000. Neither mode
    /// applied it (600000 "s"); .generic also needs the reference field (duration_type), which
    /// comes after duration_value in this file. Garmin: 600 s.
    func testSubFieldScaleWithLaterReference() throws {
        for mode in [FitFile.ParsingType.fast, .generic] {
            let fit = try parse("arrays_synthetic.fit", mode)
            let step = try XCTUnwrap(fit.messages(forMessageType: .workout_step).first, "\(mode)")
            XCTAssertEqual(step.interpretedField(key: "duration_time")?.valueUnit?.value, 600, "\(mode)")
            XCTAssertEqual(step.interpretedField(key: "duration_time")?.valueUnit?.unit, "s", "\(mode)")
        }
        // and in a real file, where duration_type comes first
        let real = try parse("2023-01-13_heartratef.fit", .fast)
        XCTAssertEqual(real.messages(forMessageType: .workout_step).first?.interpretedField(key: "duration_time")?.valueUnit?.value, 600)
    }
}

extension DecodingFixesTests {
    // MARK: - byte order (bigendian_synthetic.fit, scripts/make-synthetic-samples.py)

    /// Developer values of a big-endian message were not byte swapped, unlike its ordinary
    /// fields. Garmin: 300, -70000 and 1.5 in both records.
    func testBigEndianDeveloperFields() throws {
        for mode in [FitFile.ParsingType.fast, .generic] {
            let records = try parse("bigendian_synthetic.fit", mode).messages(forMessageType: .record)
            XCTAssertEqual(records.count, 2, "\(mode)")
            for (i, record) in records.enumerated() {
                XCTAssertEqual(number(record.interpretedField(key: "distance")), 123.45, "\(mode) \(i)")
                XCTAssertEqual(number(record.interpretedField(key: "developer_Short")), 300, "\(mode) \(i)")
                XCTAssertEqual(number(record.interpretedField(key: "developer_Long")), -70000, "\(mode) \(i)")
                XCTAssertEqual(number(record.interpretedField(key: "developer_Float")), 1.5, "\(mode) \(i)")
                // a developer array keeps its first element, as 1.5.2 did (Garmin [7, 8])
                XCTAssertEqual(number(record.interpretedField(key: "developer_Pair")), 7, "\(mode) \(i)")
            }
        }
    }
}

extension DecodingFixesTests {
    /// localtime_into_day is a type without values, a number of seconds: .generic gave a name
    /// ("localtime_into_day_82800"). Garmin: 82800 and 21600.
    func testTypeWithoutValuesIsANumber() throws {
        let profile = try XCTUnwrap(parse("running.fit", .generic).messages(forMessageType: .user_profile).first)
        XCTAssertEqual(number(profile.interpretedField(key: "sleep_time")), 82800)
        XCTAssertEqual(number(profile.interpretedField(key: "wake_time")), 21600)
    }
}

extension DecodingFixesTests {
    /// weight_scale.weight has a scale and a type with one named value: it was always a name
    /// ("weight_7580"). Garmin: 75.8. The second value is the profile's "calculating" (65534),
    /// which the Garmin SDK scales to 655.34 kg: we keep the name.
    func testScaledTypeIsANumber() throws {
        for mode in [FitFile.ParsingType.fast, .generic] {
            let weights = try parse("arrays_synthetic.fit", mode).messages(forMessageType: .weight_scale)
            XCTAssertEqual(weights.count, 2, "\(mode)")
            XCTAssertEqual(weights.first?.interpretedField(key: "weight")?.valueUnit?.value, 75.8, "\(mode)")
            XCTAssertEqual(weights.first?.interpretedField(key: "weight")?.valueUnit?.unit, "kg", "\(mode)")
            XCTAssertEqual(weights.last?.interpretedField(key: "weight")?.name, "calculating", "\(mode)")
        }
    }
}
