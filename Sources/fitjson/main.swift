//
//  main.swift
//  fitjson
//
//  Command-line access to FitFileParser.
//    fitjson activity <file|-> [--no-records] [--include-unknown] [--efforts]   the file as one JSON document
//    fitjson efforts <document|->                   the best efforts of such a document, as JSON
//    fitjson dump  <file|-> [--mode generic|fast]   every message and field, one JSON line each
//    fitjson bench <file> [-n N]                    parse timings for .fast and .generic
//
//  Arguments are parsed by hand on purpose: no package dependency for library users, and
//  a fast start, since the server runs one process per file.
//

import Foundation
import Dispatch
import FitFileParser
import FitJSONCore

let usage = """
    usage: fitjson activity <file|-> [--no-records] [--include-unknown] [--efforts]
           fitjson efforts <document.json|->
           fitjson dump  <file|-> [--mode generic|fast]
           fitjson bench <file> [-n iterations] [--only generic+activity]
    """

struct CommandError: Error {
    let message: String
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("fitjson: " + message + "\n").data(using: .utf8)!)
    exit(1)
}

/// The output has what could be decoded, and the exit code stays 0: say on stderr that it is
/// partial (`activity` also has it in the document).
func warnIfIncomplete(_ fit: FitFile, _ path: String) {
    if let incomplete = FitActivity.incomplete(fit) {
        FileHandle.standardError.write("fitjson: warning: \(path): incomplete file (\(incomplete)), output is partial\n".data(using: .utf8)!)
    }
}

func readData(_ path: String) throws -> Data {
    if path == "-" {
        return FileHandle.standardInput.readDataToEndOfFile()
    }
    do {
        return try Data(contentsOf: URL(fileURLWithPath: path))
    } catch {
        throw CommandError(message: "cannot read \(path)")
    }
}

func readInput(_ path: String) throws -> Data {
    let data = try readData(path)
    // A FIT file has ".FIT" at bytes 8 to 11 of its header.
    guard data.count >= 12, data[data.startIndex + 8 ..< data.startIndex + 12].elementsEqual(Array(".FIT".utf8)) else {
        throw CommandError(message: "\(path): not a FIT file")
    }
    return data
}

func parsingType(_ name: String) throws -> FitFile.ParsingType {
    switch name {
    case "generic": return .generic
    case "fast": return .fast
    default: throw CommandError(message: "unknown mode \(name), expected generic or fast")
    }
}

/// Split arguments into positional ones, `--option value` pairs and `--flag`s (value "").
func parseOptions(_ args: ArraySlice<String>, known: Set<String>, flags: Set<String> = []) throws -> (positional: [String], options: [String: String]) {
    var positional: [String] = []
    var options: [String: String] = [:]
    var iterator = args.makeIterator()
    while let arg = iterator.next() {
        if flags.contains(arg) {
            options[arg] = ""
        } else if arg.hasPrefix("-") && arg != "-" {
            guard known.contains(arg) else {
                throw CommandError(message: "unknown option \(arg)")
            }
            guard let value = iterator.next() else {
                throw CommandError(message: "missing value for \(arg)")
            }
            options[arg] = value
        } else {
            positional.append(arg)
        }
    }
    return (positional, options)
}

func runDump(_ args: ArraySlice<String>) throws {
    let (positional, options) = try parseOptions(args, known: ["--mode"])
    guard positional.count == 1 else {
        throw CommandError(message: "dump takes one file\n" + usage)
    }
    let mode = try parsingType(options["--mode"] ?? "generic")
    let data = try readInput(positional[0])
    let fit = FitFile(data: data, parsingType: mode)
    warnIfIncomplete(fit, positional[0])
    var sink = StandardOutputSink()
    FitDump.write(fit, to: &sink)
}

func runActivity(_ args: ArraySlice<String>) throws {
    let (positional, options) = try parseOptions(args, known: [], flags: ["--no-records", "--include-unknown", "--efforts"])
    guard positional.count == 1 else {
        throw CommandError(message: "activity takes one file\n" + usage)
    }
    let data = try readInput(positional[0])
    let fit = FitFile(data: data, parsingType: .generic)
    guard !fit.messages.isEmpty else {
        throw CommandError(message: "\(positional[0]): no messages decoded")
    }
    warnIfIncomplete(fit, positional[0])
    let activityOptions = FitActivity.Options(records: options["--no-records"] == nil,
                                              includeUnknown: options["--include-unknown"] != nil,
                                              efforts: options["--efforts"] != nil)
    var sink = StandardOutputSink()
    FitActivity.write(fit, options: activityOptions, to: &sink)
}

/// From a document of `fitjson activity`, not a FIT file
func runEfforts(_ args: ArraySlice<String>) throws {
    let (positional, _) = try parseOptions(args, known: [])
    guard positional.count == 1 else {
        throw CommandError(message: "efforts takes one document\n" + usage)
    }
    guard let json = FitEfforts.json(document: try readData(positional[0])) else {
        throw CommandError(message: "\(positional[0]): not a document of fitjson activity")
    }
    print(json)
}

func runBench(_ args: ArraySlice<String>) throws {
    let (positional, options) = try parseOptions(args, known: ["-n", "--only"])
    guard positional.count == 1 else {
        throw CommandError(message: "bench takes one file\n" + usage)
    }
    guard let iterations = Int(options["-n"] ?? "20"), iterations > 0 else {
        throw CommandError(message: "-n must be a positive integer")
    }
    let path = positional[0]
    let data = try readInput(path)
    let name = path == "-" ? "stdin" : URL(fileURLWithPath: path).lastPathComponent

    // .fast and .generic time the parse only (as fit-benchmarks does).
    // generic+dump adds interpretedFields() and the JSON text, which is what fitjson does.
    let cases: [(tag: String, run: () -> Int)] = [
        (".fast", { FitFile(data: data, parsingType: .fast).messages.count }),
        (".generic", { FitFile(data: data, parsingType: .generic).messages.count }),
        (".generic+fields", { FitFile(data: data, parsingType: .generic).messages.reduce(0) { $0 + $1.interpretedFields().count } }),
        (".generic+dump", { FitDump.string(FitFile(data: data, parsingType: .generic)).utf8.count }),
        (".generic+activity", { FitActivity.string(FitFile(data: data, parsingType: .generic)).utf8.count }),
        (".generic+activity+efforts", { FitActivity.string(FitFile(data: data, parsingType: .generic), options: .init(efforts: true)).utf8.count }),
    ]
    print("| file | mode | iterations | min | median | max |")
    print("|------|------|-----------:|----:|-------:|----:|")
    let only = options["--only"]
    for (tag, run) in cases where only == nil || tag == only || tag == "." + only! {
        _ = run() // warm up
        var times: [Double] = []
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            let count = run()
            let end = DispatchTime.now().uptimeNanoseconds
            precondition(count > 0)
            times.append(Double(end - start) / 1_000_000.0)
        }
        times.sort()
        let median = times.count % 2 == 1 ? times[times.count / 2] : (times[times.count / 2 - 1] + times[times.count / 2]) / 2
        // %@ with a Swift String is not portable to Linux, so only numbers go through format
        let ms = { (v: Double) in String(format: "%.1f ms", v) }
        print("| \(name) | \(tag) | \(iterations) | \(ms(times.first!)) | \(ms(median)) | \(ms(times.last!)) |")
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fail(usage)
}
do {
    switch arguments[1] {
    case "activity": try runActivity(arguments.dropFirst(2))
    case "efforts": try runEfforts(arguments.dropFirst(2))
    case "dump": try runDump(arguments.dropFirst(2))
    case "bench": try runBench(arguments.dropFirst(2))
    case "-h", "--help", "help": print(usage)
    default: throw CommandError(message: "unknown command \(arguments[1])\n" + usage)
    }
} catch let error as CommandError {
    fail(error.message)
} catch {
    fail("\(error)")
}
