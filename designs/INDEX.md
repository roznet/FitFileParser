# FitFileParser

> Swift library for parsing Garmin FIT files into type-safe Swift objects, built on the official Garmin FIT SDK.

Install: Add `https://github.com/roznet/FitFileParser` via Swift Package Manager

## Modules

### FitFile
Main entry point for parsing FIT files. Supports fast (pre-compiled) and generic (dynamic) parsing modes with memory cache management.
Key exports: `FitFile`, `FitMessageType`, `FitFieldKey`
→ Full doc: fit-file.md

### FitMessage & FitFieldValue
Message and field value types returned by parsing. Provides type-safe access to coordinates, dates, values with units, and enum names. Codable for JSON serialization.
Key exports: `FitMessage`, `FitFieldValue`, `FitValue`, `FitDoubleUnit`
→ Full doc: fit-message.md

### C Layer
Plain C layer (no Foundation, builds on Linux) on the Garmin FIT SDK binary format. Handles raw byte parsing, CRC validation, and generic message interpretation.
Key exports: `fit_convert`, `fit_interpret` (`FIT_INTERP_STATE`), `rzfit_c_field_info`; Swift side `FitInterpretMesg`, `FitDevDataParser`
→ Full doc: c-layer.md

### Code Generation
Python tooling that generates Swift and C mapping code from the Garmin FIT SDK Profile.xlsx. Keeps the library in sync with new SDK releases.
Key exports: `fitsdkparser.py`, `fitsdkupdate.py`
→ Full doc: code-generation.md

### Linux Port & fitjson
Building on Linux and shipping a static `fitjson` CLI: golden tests (`fitjson dump` of every sample in both modes, `fitjson activity` with and without records), benchmark baseline, generator/C/Swift split, SPM layout, Linux CI, static musl build, public API impact, the `activity` schema 1 document.
Key exports: `fitjson` (`activity`, `dump`, `bench`), `FitJSONCore.FitActivity`, `FitJSONCore.FitDump`, `FitMessage.isArray(key:)`, `GoldenTests`, `ActivityTests`, `scripts/golden-full.sh`
→ Full doc: linux-port.md

### Best Efforts
Best power, heart rate, pace and climb rate of an activity, exact, for any duration or distance. A library of its own in this package, for ConnectStats (app and, later, server).
Key exports: `BestEfforts.curves(of:sizes:)`, `BestEfforts.Activity(fitFile:)`, `BestEfforts.version`; in `fitjson`: `activity --efforts`, `efforts` (`FitJSONCore.FitEfforts`)
→ Full doc: best-efforts.md
