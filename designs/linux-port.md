# Linux Port and `fitjson`

> Plan to build and run FitFileParser on Linux, keeping the iOS/macOS Swift API, and to ship a static `fitjson` binary for the ConnectStats server.

Status: Phases 1 and 2 done (PR #17, on top of main `27419d0`), released as 2.0.0. No Objective-C is left. The package builds and passes all tests on macOS and Linux (x86_64 and arm64) with identical golden outputs. CI builds a static musl `fitjson` for both architectures and checks it in `php:8-cli`. Phase 3 (`fitjson activity`, schema 1) is on branch `fitjson-activity`, see below. Not done: the droplet benchmark.

It is a major version because decoded values change, the `FitFileParserObjc` module is gone and `FitDevDataParser` lost public methods. ConnectStats follows `1.5.0 ..< 2.0.0`, so it only moves when its requirement is changed.

## Phase 2 results

| Commit | What | Goldens |
|---|---|---|
| `b0b4a8b` | Target `FitFileParserObjc` renamed `FitFileParserC` | identical |
| `06d79f7` | `FitDevDataParser` in Swift | identical |
| `f924aa4` | Generator emits plain C (`rzfit_c_field_info.c`, `rzfit_c_reference_mesg.c/.h`), NSString tables dropped (13.5k → 3k lines) | identical |
| `237a9a4` | Interpreter in C (`fit_interpret.c`), SDK core `.m` → `.c`; no Objective-C left | identical |
| `814d5f2` | CoreLocation shim, `LinuxMain` dropped, `scripts/linux-test.sh` | identical, macOS and Linux arm64 |
| `6f192ff` | CI: macOS, Linux, static musl build, static binary checked in `php:8-cli` | green |
| `4951cb9` | *On purpose:* scale/offset as `double` (finding 1 and 8) | `.generic` changes only |

Checks run at the end of the port (counts as of then; CI now covers x86_64 and the arm64 binary):
- **macOS** (Swift 6.4.2): 13 tests pass, golden outputs identical at every port step, for the 6 public and 5 private samples, both modes.
- **Linux arm64** (Docker `swift:6.4`, 6.4.3, `scripts/linux-test.sh`): the same 13 tests pass, with the private samples mounted. The golden outputs are byte-identical to the macOS references, before and after the scale fix.
- **Static x86_64 musl** (`swift build -c release --product fitjson --swift-sdk x86_64-swift-linux-musl -Xswiftc -gnone -Xlinker -s`, 57 MB, statically linked): run in `php:8-cli` (linux/amd64, emulated, no Swift runtime). Every public sample and mode matched the macOS output: 20 against the committed references, and the 4 files the scale fix changes against the macOS output with that fix.
- **Not run:** a droplet benchmark.

Speed, back to back against `681aa12`, M5 Max, N=50, medians (two rounds agreed):

| file | `.fast` before → after | `.generic` before → after |
|---|---:|---:|
| sample.fit | 10.2 → 7.4 ms | 21.7 → 12.7 ms |
| large.fit | 178 → 88 ms | 211 → 111 ms |

No `NSDictionary` bridge per message (developer data) and no `NSString` per field (interpreter).

Found during the port, kept as is (pinned by the goldens, see [C Layer](./c-layer.md) gotchas):
- `fit_convert` only resets the developer data buffer for messages that carry developer data. So messages without any get the developer values of the last message that had some. This is why `developer_*` fields appear on laps and events.
- Developer units are only picked up once some message has carried developer data.
- Invalid float values are never filtered: `FIT_FLOAT32_INVALID` is a NaN, so `!=` is always true.

Why: the ConnectStats server (PHP, Docker on Linux) needs the whole FIT file as JSON, to replace its archived PHP parser at import and to feed an MCP server. See connectstats_server `designs/health-mcp.md`: "Parser choice" and "FIT detail: the fitjson contract".

## Constraints

- The public Swift API (`FitFile`, `FitMessage`, `FitFieldValue`, `FitValue`, `FitMessageType`...) stays source-compatible on iOS/macOS. ConnectStats uses nothing else: checked on 2026-11-29, it has no reference to `devDataParser`, `FitDevDataParser`, `FitInterpretMesg`, `rzfit_*` or the `FitFileParserObjc` module.
- `.fast` and `.generic` keep their speed and their output.
- Code generation from `Profile.xlsx` via `python/fitsdkparser.py` stays the only source of the generated files. Never hand-edit them.
- The port must give byte-identical golden output on macOS and Linux before any change that alters the output on purpose.

## Safety net (Phase 1)

### Golden tests

`Tests/FitFileParserSwiftTests/GoldenTests.swift` runs `fitjson dump` on every sample in both modes and compares the result with references generated on macOS with the pre-port code. The references follow the branch: first from main `27419d0`, then updated on purpose by the array fix (`681aa12`).

| Samples | References |
|---|---|
| `Tests/.../samples/*.fit` up to 1 MB (4 app samples, `sample.fit` from fit-benchmarks, 3 synthetic files) | `Tests/.../golden/<file>.<mode>.jsonl`, full dump, 29 MB on disk (about 1.7 MB compressed in git) |
| `large.fit` (above 1 MB) | `golden/large.fit.<mode>.summary.json`: SHA-256 of the dump, bytes, message count, and per message type the message count and per-field counts |
| `$FITFILEPARSER_PRIVATE_SAMPLES/*.fit` (personal data, GPS; 5 files: ski tour, two strength workouts, a run with running dynamics, a ride with a power meter, documented in that folder's README) | `$FITFILEPARSER_PRIVATE_SAMPLES/golden/`, full dumps, never in the repo. Skipped when the variable is unset |

- Regenerate on purpose: `FITFILEPARSER_UPDATE_GOLDEN=1 swift test --filter GoldenTests`, and commit that diff on its own.
- When the `large.fit` hash changes: `scripts/golden-full.sh` writes the full dumps to `.build/golden-full/current` and checks the hashes. `scripts/golden-full.sh --ref <commit>` also builds `<commit>` in a temporary worktree and diffs the two. This only works for commits that have `fitjson`.
- A failure prints the first differing line and saves the actual output under the temp directory (`fitfileparser-golden/`).

### The dump format (`fitjson dump`, `Sources/FitJSONCore`)

One JSON object per message per line:
```
{"index":0,"mesg_num":0,"message":"file_id","fields":{"manufacturer":{"name":"garmin"},"time_created":{"time":1540046785},...}}
```

- Each field is one `FitValue` case:
  - `{"value":152,"unit":"bpm"}` is `.valueUnit`
  - `{"value":3}` is `.value`
  - `{"name":"running"}` is `.name`
  - `{"time":1540046785}` is `.time`, in UTC epoch seconds
  - `{"lat":..,"long":..}` is `.coordinate`, in degrees
  - Developer fields add `"developer":true`
- It is `interpretedFields()` exactly. So an identical dump means an identical public API result, for both modes.
- Determinism doesn't rely on Foundation:
  - Keys are sorted in byte order.
  - Numbers use Swift's stdlib shortest round-trip form, with integers printed without `.0`.
  - Strings are escaped by hand.
  - Hashing uses an in-tree SHA-256 (no CryptoKit on Linux).
- `fitjson dump --mode fast` exists for the golden tests. The server only uses generic.

### Benchmark baseline

`fitjson bench <file> [-n N]` parses `Data` already in memory: one warm-up run, then N timed runs, reporting min/median/max. `.generic+dump` adds `interpretedFields()` and the JSON text, which is what `fitjson` does.

Apple M5 Max, macOS 27.2, Swift 6.4.2, release build, N=20, medians:

| file | code | `.fast` | `.generic` | `.generic+dump` |
|---|---|---:|---:|---:|
| sample.fit (258 KB, 1 h run) | `130dc1a` (old main) | 9.6 ms | 37.0 ms | 124.1 ms |
| | `27419d0` (new main) | 10.1 ms | 24.2 ms | 117.3 ms |
| | `681aa12` (array fix): **port baseline** | 10.2 ms | 21.7 ms | 116.4 ms |
| large.fit (2.7 MB, 12 h) | `130dc1a` (old main) | 166.4 ms | 292.4 ms | 1227.5 ms |
| | `27419d0` (new main) | 175.3 ms | 207.8 ms | 1190.1 ms |
| | `681aa12` (array fix): **port baseline** | 185.8 ms | 220.0 ms | 1297.1 ms |

The array fix doesn't touch `.fast`, yet `.fast` on large.fit moved 6% between those two runs: that is the machine's noise for 20 runs.

fit-benchmarks' own `fitparser` agrees on the same machine (single run, warm: 11/39 ms and 170/305 ms). Its README table is from an M2 Max, so compare like with like only.

"Noticeable regression" for Phase 2: given the noise above, measure before and after back to back (same session, N=50, alternating builds), and look into anything above 5% that repeats. Compare minimums as well as medians. Linux numbers come from the same `fitjson bench` in the `swift` Docker image and on the droplet.

## Review against the Garmin SDK (after Phase 2)

Checked on 2026-11-29 with the Garmin FIT Python SDK 21.221 (`garmin-fit-sdk`, in fit-benchmarks' venv) and fitdecode. `scripts/garmin-crosscheck.py` compares `fitjson dump` (`.generic`) with Garmin, field by field, for any file, with the conventions normalised (times, merged positions, arrays as strings, unknown enum names, sub-fields).

**Fixed after the review**, each with a golden diff, values checked against Garmin:

| Commit | Issue | Golden change |
|---|---|---|
| `432385d` | Invalid floats returned as NaN (the check compared with a NaN) | `avg_flow`, `total_grit` no longer reported |
| `a8bd834` | Developer fields assigned by position, not by each message's definition: wrong values when a message lists another order or a subset (strings shifted the rest, two apps swapped). In `.generic`, `field_description` was read as the struct although raw mode is in file order, so developer fields were lost for most layouts | units on every developer value; values unchanged on the samples |
| `a8bd834` | Developer units only picked up once some message had developer data (`running.fit`: none) | same commit |
| `a8bd834` | uint32 developer values above 2^31 negative, uint64 read as signed; `dev_data_sizes` a `FIT_UINT8` (stream lost if a message's developer data exceeds 255 bytes) | — |

Fixed after that, with a test each in `DecodingFixesTests` (`.generic` unless noted):

| Commit | Issue | Garmin |
|---|---|---|
| `f35ed3f` | Messages larger than `FIT_MESG_SIZE` (254 bytes) lost the fields past it: the 275 byte session of `sample.fit` had no `total_anaerobic_training_effect`, `min_temperature`. Now 65535, with the convert state on the heap | 0.0, 19 °C |
| `25b4d38` | Masked types gave only the flag (every lap `message_index_0`): `<field>_value` now has the value, as in `.fast`; offset types (`workout_hr`) gave only the unit: `<field>` has the value, `<field>_unit` the unit | laps 0…11; 240 → 140 bpm |
| `25b4d38` | z types (uint8z…uint64z) are invalid at 0, not 0xFF (`serial_number` 0) | dropped |
| `25b4d38` | `byte` read as signed (`application_id` had negative bytes); a byte array is invalid only if all 0xFF | 143, 139… |
| `25b4d38` | Empty strings (the FIT invalid string) reported as `""` | dropped |
| `da07fb9` | Enum arrays kept only the last element (`set.category` = `squat`) | deadlift, deadlift, squat |
| `da07fb9` | An invalid element inside an array left no slot, shifting the positions after it: now an empty slot (`100\|\|150`) | [100, None, 150] |
| `8a4a1b2` | Developer values of big-endian messages were not byte swapped (both modes; `bigendian_synthetic.fit`) | 300, -70000, 1.5 |
| `da07fb9` | Sub-field scale not applied, in both modes (`duration_time` 600000 "s"); `.generic` also needed the reference field, which can come later in the message | 600 s |

**Cross-check as a test.** `scripts/crosscheck.sh` builds `fitjson` and runs `scripts/garmin-crosscheck.py` on the samples (and `$FITFILEPARSER_PRIVATE_SAMPLES` if set). It exits 1 on any value that differs, or is only on one side, beyond the named conventions, and the CI `crosscheck` job runs it on the static binary.
- **Scope:** `.generic` only. Messages the Garmin profile does not name are skipped, and a main field that we replace by its sub-field is accepted without comparing it. `.fast`, which ConnectStats uses, is covered by the golden files and `DecodingFixesTests`.
- On 2026-11-30, all 13 samples of the time agree: about 1.3 million values equal, plus about 9,000 that differ only by convention.
- With the code from before these fixes (`bacae00`) every file failed, so the check does catch these bugs.
- Needs `garmin-fit-sdk` (`python/requirements.txt`, pinned to 21.221.0; install it into `venv/` at the repo root).

Conventions on our side, accepted by the cross-check:
- unknown enum values named `<type>_<n>`
- the sub-field only, without the main field
- developer fields under their native name
- masked types as flag name + `_value`, offset types as value + `_unit`
- named `field_description` fields
- the first string of a string array
- invalid developer values dropped

Also fixed before 2.0.0:
- `weight_scale.weight` was a name in both modes (`weight_7580`) and is now 75.8 kg. The generator treats a typed field with a scale as a number, except for the type's named values (65534 stays `calculating`; the Garmin SDK scales it to 655.34).
- a type without values (`localtime_into_day`) is a number, not a name. The unknown enum convention had hidden it, so that rule can mask this kind of bug.

Still not supported (`repeat_hr` and chained files were found on the ConnectStats test files, in every version since 1.5.2):
- developer string fields (developer values are numbers)
- date arrays keep only their last valid element
- developer arrays keep only their first element
- `.generic` has no `workout_step.repeat_hr` when `target_value` matches two sub-fields: we give the first (`target_hr_zone`), Garmin both
- chained FIT files: only the first one is read (`hr` messages of HRM straps are in later ones)
- `.fast` keeps only element 0 of arrays and has no struct for some messages (`set`, `time_in_zone`, `split`); use `.generic` for those

## Findings from Phase 1 (pre-existing, now pinned by the goldens)

1. **`training_load_peak` scale.** `FIT_FIELD_INFO.scale` is a `FIT_SINT16`. The generator emits `.scale = 65536`, which truncates to 0, meaning `FIT_SCALE_NONE`, so `.generic` never divides. The fix is in the generator: widen `scale` and `offset` (to `FIT_UINT32`/`FIT_SINT32`, or a `double`). Any other field with a scale above 32767 has the same bug.
2. **`.fast` doesn't output `training_load_peak` at all.** The fast path only reads the fields in the generated reference structs (`rzfit_objc_reference_mesg.h`).
3. **`.generic` arrays lose element 0, and skip scale.** In `FitInterpretMesg.m`:
   - The first element is decoded as a double. The second element then overwrites it before the `"a|b|c"` string starts, so element 0 never reaches the string.
   - Example: `developer_id` is 16 bytes but has 15 values in the dump.
   - Arrays are joined before scale is applied, so `time_in_hr_zone` comes out in raw ms (`"439531|1484996|..."`).
   - The `fitjson` contract's `time_in_zone` (bounds, seconds) needs this fixed.
   - **Fixed in `681aa12`**, before the port. Every element is kept, scale and offset are applied, and invalid elements are still skipped, so positions shift if one in the middle is invalid. Checked against fitdecode on the ski tour and on `leftrightbalancetest` (power zones and times). Arrays of enums and dates are unchanged: the last valid element is kept.
   - Confirmed with fitdecode on the private ski tour. The first session `time_in_zone` has `hr_zone_high_boundary` = `98,119,143,161,183,201` and `time_in_hr_zone` = 103.001 … 0 s, 7 values. We output `119|143|161|183|201` and 6 raw-ms values, so the 103 s below zone 1 are lost.
   - The bounds example in health-mcp.md came from this output and inherits the error.
4. **Array elements were formatted with `NSNumber` `%@`.** Since `681aa12`, a plain C helper formats them: `%.15g`, or `%.17g` when needed to read back the same double. It is portable and moves to C unchanged. Scaled times now give non-integers (`103.001`), so the samples cover this.
5. **Two smaller problems in `FitInterpretMesg.m`.** The float64 check compares with `FIT_FLOAT32_INVALID`, and loads are unaligned (`*(FIT_UINT32*)mesg_buf`).
6. **`FitDevDataParser` converts through `NSNumber`.** It uses `numberWithInt:` for 32-bit unsigned values, so values above 2^31 wrap negative, and `numberWithFloat:` for float32.
7. **The profile update (main `25d4bfb`, 21.222.0) named most of the unknowns.**
   - 5134 is `fenix9`, messages 13/104 are `training_settings`/`battery`, `exercise_category_37` is `banded_exercises`.
   - `lap_field_num_27..30` became the `nec`/`swc` corner positions, and the unnamed session and lap fields of the ski tour have names.
   - Still unnamed: `local_device_type_8`, and a few fields on older devices.
8. **Fractional scales were dropped.** `left_power_phase` and the other power phase or position fields have a profile scale of 0.7111111 (degrees). The generator only emitted integer scales, so they stayed raw (fitdecode: 7.03°, we output 5).
   - **Findings 1 and 8 are fixed in `4951cb9`.** `scale`/`offset` are doubles, emitted with the `.fast` rule. That also fixed `precise_target_speed`, whose scale of 1000000 had become 16960: it read 395.4 m/s instead of 6.706.

The port reproduces all of these exactly. Fixes come after, as separate commits that change the goldens on purpose.

## Where the Apple-only code is

| Code | Apple-only part | Callers |
|---|---|---|
| `rzfit_objc_map.m` (generated, 10.4k lines) | 120 `rzfit_objc_field_num_to_string*` + 179 `rzfit_objc_string_from_<type>` + `type_to_string`/`unit_to_string`: about 5.5k `@"..."` lines returning `NSString*`. `@import Foundation` in the `.h` | `field_num_to_string`: only `FitDevDataParser` (native field name). `string_from_mesg_num`: only `-[FitInterpretMesg description]`. `unit_to_name`: none. The Swift layer has its own generated equivalents for all of them |
| `rzfit_objc_map.m`: `rzfit_objc_field_info*` (120 functions) | none, pure C struct returns | `FitInterpretMesg` (generic path) |
| `rzfit_objc_reference_mesg.h/.m` (generated) | none, only the `.m` extension | `fit_set_reference_mesg_defs()` from Swift, structs read by `rzfit_swift_build_mesg` |
| `fit_convert.m`, `fit.m`, `fit_crc.m` (Garmin SDK) | `.m` extension; `@import Foundation` in `fit_convert.m` is unused | `FitFile.init` |
| `FitInterpretMesg.h/.m` (289) | `NSObject`, an `NSMutableArray<NSString*>` of dynamic strings, `NSMutableString`/`NSNumber` for arrays, `NSTimeInterval` | `FitFile.init` + `build_fit_message()` (Swift extension) |
| `FitDevDataParser.h/.m` (268) | `NSObject`, `NSDictionary` results, `NSString` keys | `FitFile.init`, public property `FitFile.devDataParser` |
| `FitFieldValue.swift` | `import CoreLocation`, `CLLocationCoordinate2D` in `FitValue.coordinate` | public API |
| Tests | `import CoreLocation`, `LinuxMain.swift`/`XCTestManifests.swift` (obsolete since test discovery) | |

## Phase 2 plan

### Generator (`python/fitsdkparser.py`)

1. **Stop generating the `NSString*` functions.** Recommended over emitting `const char*`. Nothing on the path to Swift uses them:
   - `FitDevDataParser` moves to Swift and uses `rzfit_swift_field_num_to_string`.
   - The interpreter's debug description goes away.
   - That halves `rzfit_objc_map` and removes the `stringWithFormat:` defaults, which would need a caller buffer in C.
   - If a C caller ever needs names, emit `const char*` returning `NULL` for unknown values and let the caller format the fallback.
2. **Emit pure C.** The generated files become `.c`, their headers include `fit.h` instead of `@import Foundation`, and the `rzfit_objc_` prefix becomes `rzfit_c_` (internal names only).
3. **Separate commit, after the port is proven identical:** make `FIT_FIELD_INFO.scale`/`offset` `double` (findings 1 and 8), which changes the goldens on purpose.

Regenerate, check that every generated file is reproducible from the script, and check that the goldens are identical.

### `FitInterpretMesg` → C; `FitDevDataParser` → Swift

**`FitInterpretMesg` → C** (`fit_interpret.c/.h`): this is the `.generic` hot path.
- `FIT_INTERP_FIELD` stays as it is.
- `interpret` becomes `int fit_interp_message(FIT_INTERP_STATE*, FIT_CONVERT_STATE*)`.
- Dynamic strings go into a byte arena inside the state: a fixed buffer, grown with `realloc`, plus offset/length per string. Swift reads them with `String(decoding:as: UTF8.self)`.
  - That decoding matches `initWithBytes:encoding:NSUTF8StringEncoding` for valid UTF-8.
  - **For invalid UTF-8, ObjC gave `""`.** C has to detect it (or Swift has to validate) to keep that behaviour. This is the main equality risk.
- Arrays are joined with the existing `fit_interp_format_double` (finding 4), already plain C.
- Loads go through `memcpy`: same values, defined behaviour.
- Why not Swift: this loop runs for every field of every message, and the Swift code would need unsafe pointers over `FIT_CONVERT_STATE` anyway. C keeps the speed and the shape `build_fit_message()` already reads.

**`FitDevDataParser` → Swift** (`Sources/FitFileParser/FitDevDataParser.swift`):
- It is dictionary bookkeeping, which is natural in Swift.
- Today it builds an `NSDictionary` for every message and bridges it into Swift (`parseData()` is called once per message). Native Swift should be no slower, likely faster.
- It keeps the class name, so the public `FitFile.devDataParser: FitDevDataParser?` still compiles, and keeps `units()`/`nativeFields()` as public methods.
- It reproduces the `NSNumber` conversions of finding 6 bit for bit: `Int32(truncatingIfNeeded:)` for uint32, `Double(Float)` for float32.
- The `FIT_FIELD_DESCRIPTION_MESG` buffer stays a C struct read through an `UnsafePointer`.

### SPM layout

```
FitFileParserC    (C)      fit.c, fit_crc.c, fit_convert.c, fit_interpret.c,
                           rzfit_c_field_info.c, rzfit_c_reference_mesg.c (generated)
                           include/: fit.h, fit_config.h, fit_convert.h, fit_interpret.h, rzfit_c_*.h
FitFileParser     (Swift)  public API + generated Swift maps + FitDevDataParser.swift + coordinate shim
FitJSONCore       (Swift)  dump (Phase 1), activity document (Phase 3); internal, not a product
fitjson           (exe)    dump, bench, activity
FitFileParserSwiftTests
```

- **Rename** `FitFileParserObjc` to `FitFileParserC`. No client imports it. Keeping the old name would work but mislead.
- **C types still visible.** `FIT_MESG_NUM`, `FIT_UINT16` and friends stay visible through `FitFileParser`'s public signatures, like today.
- **Tools version** stays 5.5 (`executableTarget`); there's no need to raise it for Linux. Platforms stay `macOS 10.14 / iOS 11`. Raise them only if a toolchain warning forces it. ConnectStats targets iOS 18.6 / macOS 13, so it is not affected either way.

### CoreLocation

In `FitFieldValue.swift`:
```swift
#if canImport(CoreLocation)
import CoreLocation
#else
public typealias CLLocationDegrees = Double
public struct CLLocationCoordinate2D: Sendable {
    public var latitude: CLLocationDegrees
    public var longitude: CLLocationDegrees
    public init() { latitude = 0; longitude = 0 }
    public init(latitude: CLLocationDegrees, longitude: CLLocationDegrees) { ... }
}
#endif
```
Apple platforms are unchanged. On Linux the source API is the same. The tests import CoreLocation only under the same `#if`.

### Linux CI (`.github/workflows/swift.yml`)

- **Existing `macos` job:** update `actions/checkout@v2` to v4. It runs build and test, the goldens included.
- **New `linux` job:** `container: swift:<x.y>`, matching the macOS toolchain (6.4 today). Steps: `swift build`, `swift test` (goldens included), `swift build -c release --product fitjson`, and `fitjson bench` on both files, for the log, not as a gate.
- **New `static` job, or a step in `linux`:**
  - Install the matching Static Linux SDK (`swift sdk install <url> --checksum <sum>`).
  - Run `swift build -c release --swift-sdk x86_64-swift-linux-musl --product fitjson`.
  - Run that binary on the samples in a plain `php:8-cli` container, comparing against the goldens. That proves it needs no Swift runtime.
- Delete `Tests/LinuxMain.swift` and `XCTestManifests.swift`. Test discovery is automatic.

### Static Linux build

- **Build:**
  ```
  swift sdk install https://download.swift.org/swift-<ver>-release/static-sdk/... --checksum ...
  swift build -c release --swift-sdk x86_64-swift-linux-musl --product fitjson
  # → .build/x86_64-swift-linux-musl/release/fitjson
  ```
  Use `aarch64-swift-linux-musl` for arm64. The droplet is x86_64; check it before Phase 3.
- **Where to build:**
  - On Linux: the `swift` Docker image.
  - On macOS: cross-compiling needs a swift.org toolchain of the same version as the SDK. The Xcode toolchain can't use the static SDK.
- **Docker:** in the PHP image, `COPY fitjson /usr/local/bin/`. It goes in the README in Phase 3.
- **Binary size:** full Foundation in a static binary pulls in ICU data (tens of MB), which is accepted.
- **Fallback:** if size or startup becomes a problem, restrict `FitFileParser`/`FitJSONCore` to `FoundationEssentials` (`Data`, `Date`, `URL`). That means replacing `replacingOccurrences(of:with:)` in `FitMessage.interpretedFields()` and `String(format:)` in the bench output.
- **`fitjson activity`** writes records as a stream (column by column, straight to stdout), never as one `JSONEncoder` graph.

### Commit sequence

1. Generator emits C, without the NSString functions; regenerate. Goldens identical.
2. SDK core `.m` → `.c`; `fit_interpret.c` (keeping main's `fieldsPointer` and `FIT_MAX_FIELD_COUNT` bounds); `FitDevDataParser.swift`; target renamed to `FitFileParserC`. Goldens identical on macOS; bench against `681aa12`.
3. Coordinate shim, test cleanup, Linux job in CI. Goldens identical on Linux; bench on Linux and on the droplet.
4. Static build job. The static binary's dump is identical to the goldens.
5. *Changes the goldens on purpose:* scale and offset as `double` in the generator (`training_load_peak`, power phase).

All done; see Phase 2 results above for the commits.

Already done before the port: the FIT profile update (main `25d4bfb`) and the `.generic` array fix (`681aa12`).

## Public API impact

| Change | Effect | ConnectStats |
|---|---|---|
| `FitFile.devDataParser` becomes a Swift class with the same name | The ObjC methods (`initState:`, `recordDeveloperField:`, `parseData`) are no longer public | Not used |
| Module `FitFileParserObjc` renamed `FitFileParserC` | `import FitFileParserObjc` stops compiling | Not imported |
| `CLLocationCoordinate2D` on Linux is our struct | None on Apple platforms | — |
| New executable product `fitjson`; tools version 5.3 → 5.5 | Needs Xcode 13 or later to resolve the package | Fine |
| Deliberate fixes (profile and arrays done; scale to come) | Values and names change for those fields. Arrays now include element 0, and times are in seconds | Visible in the app: review the golden diffs with that in mind |

Nothing else in the public Swift API changes.

## Risks

- **Exact equality across platforms.**
  - Numbers and keys in the dump don't depend on Foundation, and parsing is integer work plus IEEE division and subtraction, so it is identical on arm64 and x86_64.
  - The remaining risks are invalid UTF-8 strings (see the interpreter section) .
- **The goldens only cover what the samples contain.** That leaves out invalid UTF-8 and most developer field base types; the developer fields in the samples are from `running.fit` and `sample.fit`. The private samples add strength `set`, running dynamics, a power meter and 1 Hz recording. A chest-strap file is still missing, and no activity file carries `workout_step`.
- **C macro import.** `FIT_MESG_NUM_*` are `((FIT_MESG_NUM)n)` macros. The same clang importer runs on Linux, so this is low risk, and the CI job proves it.
- **Endianness and layout.**
  - `fit_config.h` fixes `FIT_ARCH_ENDIAN_LITTLE`. arm64 and x86_64 are both little-endian and LP64.
  - The reference structs carry no packing pragmas and rely on natural alignment, so they have the same layout on both.
  - Big-endian is unsupported, as today.
- **Toolchain coupling.** The static SDK must match the compiler version exactly, so pin both in CI.
- **Speed of `.generic+dump`.** It is 3 to 4 times the parse, because of `interpretedFields()` (dictionary rebuild, `replacingOccurrences` on every `_lat` key) and building the JSON text. This doesn't block the port. For Phase 3, optimise inside `FitJSONCore` without changing what `interpretedFields()` returns.
- **Repo size.** The goldens are about 1.7 MB compressed per full regeneration. Each deliberate change adds its diff.

## Phase 3: `fitjson activity` (schema 1)

`fitjson activity <file|-> [--no-records] [--include-unknown] [--efforts]`, for the ConnectStats server: the import step (`--no-records`) and the MCP server (full). `FitJSONCore/FitActivity.swift`; the format is in its header comment and the README.

Layout, decided 2026-12-05. It replaces the curated draft in health-mcp.md (`devices`, `splits`, `time_in_zone` with `bounds`/`seconds`):
- `messages`: every message except `record`, grouped by FIT name, in file order. A curated layout would rename and pick fields, which is the MCP server's job, and would hide new messages until someone adds them. Grouping is also simpler, and `session` and `sport` are arrays because multisport files have several.
- `records`: `count` and `columns`, one array per field, `null` where a record lacks it, real timestamps.
- `units`: per message name and field, once. Positions are `degrees`; array fields get the profile unit (`time_in_hr_zone`: `s`).
- Values: numbers, enum names (unknown values keep today's strings, `garmin_product_5134`), times as UTC epoch seconds, positions in degrees split into `<field>_lat`/`<field>_long`, arrays as JSON arrays with `null` for an invalid element, invalid values left out, `developer_` prefix kept. Developer field sources are not given: join `developer_data_id`/`field_description` from `messages` if needed.
- `--no-records` also leaves out the per-second messages in `FitActivity.streamMessages` (`hrv`, `beat_intervals`, `respiration_rate`, `gps_metadata`, sensor data).
- `--no-records` keeps one `device_info` per `device_index` (2.1.1): the fields of all its messages, each with its latest value, in order of first appearance. Edge 840/850/1040/1050, fenix 8 and FR570 repeat every sensor's status every few seconds. On 305 files from the ConnectStats droplet (6 Dec), 28 summaries were over 100 KB because of it, up to 6 MB from 17,443 `device_info` in one ride. Full output keeps every message.
- Droplet cost per file (2 AMD vCPU, through PHP `shell_exec`): 3.4 ms fixed for the process (start, Foundation), then a cold parse. On a 48 KB file, 13.4 ms in all, vs 5.2 ms for the warm in-process parse and 13.3 ms for phpFITFileAnalysis. For bulk reprocessing, a batch mode (many files per process) would remove the per-process cost.
- `incomplete` (2.2.0): `"truncated"` or `"decode_error"` after `schema`, only when the file was not fully decoded, so complete files are byte-identical and `schema` stays 1. Exit code 0, with a one-line warning on stderr. It is a warning, not a reason to reject a file: some tools write a wrong CRC after good data.
- `--include-unknown` keeps `*field_num_N` fields and `mesg_num_N` messages.
- `--efforts` adds the best effort curves, the only thing in the document that is derived: [Best Efforts](./best-efforts.md).

Arrays: the C layer sets `string_is_array` to 2 for numeric arrays (1 was enum arrays), and `FitMessage.isArray(key:)` exposes it, so `activity` splits `"a|b|c"` only for real arrays, never for a string from the file. `FitMessage.profileUnit(key:)` gives the unit of array fields. Both are additive; the dump and its goldens are unchanged.

Speed: `activity` on large.fit (12 h, 42.7k records) went from 1.1 s to 425 ms (M5 Max), against 113 ms for the parse. The fixes also speed up `interpretedFields()` for every caller (540 → 230 ms for parse + fields), with identical output:
- `rzfit_swift_unit_for_field` is a generated `switch` over every field name, run as string compares for every value: cached per message number (`FitUnitCache`, one lock per message);
- `_lat`/`_long` keys built by suffix instead of `replacingOccurrences` (Foundation, slow); every profile field ending in `_lat` holds it once;
- dictionary capacity reserved.
`fitjson bench` reports `.generic+fields` and `.generic+activity`, and `--only` picks one.

Tests: `GoldenTests.testActivityGolden*` pin `activity` and `activity-norecords` for every public and private sample (`<file>.<variant>.json`, or a sha256 summary over 1 MB), and CI compares the static binary's output with them in `php:8-cli`. `ActivityTests` check the shape on any file: aligned columns, split positions, arrays, units, `--no-records`, `--include-unknown`. macOS and Linux arm64 give identical output.

Reviewed on the private ski tour against health-mcp.md: `training_load_peak` 146.73, ascent/transition/descent splits (250 m at 0.057 m/s), smart-recording gaps, wrist HR only.

Still missing from the samples: a chest-strap activity (a 1 Dec ride worn with a strap shows no HR sensor in `device_info`: the strap wasn't connected), and an activity file with `workout_step`.

## References

- [Obj-C Bridge](./objc-bridge.md): the layer being ported
- [Code Generation](./code-generation.md): generator changes
- [FitFile](./fit-file.md), [FitMessage](./fit-message.md): the API that must not change
- connectstats_server `designs/health-mcp.md`: why, and the `fitjson` contract
