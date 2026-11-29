//
//  main.swift
//  fitjson
//
//  Command-line access to FitFileParser.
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
    usage: fitjson dump  <file|-> [--mode generic|fast]
           fitjson bench <file> [-n iterations]
    """

struct CommandError: Error {
    let message: String
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("fitjson: " + message + "\n").data(using: .utf8)!)
    exit(1)
}

func readInput(_ path: String) throws -> Data {
    let data: Data
    if path == "-" {
        data = FileHandle.standardInput.readDataToEndOfFile()
    } else {
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw CommandError(message: "cannot read \(path)")
        }
    }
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

/// Split arguments into positional ones and `--option value` pairs.
func parseOptions(_ args: ArraySlice<String>, known: Set<String>) throws -> (positional: [String], options: [String: String]) {
    var positional: [String] = []
    var options: [String: String] = [:]
    var iterator = args.makeIterator()
    while let arg = iterator.next() {
        if arg.hasPrefix("-") && arg != "-" {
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
    var sink = StandardOutputSink()
    FitDump.write(fit, to: &sink)
}

func runBench(_ args: ArraySlice<String>) throws {
    let (positional, options) = try parseOptions(args, known: ["-n"])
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
        (".generic+dump", { FitDump.string(FitFile(data: data, parsingType: .generic)).utf8.count }),
    ]
    print("| file | mode | iterations | min | median | max |")
    print("|------|------|-----------:|----:|-------:|----:|")
    for (tag, run) in cases {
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
