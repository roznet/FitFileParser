//
//  ActivityTests.swift
//  FitFileParserSwiftTests
//
//  The shape of `fitjson activity` (schema 1). The goldens pin the exact output; these
//  tests say what must hold for any file.
//

import XCTest
import Foundation
@testable import FitFileParser
@testable import FitJSONCore

final class ActivityTests: XCTestCase {

    var samples: URL {
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("samples")
    }

    func document(_ name: String, _ options: FitActivity.Options = FitActivity.Options()) throws -> [String: Any] {
        let fit = FitFile(data: try Data(contentsOf: samples.appendingPathComponent(name)), parsingType: .generic)
        let text = FitActivity.string(fit, options: options)
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap(object as? [String: Any])
    }

    func testEverySampleIsValidJSONWithAlignedColumns() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: samples.path).filter { $0.hasSuffix(".fit") }
        XCTAssertFalse(files.isEmpty)
        for name in files {
            let doc = try document(name)
            XCTAssertEqual(doc["schema"] as? Int, FitActivity.schema, name)
            XCTAssertNotNil(doc["messages"] as? [String: Any], name)
            XCTAssertNotNil(doc["units"] as? [String: Any], name)
            let records = try XCTUnwrap(doc["records"] as? [String: Any], name)
            let count = try XCTUnwrap(records["count"] as? Int, name)
            let columns = try XCTUnwrap(records["columns"] as? [String: [Any]], name)
            for (key, column) in columns {
                XCTAssertEqual(column.count, count, "\(name) column \(key)")
            }
        }
    }

    func testRecordsAndPositions() throws {
        let doc = try document("sample.fit")
        let records = try XCTUnwrap(doc["records"] as? [String: Any])
        let columns = try XCTUnwrap(records["columns"] as? [String: [Any]])
        // positions split in degrees, never a combined "position"
        XCTAssertNil(columns["position"])
        let lat = try XCTUnwrap(columns["position_lat"])
        let long = try XCTUnwrap(columns["position_long"])
        let firstLat = try XCTUnwrap(lat.compactMap { $0 as? Double }.first)
        let firstLong = try XCTUnwrap(long.compactMap { $0 as? Double }.first)
        XCTAssert((-90.0...90.0).contains(firstLat))
        XCTAssert((-180.0...180.0).contains(firstLong))
        // timestamps are epoch seconds, increasing
        let timestamps = try XCTUnwrap(columns["timestamp"]).compactMap { $0 as? Double }
        XCTAssertEqual(timestamps.count, records["count"] as? Int)
        XCTAssertEqual(timestamps, timestamps.sorted())
        XCTAssertGreaterThan(timestamps.first ?? 0, 1_000_000_000)

        let units = try XCTUnwrap(doc["units"] as? [String: [String: String]])
        XCTAssertEqual(units["record"]?["heart_rate"], "bpm")
        XCTAssertEqual(units["record"]?["position_lat"], "degrees")
        XCTAssertEqual(units["session"]?["start_position_lat"], "degrees")

        let messages = try XCTUnwrap(doc["messages"] as? [String: [[String: Any]]])
        XCTAssertNil(messages["record"])
        let session = try XCTUnwrap(messages["session"]?.first)
        XCTAssertNotNil(session["start_position_lat"] as? Double)
        XCTAssertNil(session["start_position"])
    }

    func testArrays() throws {
        let doc = try document("arrays_synthetic.fit")
        let messages = try XCTUnwrap(doc["messages"] as? [String: [[String: Any]]])
        let zone = try XCTUnwrap(messages["time_in_zone"]?.first)
        let bounds = try XCTUnwrap(zone["hr_zone_high_boundary"] as? [Any])
        XCTAssertFalse(bounds.isEmpty)
        XCTAssert(bounds.allSatisfy { $0 is NSNumber || $0 is NSNull })
        let set = try XCTUnwrap(messages["set"]?.first)
        let category = try XCTUnwrap(set["category"] as? [Any])
        XCTAssert(category.contains { $0 is String }, "enum arrays are names")
        let units = try XCTUnwrap(doc["units"] as? [String: [String: String]])
        XCTAssertEqual(units["time_in_zone"]?["time_in_hr_zone"], "s")
    }

    func testNoRecords() throws {
        let full = try document("sample.fit")
        let doc = try document("sample.fit", FitActivity.Options(records: false))
        XCTAssertNil(doc["records"])
        let messages = try XCTUnwrap(doc["messages"] as? [String: Any])
        XCTAssertNotNil(messages["session"])
        for name in FitActivity.streamMessages {
            XCTAssertNil(messages[name], name)
        }
        let fullMessages = try XCTUnwrap(full["messages"] as? [String: Any])
        XCTAssertEqual(Set(fullMessages.keys).subtracting(FitActivity.streamMessages), Set(messages.keys))
    }

    func testLastPerDevice() {
        let objects: [[(key: String, json: String)]] = [
            [("device_index", "\"creator\""), ("manufacturer", "\"garmin\""), ("timestamp", "1")],
            [("battery_level", "90"), ("device_index", "\"device_index_7\""), ("manufacturer", "\"wahoo\""), ("timestamp", "2")],
            [("battery_level", "80"), ("device_index", "\"device_index_7\""), ("timestamp", "3")],
            [("source_type", "\"local\"")],
            [("battery_level", "70"), ("device_index", "\"device_index_7\""), ("timestamp", "4")],
        ]
        let merged = FitActivity.lastPerDevice(objects)
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged[0].map { $0.key }, ["device_index", "manufacturer", "timestamp"])
        // identity from the first message, latest status from the last
        let sensor = Dictionary(uniqueKeysWithValues: merged[1].map { ($0.key, $0.json) })
        XCTAssertEqual(sensor["manufacturer"], "\"wahoo\"")
        XCTAssertEqual(sensor["battery_level"], "70")
        XCTAssertEqual(sensor["timestamp"], "4")
        XCTAssertEqual(merged[1].map { $0.key }, ["battery_level", "device_index", "manufacturer", "timestamp"])
        // without device_index: kept as is
        XCTAssertEqual(merged[2].map { $0.key }, ["source_type"])
    }

    func testNoRecordsHasOneDeviceInfoPerDevice() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: samples.path).filter { $0.hasSuffix(".fit") }
        for name in files {
            let doc = try document(name, FitActivity.Options(records: false))
            let devices = ((doc["messages"] as? [String: Any])?["device_info"] as? [[String: Any]]) ?? []
            let indexes = devices.compactMap { $0["device_index"] as? String }
            XCTAssertEqual(indexes.count, Set(indexes).count, name)
        }
    }

    func testUnknownFieldsOnlyOnRequest() throws {
        func unknownKeys(_ doc: [String: Any]) -> Set<String> {
            var rv: Set<String> = []
            for (name, list) in doc["messages"] as? [String: [[String: Any]]] ?? [:] {
                if name.hasPrefix("mesg_num_") { rv.insert(name) }
                for object in list { rv.formUnion(object.keys.filter { $0.contains("field_num_") }) }
            }
            let columns = (doc["records"] as? [String: Any])?["columns"] as? [String: Any] ?? [:]
            rv.formUnion(columns.keys.filter { $0.contains("field_num_") })
            return rv
        }
        XCTAssertTrue(unknownKeys(try document("running.fit")).isEmpty)
        XCTAssertFalse(unknownKeys(try document("running.fit", FitActivity.Options(includeUnknown: true))).isEmpty)
    }

    func testArrayFlag() throws {
        let fit = FitFile(data: try Data(contentsOf: samples.appendingPathComponent("arrays_synthetic.fit")), parsingType: .generic)
        let zone = try XCTUnwrap(fit.messages.first { $0.messageType == FitMessageType.time_in_zone })
        XCTAssertTrue(zone.isArray(key: "hr_zone_high_boundary"), "numeric array")
        XCTAssertFalse(zone.isArray(key: "reference_mesg"), "single enum")
        let set = try XCTUnwrap(fit.messages.first { $0.messageType == FitMessageType.set })
        XCTAssertTrue(set.isArray(key: "category"), "enum array")
        XCTAssertEqual(zone.profileUnit(key: "time_in_hr_zone"), "s")
    }

    func testArrayElements() {
        XCTAssertEqual(FitActivity.array("1|2.5||4"), "[1,2.5,null,4]")
        XCTAssertEqual(FitActivity.array("running|cycling"), "[\"running\",\"cycling\"]")
        XCTAssertEqual(FitActivity.array("0x1f|-3"), "[\"0x1f\",-3]")
    }

    func testUnknownFieldNames() {
        XCTAssertTrue(FitActivity.isUnknownField("record_field_num_90"))
        XCTAssertTrue(FitActivity.isUnknownField("mesg_num_233_field_num_2"))
        XCTAssertFalse(FitActivity.isUnknownField("heart_rate"))
        XCTAssertFalse(FitActivity.isUnknownField("num"))
    }
}
