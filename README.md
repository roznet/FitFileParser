# Fit File Parsing for swift [![Actions Status](https://github.com/roznet/FitFileParser/workflows/CI/badge.svg)](https://github.com/roznet/FitFileParser/actions)

This code provide a Swift Package for parsing the Fit Files format typically produced by Garmin Devices and other fitness devices.

It uses the official [Fit SDK](https://developer.garmin.com/fit)

You can see a few example of how to use it on iOS and macOS in [fit-sdk-swift](https://github.com/roznet/fit-sdk-swift)

This package is also fully integrated into the open source and released MacOS and iOS apps [FitFileExplorer and ConnectStats](https://github.com/roznet/connectstats).

The open source app [FitFileExplorer](https://itunes.apple.com/us/app/fit-file-explorer/id1244431640?ls=1&mt=12) that uses this library can be especially helpful in exploring the structure of a fit files while working with the package.

## How to Install

It's fairly straight forward to use from an xcode project, following the standard approach to [add a Swift Package](https://developer.apple.com/documentation/xcode/adding_package_dependencies_to_your_app):

- you can use the File/Swift Package/Add package dependency function, choose your project and enter the url of the package `https://github.com/roznet/FitFileParser`
- Add the package as a dependency to your target
- `import FitFileParser` in the target code where you want to parse a fit file

## How to use

A fit file is loaded using `let fitfile = FitFile(file: URL)` or `let fitfile = FitFile(data : Data)`

You can then use access function like `fitfile.messages(forMessageType: FitMessageType.session)` to get objects of type `FitMessage`

The type `FitMessageType` represent the messages type (mesg_num in the sdk). You can access all the known messages with syntax like `FitMessageType.record`, `FitMessageType.session`, `FitMessageType.sport`, ...

The function `message.interpretedFields()` provide access to the fields for the message as a dictionary of keys to `FitFieldValue` which can be either a date, a string, a double value, a double value with unit or a gps coordinate.

Here is a full example

```swift
if let fit = FitFile(file: path ) {
    var gps : [CLLocationCoordinate2D] = []
    var hr  : [Double] = []
    var ts  : [Date]   = []
    for message in fit.messages(forMessageType: .record) {
        if let one_gps = message.interpretedValue(key: "position"),
           let one_hr  = message.interpretedValue(key: "heart_rate"),
           let one_ts  = message.interpretedValue(key: "timestamp") {
            if case let FitValue.coordinate(coord) = one_gps {
                gps.append( coord )
            }
            if case let FitValue.time(date) = one_ts {
                ts.append( date )
            }
            if case let FitValue.valueUnit(d , _) = one_hr {
                hr.append( d )
            }
        }
    }
}
```
Alternatively you can use the convenience optional computed property to get the value if more convenient

```swift
//...
 if let one_gps = message.interpretedField(key: "position")?.coordinate,
    let one_hr  = message.interpretedField(key: "heart_rate")?.valueUnit?.value,
    let one_ts  = message.interpretedField(key: "timestamp")?.time {
     gps.append( one_gps )
     ts.append( one_ts)
     hr.append( one_hr )
}
//...
```


## Command line: `fitjson`

The package also builds `fitjson`, which turns a FIT file into JSON. It builds on macOS and Linux, and CI builds static Linux binaries (x86_64 and arm64) that need no Swift runtime.

```
fitjson activity <file|-> [--no-records] [--include-unknown] [--efforts]   the whole file as one JSON document
fitjson efforts  <document|->                                    the best efforts of such a document
fitjson dump     <file|-> [--mode generic|fast]                 every message and field, one JSON line each
fitjson bench    <file> [-n iterations] [--only generic+activity]
```

`activity` (schema 1) groups every message by its FIT name under `messages`, puts the `record` messages in `records.columns` (one array per field, `null` where a record lacks it), and gives units once per message and field under `units`:

```json
{"schema":1,
 "messages":{"session":[{"sport":"cycling","total_ascent":44,"training_load_peak":148.23,...}],
             "time_in_zone":[{"hr_zone_high_boundary":[98,118,139,155,178,196],...}], ...},
 "records":{"count":1755,"columns":{"timestamp":[1796110921,...],"heart_rate":[87,88,...],"position_lat":[51.47,...],...}},
 "units":{"record":{"heart_rate":"bpm","position_lat":"degrees",...},...}}
```

Values keep FIT's names, with scale and offset applied: times are UTC epoch seconds, positions are degrees split into `_lat`/`_long`, arrays are JSON arrays and developer fields keep the `developer_` prefix. `--no-records` leaves out the records and other per-second messages (`hrv`, sensor data), and keeps one `device_info` per device with the latest value of each field, for a summary of a few KB. `--include-unknown` adds the fields and messages the profile doesn't name.

`--efforts` adds the best effort curves of each session (see `BestEfforts` below), also with `--no-records`:

```json
"efforts":{"version":6,"sessions":[
  {"power":{"points":[[5,410,1203,0],[300,212.4,87,12],...],"joined":[[300,320,200,0,100]]},"developer_power":{...},"hr":{...},"pace":{...},"climb_rate":{...}}]}
```

A point is seconds (metres for `pace`), value, start in the session and seconds standing still (`null`: not known). `joined` has the points that are better across pauses, with the paused seconds at the end, or `null`. `"points":[]` was not recorded, is too short or isn't for that sport. Not calculated is never empty: `efforts` is missing without the option, and `fitjson efforts` gives `"sessions":null` for a document without its records.

For a truncated or damaged file the output has the messages that could be read. `activity` then adds `"incomplete":"truncated"` or `"incomplete":"decode_error"` after `schema`, and `fitjson` prints a warning on stderr; the exit code stays 0. In the library, see `FitFile.decodeStatus`.

## Best efforts: `BestEfforts`

A second library of the package calculates the best power and heart rate over a duration, the best pace over a distance and the best climb rate of an activity. It is exact (no resampling), linear per duration, and never goes over a pause unless asked. The power of a foot pod (Stryd), a developer field, has a curve of its own on runs, `developerPower`, never mixed with the watch's.

```swift
import FitFileParser
import BestEfforts

let curves = BestEfforts.curves(of: BestEfforts.Activity(fitFile: fitFile))   // one per session
curves[0][.power]?.points.first { $0.size == 1200 }?.value                    // best 20 min, in W
```

## Approach

This code builds upon the example c code from the official SDK and integrate it into swift to generate a native object with an array of messages made of native swift dictionaries. It adds support for developer fields and a  `.generic` parsing mode to process any message and field not predefined in the profile.

When using the `.fast` parsing mode (from the sdk c example), all the keys and fields are generated from the types defined in `Profile.xlsx` from the example SDK. 

There are two available approaches to parsing, determined by the `parsingType` argument in the `FitFile` constructor:

- `.fast` this method will only parse the fields defined as an example in the `Profile.xlsx` and therefore matching those in `fit_example.h` from the sdk. This approach is the fastest as it relies on pre-defined static parsing of the fields.
- `.generic` this method will blindly convert all the messages found in the files, interpreting as much as possible from the information in `Profile.xlsx` as possible, but also building information from unkonwn messages and types. This approach is a bit slower as tries to interpret each fields dynamically.

All the required code is auto generated by running a python script `fitsdkparser.py` that takes as input the `Profile.xlsx` from the sdk.

## Update for a new SDK

Garmin publishes `Profile.xlsx` in the releases of [fit-sdk-tools](https://github.com/garmin/fit-sdk-tools), about once or twice a month.

```
scripts/update-profile.sh --check    # is there a newer version, and what changed in it
scripts/update-profile.sh            # download it, regenerate the code and run the tests
```

It needs `openpyxl`: `python3 -m venv venv && venv/bin/pip install openpyxl`. Nothing is committed: review the changes with `git diff`. In Claude Code, `/update-fit-profile` does the same and opens the pull request.

## Why implement this Library?

The main motivation to write this library was speed of parsing the fit file for the ConnectStats use case.

This library was built to replace the original cpp code from the SDK used in ConnectStats and FitFileExplorer. As ConnectStats now [receives the FIT files](https://github.com/roznet/connectstats_server) from Garmin, the files are parsed live on the phone as they are received and performance was therefore important for the user experience. 

The cpp parsing ended up very slow, and it made fit file parsing on [ConnectStats or FitFileExplorer](https://github.com/roznet/connectstats) quite slow. This approach in c/swift is much faster.

You can check the [benchmarking of the library](https://github.com/roznet/fit-benchmarks) versus a few others.
