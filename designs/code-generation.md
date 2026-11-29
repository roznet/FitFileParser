# Code Generation

> Python tooling that generates Swift and Objective-C code from the Garmin FIT SDK Profile.xlsx.

## Intent

The FIT SDK defines 100+ message types with 1000+ fields, each with types, units, scales, and offsets. Hand-coding all this would be unmaintainable. Instead, a Python script reads the authoritative `Profile.xlsx` and generates the mapping code. This makes SDK updates mechanical: drop in new Profile.xlsx, regenerate, done.

## Architecture

```
Profile.xlsx (Garmin FIT SDK)
    |
    v
fitsdkparser.py -- reads Excel, generates 4 output files:
    |
    +--> rzfit_swift_map.swift          (~13,400 lines) -- Swift message builders
    +--> rzfit_swift_reverse_map.swift  (~13,800 lines) -- value/unit reverse lookups
    +--> rzfit_objc_map.h/.m           -- Obj-C fast-path field extraction
    +--> rzfit_objc_reference_mesg.h/.m -- Obj-C reference implementations
```

**Key files:**
- `python/fitsdkparser.py` (~81KB) -- main generation script
- `python/Profile.xlsx` -- Garmin SDK input
- `python/fitsdkversion.txt` -- tracks current SDK version (21.222.0)
- `python/fitsdkupdate.py` -- copies Profile.xlsx and records the version, from a `garmin/fit-sdk-tools` clone or a full SDK zip

## Usage Examples

```bash
# Update to a new SDK version: Garmin publishes Profile.xlsx on github
git -C ~/Developer/external/fit-sdk-tools pull   # clone of https://github.com/garmin/fit-sdk-tools
cd python
python fitsdkupdate.py ~/Developer/external/fit-sdk-tools   # copies Profile.xlsx, version from git tag

# Generate all mapping code from Profile.xlsx (needs openpyxl)
python fitsdkparser.py generate Profile.xlsx
swift test
```

## Key Choices

- **Excel as source of truth:** Profile.xlsx is the Garmin-maintained definition of all FIT message types. Using it directly means we don't maintain a parallel schema.
- **Four generated files:** Split between Swift (consumer-facing lookups) and Obj-C (binary parsing). Swift files handle name-to-value mapping and unit lookups; Obj-C files handle raw byte extraction.
- **Switch-based dispatch:** Generated code uses large switch statements rather than dictionaries for performance on mobile devices.
- **Never trap on file data:** `rzfit_swift_string_for_type` receives every enum/typed value as `FIT_UINT32` and narrows it to the field's own type with `FIT_X(exactly: val)`. A value that does not fit (vendor enum, corrupt byte, or a file whose definition message declares a wider base type than the profile) falls through to the default `"fit_type_<type>_<val>"`. Plain `FIT_X(val)` would trap and kill the host app; `truncatingIfNeeded:` would return a plausible but wrong name (see PR #15 and its follow-up).
- **Special field types handled:** The generator knows about component fields (multi-value packed into one), masked fields (bitwise extraction), offset fields (value + offset), and reference fields (conditional interpretation).

## Patterns

- All generated files have a header comment: do not edit manually.
- Field names in generated code match Profile.xlsx exactly (snake_case).
- The generator creates both forward maps (type -> field names) and reverse maps (field value -> human string, field -> unit string).
- `fitsdkversion.txt` is a plain text file with just the version number.

## Gotchas

- Regeneration overwrites 4 files totaling ~27,000 lines. Always regenerate, never patch.
- Profile.xlsx format changes between SDK versions can break the parser. The Python script may need updates when Garmin changes the Excel structure.
- Since the github `fit-sdk-tools` releases (21.2xx), every cell is text: empty cells are `''` and numbers are strings. `Profile.normalize_rows` converts back to `None`/int/float, only in numeric columns so numeric value names (climbing grades `"1"`, `"2"`) stay strings.
- Some types have numeric value names that collide with values in the bidirectional reverse map; the generator keeps the first case only.
- `fit-sdk-tools` has no C sources; they are in github.com/garmin/fit-c-sdk (`example-sdk/`). The vendored `fit.h`/`fit.m`/`fit_crc`/`fit_convert` are still stamped 21.158: diffed against 21.222 the only real changes were a field count bound and a NULL check in `Fit_GetFieldDef`, both ported by hand (see [Obj-C Bridge](./objc-bridge.md) for the local patches that prevent copying the files).
- The generated Swift files are large enough to slow down Xcode indexing. This is expected.
- Any conversion the generator emits on values read from the file must be non-trapping (`exactly:` with a fallback). The base type comes from the file's definition message, not from Profile.xlsx, so values can be wider than the profile type.
- Component fields (e.g., compressed_speed_distance) require special handling in the generator -- they pack multiple logical fields into one physical field with bit offsets.

## References

- [FitFile](./fit-file.md) -- consumes generated Swift code
- [Obj-C Bridge](./objc-bridge.md) -- consumes generated Obj-C code
- Garmin FIT SDK release notes for Profile.xlsx changes
- Generated files: `Sources/FitFileParser/rzfit_swift_map.swift`, `rzfit_swift_reverse_map.swift`
- Generated files: `Sources/FitFileParserObjc/rzfit_objc_map.h/.m`, `rzfit_objc_reference_mesg.h/.m`
