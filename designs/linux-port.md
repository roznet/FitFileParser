# Linux Port and `fitjson`

> Plan to build and run FitFileParser on Linux, keeping the iOS/macOS Swift API, and to ship a static `fitjson` binary for the ConnectStats server.

Status: Phase 1 done (golden tests, benchmark baseline, this plan), on branch `linux-port`. Phases 2 (port) and 3 (`fitjson activity`) not started.

Why: the ConnectStats server (PHP, Docker on Linux) needs the whole FIT file as JSON, to replace its archived PHP parser at import and to feed an MCP server. See connectstats_server `designs/health-mcp.md`: "Parser choice" and "FIT detail: the fitjson contract".

## Constraints

- The public Swift API (`FitFile`, `FitMessage`, `FitFieldValue`, `FitValue`, `FitMessageType`...) stays source-compatible on iOS/macOS. ConnectStats uses nothing else: checked on 2026-11-29, it has no reference to `devDataParser`, `FitDevDataParser`, `FitInterpretMesg`, `rzfit_*` or the `FitFileParserObjc` module.
- `.fast` and `.generic` keep their speed and their output.
- Code generation from `Profile.xlsx` via `python/fitsdkparser.py` stays the only source of the generated files. Never hand-edit them.
- The port must give byte-identical golden output on macOS and Linux before any change that alters the output on purpose.

## Safety net (Phase 1)

### Golden tests

`Tests/FitFileParserSwiftTests/GoldenTests.swift` runs `fitjson dump` on every sample in both modes and compares the result with references generated on macOS with the pre-port code (commit `130dc1a`).

| Samples | References |
|---|---|
| `Tests/.../samples/*.fit` up to 1 MB (4 app samples + `sample.fit` from fit-benchmarks) | `Tests/.../golden/<file>.<mode>.jsonl`, full dump, 29 MB on disk (about 1.7 MB compressed in git) |
| `large.fit` (above 1 MB) | `golden/large.fit.<mode>.summary.json`: SHA-256 of the dump, bytes, message count, and per message type the message count and per-field counts |
| `$FITFILEPARSER_PRIVATE_SAMPLES/*.fit` (personal data, GPS) | `$FITFILEPARSER_PRIVATE_SAMPLES/golden/`, full dumps, never in the repo. Skipped when the variable is unset |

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

Apple M5 Max, macOS 27.2, Swift 6.4.2, release build, N=20, commit `130dc1a` + Phase 1:

| file | `.fast` median | `.generic` median | `.generic+dump` median |
|---|---:|---:|---:|
| sample.fit (258 KB, 1 h run) | 9.6 ms | 37.0 ms | 124.1 ms |
| large.fit (2.7 MB, 12 h) | 166.4 ms | 292.4 ms | 1227.5 ms |

fit-benchmarks' own `fitparser` agrees on the same machine (single run, warm: 11/39 ms and 170/305 ms). Its README table is from an M2 Max, so compare like with like only.

"Noticeable regression" for Phase 2: more than 5% on any median, macOS or Linux. Linux numbers come from the same `fitjson bench` in the `swift` Docker image and on the droplet.

## Findings from Phase 1 (pre-existing, now pinned by the goldens)

1. **`training_load_peak` scale.** `FIT_FIELD_INFO.scale` is a `FIT_SINT16`. The generator emits `.scale = 65536`, which truncates to 0, meaning `FIT_SCALE_NONE`, so `.generic` never divides. The fix is in the generator: widen `scale` and `offset` (to `FIT_UINT32`/`FIT_SINT32`, or a `double`). Any other field with a scale above 32767 has the same bug.
2. **`.fast` doesn't output `training_load_peak` at all.** The fast path only reads the fields in the generated reference structs (`rzfit_objc_reference_mesg.h`).
3. **`.generic` arrays lose element 0, and skip scale.** In `FitInterpretMesg.m`:
   - The first element is decoded as a double. The second element then overwrites it before the `"a|b|c"` string starts, so element 0 never reaches the string.
   - Example: `developer_id` is 16 bytes but has 15 values in the dump.
   - Arrays are joined before scale is applied, so `time_in_hr_zone` comes out in raw ms (`"439531|1484996|..."`).
   - The `fitjson` contract's `time_in_zone` (bounds, seconds) needs this fixed.
   - Confirmed with fitdecode on the private ski tour. The first session `time_in_zone` has `hr_zone_high_boundary` = `98,119,143,161,183,201` and `time_in_hr_zone` = 103.001 … 0 s, 7 values. We output `119|143|161|183|201` and 6 raw-ms values, so the 103 s below zone 1 are lost.
   - The bounds example in health-mcp.md came from this output and inherits the error.
4. **Array elements are formatted with `NSNumber` `%@`.** Every array in the samples holds integers, so non-integer formatting is untested.
5. **Two smaller problems in `FitInterpretMesg.m`.** The float64 check compares with `FIT_FLOAT32_INVALID`, and loads are unaligned (`*(FIT_UINT32*)mesg_buf`).
6. **`FitDevDataParser` converts through `NSNumber`.** It uses `numberWithInt:` for 32-bit unsigned values, so values above 2^31 wrap negative, and `numberWithFloat:` for float32.
7. **Unknown products still to name** in the samples: `garmin_product_2957`, `3107`, `3296`, `3592`, and `5134` in the ski tour.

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
3. **Separate commit, after the port is proven identical:** widen `FIT_FIELD_INFO.scale`/`offset` (finding 1), which changes the goldens on purpose.

Regenerate, check that every generated file is reproducible from the script, and check that the goldens are identical.

### `FitInterpretMesg` → C; `FitDevDataParser` → Swift

**`FitInterpretMesg` → C** (`fit_interpret.c/.h`): this is the `.generic` hot path.
- `FIT_INTERP_FIELD` stays as it is.
- `interpret` becomes `int fit_interp_message(FIT_INTERP_STATE*, FIT_CONVERT_STATE*)`.
- Dynamic strings go into a byte arena inside the state: a fixed buffer, grown with `realloc`, plus offset/length per string. Swift reads them with `String(decoding:as: UTF8.self)`.
  - That decoding matches `initWithBytes:encoding:NSUTF8StringEncoding` for valid UTF-8.
  - **For invalid UTF-8, ObjC gave `""`.** C has to detect it (or Swift has to validate) to keep that behaviour. This is the main equality risk.
- Arrays are joined with `snprintf`:
  - `%lld` for integers.
  - For non-integers, reproduce what `NSNumber` prints. Before removing the ObjC, capture it in a macOS-only test over a range of doubles (`%.17g` vs `NSNumber.description`), since no sample has fractional arrays.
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
2. SDK core `.m` → `.c`; `fit_interpret.c`; `FitDevDataParser.swift`; target renamed to `FitFileParserC`. Goldens identical on macOS; bench within 5%.
3. Coordinate shim, test cleanup, Linux job in CI. Goldens identical on Linux; bench on Linux and on the droplet.
4. Static build job. The static binary's dump is identical to the goldens.
5. *Changes the goldens on purpose:* `training_load_peak` scale (widen `scale`/`offset` in the generator).
6. *Changes the goldens on purpose:* FIT profile update (`python/fitsdkupdate.py`), which should name the products and fields above.
7. *Changes the goldens on purpose, to decide:* `.generic` arrays (keep element 0, apply scale). `fitjson`'s `time_in_zone` needs it, but it also changes what the app sees for zone arrays.

## Public API impact

| Change | Effect | ConnectStats |
|---|---|---|
| `FitFile.devDataParser` becomes a Swift class with the same name | The ObjC methods (`initState:`, `recordDeveloperField:`, `parseData`) are no longer public | Not used |
| Module `FitFileParserObjc` renamed `FitFileParserC` | `import FitFileParserObjc` stops compiling | Not imported |
| `CLLocationCoordinate2D` on Linux is our struct | None on Apple platforms | — |
| New executable product `fitjson`; tools version 5.3 → 5.5 | Needs Xcode 13 or later to resolve the package | Fine |
| Deliberate fixes (scale, arrays, profile) | Values and names change for those fields in `.generic` | Visible in the app: review the golden diffs with that in mind |

Nothing else in the public Swift API changes.

## Risks

- **Exact equality across platforms.**
  - Numbers and keys in the dump don't depend on Foundation, and parsing is integer work plus IEEE division and subtraction, so it is identical on arm64 and x86_64.
  - The remaining risks are invalid UTF-8 strings (see the interpreter section) and the formatting of non-integer arrays (finding 4).
- **The goldens only cover what the samples contain.** That leaves out invalid UTF-8, float arrays, and developer fields of every base type. The developer fields in the samples are from `running.fit` and `sample.fit`. The private samples (strap, strength `set`, running dynamics, `workout_step`, 1 Hz) extend the coverage.
- **C macro import.** `FIT_MESG_NUM_*` are `((FIT_MESG_NUM)n)` macros. The same clang importer runs on Linux, so this is low risk, and the CI job proves it.
- **Endianness and layout.**
  - `fit_config.h` fixes `FIT_ARCH_ENDIAN_LITTLE`. arm64 and x86_64 are both little-endian and LP64.
  - The reference structs carry no packing pragmas and rely on natural alignment, so they have the same layout on both.
  - Big-endian is unsupported, as today.
- **Toolchain coupling.** The static SDK must match the compiler version exactly, so pin both in CI.
- **Speed of `.generic+dump`.** It is 3 to 4 times the parse, because of `interpretedFields()` (dictionary rebuild, `replacingOccurrences` on every `_lat` key) and building the JSON text. This doesn't block the port. For Phase 3, optimise inside `FitJSONCore` without changing what `interpretedFields()` returns.
- **Repo size.** The goldens are about 1.7 MB compressed per full regeneration. Each deliberate change adds its diff.

## Phase 3 (outline)

`fitjson activity <file|->` per the contract in health-mcp.md, decided 2026-11-29:
- Positions in degrees, as separate columns: `position_lat`/`position_long`, `start_position_lat`/`start_position_long`, and so on.
- Unknown enums keep today's strings (`garmin_product_5134`).
- Developer fields keep the `developer_` prefix. Their units and source (developer data id / application) go under `units`.

Freeze schema 1 against the samples, and list the cases they lack.

## References

- [Obj-C Bridge](./objc-bridge.md): the layer being ported
- [Code Generation](./code-generation.md): generator changes
- [FitFile](./fit-file.md), [FitMessage](./fit-message.md): the API that must not change
- connectstats_server `designs/health-mcp.md`: why, and the `fitjson` contract
