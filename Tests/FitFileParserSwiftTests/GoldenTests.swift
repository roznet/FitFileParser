//
//  GoldenTests.swift
//  FitFileParserSwiftTests
//
//  Golden tests: the `fitjson dump` output of every sample, in both parsing modes, must
//  match the reference files generated with the macOS build before the Linux port.
//
//  - Public samples (Tests/FitFileParserSwiftTests/samples/*.fit) have their references in
//    Tests/FitFileParserSwiftTests/golden:
//      <file>.<mode>.jsonl          the full dump, for files up to 1 MB
//      <file>.<mode>.summary.json   SHA-256 of the dump plus per message type counts, for
//                                   larger files (large.fit). scripts/golden-full.sh
//                                   regenerates the full dump locally to diff it.
//  - Private samples (personal data, GPS) live in $FITFILEPARSER_PRIVATE_SAMPLES/*.fit, with
//    their full references in $FITFILEPARSER_PRIVATE_SAMPLES/golden. Never in the repo.
//    The test is skipped when the variable is unset.
//
//  To regenerate references on purpose (a profile update, a deliberate fix), run
//    FITFILEPARSER_UPDATE_GOLDEN=1 swift test --filter GoldenTests
//  and commit the diff on its own.
//

import XCTest
import Foundation
@testable import FitFileParser
import FitJSONCore

final class GoldenTests: XCTestCase {

    static let summaryThreshold = 1_000_000
    static let modes: [(name: String, type: FitFile.ParsingType)] = [("fast", .fast), ("generic", .generic)]

    var updating: Bool {
        return ProcessInfo.processInfo.environment["FITFILEPARSER_UPDATE_GOLDEN"] == "1"
    }

    var testsDirectory: URL {
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    }

    func fitFiles(in directory: URL) throws -> [URL] {
        let all = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return all.filter { $0.pathExtension.lowercased() == "fit" }
            .sorted { $0.lastPathComponent.utf8.lexicographicallyPrecedes($1.lastPathComponent.utf8) }
    }

    func testGoldenPublicSamples() throws {
        let samples = testsDirectory.appendingPathComponent("samples")
        let golden = testsDirectory.appendingPathComponent("golden")
        let files = try fitFiles(in: samples)
        XCTAssertGreaterThanOrEqual(files.count, 6, "samples and the two fit-benchmarks files")
        for file in files {
            try check(file: file, goldenDirectory: golden, allowSummary: true)
        }
    }

    func testGoldenPrivateSamples() throws {
        guard let path = ProcessInfo.processInfo.environment["FITFILEPARSER_PRIVATE_SAMPLES"], !path.isEmpty else {
            throw XCTSkip("FITFILEPARSER_PRIVATE_SAMPLES is not set")
        }
        let directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let golden = directory.appendingPathComponent("golden")
        let files = try fitFiles(in: directory)
        if files.isEmpty {
            throw XCTSkip("no .fit file in \(directory.path)")
        }
        for file in files {
            // private references are always full dumps: they never leave that folder
            try check(file: file, goldenDirectory: golden, allowSummary: false)
        }
    }

    func check(file: URL, goldenDirectory: URL, allowSummary: Bool) throws {
        let data = try Data(contentsOf: file)
        let useSummary = allowSummary && data.count > GoldenTests.summaryThreshold
        for mode in GoldenTests.modes {
            let fit = FitFile(data: data, parsingType: mode.type)
            XCTAssertGreaterThan(fit.messages.count, 0, "\(file.lastPathComponent) \(mode.name): no messages")
            let dump = FitDump.string(fit)
            let actual = useSummary ? GoldenTests.summary(fit: fit, dump: dump) : dump
            let suffix = useSummary ? "summary.json" : "jsonl"
            let reference = goldenDirectory.appendingPathComponent("\(file.lastPathComponent).\(mode.name).\(suffix)")

            if updating {
                try FileManager.default.createDirectory(at: goldenDirectory, withIntermediateDirectories: true)
                try actual.write(to: reference, atomically: true, encoding: .utf8)
                continue
            }
            guard let expected = try? String(contentsOf: reference, encoding: .utf8) else {
                XCTFail("missing reference \(reference.path); run with FITFILEPARSER_UPDATE_GOLDEN=1 to create it")
                continue
            }
            if expected != actual {
                XCTFail("\(file.lastPathComponent) \(mode.name): " + GoldenTests.describeDifference(expected: expected, actual: actual)
                        + "\n  actual output saved to " + saveActual(actual, name: reference.lastPathComponent))
            }
        }
    }

    // MARK: - fitjson activity

    static let activityVariants: [(name: String, options: FitActivity.Options)] = [
        ("activity", FitActivity.Options()),
        ("activity-norecords", FitActivity.Options(records: false)),
        ("activity-efforts", FitActivity.Options(records: false, efforts: true)),
    ]

    func testActivityGoldenPublicSamples() throws {
        let samples = testsDirectory.appendingPathComponent("samples")
        let golden = testsDirectory.appendingPathComponent("golden")
        for file in try fitFiles(in: samples) {
            try checkActivity(file: file, goldenDirectory: golden, allowSummary: true)
        }
    }

    func testActivityGoldenPrivateSamples() throws {
        guard let path = ProcessInfo.processInfo.environment["FITFILEPARSER_PRIVATE_SAMPLES"], !path.isEmpty else {
            throw XCTSkip("FITFILEPARSER_PRIVATE_SAMPLES is not set")
        }
        let directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        for file in try fitFiles(in: directory) {
            try checkActivity(file: file, goldenDirectory: directory.appendingPathComponent("golden"), allowSummary: false)
        }
    }

    /// `fitjson activity` output, with and without records, and with the best efforts: `<file>.<variant>.json`, or
    /// `<file>.<variant>.summary.json` (hash and size) when it is larger than summaryThreshold.
    func checkActivity(file: URL, goldenDirectory: URL, allowSummary: Bool) throws {
        let fit = FitFile(data: try Data(contentsOf: file), parsingType: .generic)
        for variant in GoldenTests.activityVariants {
            let output = FitActivity.string(fit, options: variant.options)
            let useSummary = allowSummary && output.utf8.count > GoldenTests.summaryThreshold
            let actual = useSummary
                ? "{\n\"sha256\":\(JSONFormat.string(SHA256.hex(output.utf8))),\n\"bytes\":\(output.utf8.count)\n}\n"
                : output
            let suffix = useSummary ? "summary.json" : "json"
            let reference = goldenDirectory.appendingPathComponent("\(file.lastPathComponent).\(variant.name).\(suffix)")
            if updating {
                try FileManager.default.createDirectory(at: goldenDirectory, withIntermediateDirectories: true)
                try actual.write(to: reference, atomically: true, encoding: .utf8)
                continue
            }
            guard let expected = try? String(contentsOf: reference, encoding: .utf8) else {
                XCTFail("missing reference \(reference.path); run with FITFILEPARSER_UPDATE_GOLDEN=1 to create it")
                continue
            }
            if expected != actual {
                XCTFail("\(file.lastPathComponent) \(variant.name): outputs differ (\(expected.utf8.count) bytes expected, \(actual.utf8.count) actual)"
                        + "\n  actual output saved to " + saveActual(actual, name: reference.lastPathComponent))
            }
        }
    }

    func saveActual(_ text: String, name: String) -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fitfileparser-golden")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    /// First differing line, so a failure in CI is readable without the files.
    static func describeDifference(expected: String, actual: String) -> String {
        let e = expected.split(separator: "\n", omittingEmptySubsequences: false)
        let a = actual.split(separator: "\n", omittingEmptySubsequences: false)
        var differing = 0
        var first: Int? = nil
        for i in 0..<max(e.count, a.count) {
            let el = i < e.count ? e[i] : nil
            let al = i < a.count ? a[i] : nil
            if el != al {
                differing += 1
                if first == nil { first = i }
            }
        }
        guard let line = first else { return "outputs differ" }
        func clip(_ s: Substring?) -> String {
            guard let s = s else { return "<none>" }
            return s.count > 400 ? String(s.prefix(400)) + "..." : String(s)
        }
        return "\(differing) differing lines (\(e.count) expected, \(a.count) actual), first at line \(line + 1)"
            + "\n  expected: " + clip(line < e.count ? e[line] : nil)
            + "\n  actual:   " + clip(line < a.count ? a[line] : nil)
    }

    /// Summary for large files: the hash pins the exact output, the counts say where to look
    /// when it changes. One message type per line so a diff is readable.
    static func summary(fit: FitFile, dump: String) -> String {
        var counts: [String: (messages: Int, fields: [String: Int])] = [:]
        for message in fit.messages {
            let name = message.messageTypeDescription ?? "mesg_num_\(Int(message.messageType))"
            var entry = counts[name] ?? (messages: 0, fields: [:])
            entry.messages += 1
            for key in message.interpretedFields().keys {
                entry.fields[key, default: 0] += 1
            }
            counts[name] = entry
        }
        var lines: [String] = []
        lines.append("{")
        lines.append("\"sha256\":\(JSONFormat.string(SHA256.hex(dump.utf8))),")
        lines.append("\"bytes\":\(dump.utf8.count),")
        lines.append("\"lines\":\(fit.messages.count),")
        lines.append("\"messages\":{")
        let names = JSONFormat.sortedKeys(counts.keys)
        for (i, name) in names.enumerated() {
            let entry = counts[name]!
            let fields = JSONFormat.sortedKeys(entry.fields.keys)
                .map { "\(JSONFormat.string($0)):\(entry.fields[$0]!)" }
                .joined(separator: ",")
            let comma = i + 1 < names.count ? "," : ""
            lines.append("\(JSONFormat.string(name)):{\"count\":\(entry.messages),\"fields\":{\(fields)}}\(comma)")
        }
        lines.append("}")
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    func testSHA256KnownValues() {
        XCTAssertEqual(SHA256.hex("".utf8), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex("abc".utf8), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // two blocks
        XCTAssertEqual(SHA256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testJSONFormatIsPortable() {
        XCTAssertEqual(JSONFormat.number(12), "12")
        XCTAssertEqual(JSONFormat.number(-0.0), "0")
        XCTAssertEqual(JSONFormat.number(0.1), "0.1")
        XCTAssertEqual(JSONFormat.number(146.72998046875), "146.72998046875")
        XCTAssertEqual(JSONFormat.number(.nan), "null")
        XCTAssertEqual(JSONFormat.string("a\"b\\c\n\u{1}é"), "\"a\\\"b\\\\c\\n\\u0001é\"")
    }
}
