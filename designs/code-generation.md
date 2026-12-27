# Code Generation

> Python tooling that generates Swift and C code from the Garmin FIT SDK Profile.xlsx.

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
    +--> rzfit_c_field_info.c          (~3,000 lines)  -- C field info (scale, offset, type, unit) for .generic
    +--> rzfit_c_reference_mesg.c/.h   -- C message structs and reference definitions for .fast
```

**Key files:**
- `python/fitsdkparser.py` (~81KB) -- main generation script
- `python/Profile.xlsx` -- Garmin SDK input
- `python/fitsdkversion.txt` -- tracks current SDK version
- `python/fitsdkupdate.py` -- updates Profile.xlsx and the version, from the latest `garmin/fit-sdk-tools` release (`--github`, which also regenerates and lists the changes), a clone of it, or a full SDK zip
- `scripts/update-profile.sh` -- the usual way to run it; `.claude/skills/update-fit-profile` wraps it

## Usage Examples

```bash
# Update to the latest SDK version: Garmin publishes Profile.xlsx on github
scripts/update-profile.sh --check   # only show what would change
scripts/update-profile.sh           # update, regenerate, run the tests

# Regenerate only (needs openpyxl), after a change to the generator
cd python && python fitsdkparser.py generate Profile.xlsx
```

## Key Choices

- **Excel as source of truth:** Profile.xlsx is the Garmin-maintained definition of all FIT message types. Using it directly means we don't maintain a parallel schema.
- **Swift for names, C for decoding:** the Swift files handle field names, enum strings and units. The C files hold only what the C decoder needs: field info for the generic interpreter, and the structs and reference definitions for `.fast`. Until the Linux port the C side was Objective-C and also emitted `NSString` name tables; nothing used them once `FitDevDataParser` moved to Swift, so they are gone. The C output must stay plain C (no Foundation), because it also builds on Linux.
- **Sub-fields have their own scale and offset.** `swift_expr_formula(ctx, scaled_as=sub_field)` uses them in `.fast`: `duration_time` is `duration_value / 1000`. Before, the main field's were used.
- **`rzfit_swift_value_for_type`** (generated) gives the value part of masked and offset types, so `.generic` gives the same `<field>_value` / `<field>_unit` as `.fast`.
- **Scale and offset in the C field info are `double`s**, and the rule for emitting them matches the `.fast` Swift formula: any single scale, fractional ones included. Before, `FIT_SINT16` truncated 65536 (`training_load_peak`) or 1000000 (`precise_target_speed`), and fractional scales (power phase 0.7111111, pitch 10430.38) were dropped, so `.generic` gave raw or wrong values for them.
- **Switch-based dispatch:** Generated code uses large switch statements rather than dictionaries for performance on mobile devices.
- **Never trap on file data:** `rzfit_swift_string_for_type` receives every enum/typed value as `FIT_UINT32` and narrows it to the field's own type with `FIT_X(exactly: val)`. A value that does not fit (vendor enum, corrupt byte, or a file whose definition message declares a wider base type than the profile) falls through to the default `"fit_type_<type>_<val>"`. Plain `FIT_X(val)` would trap and kill the host app; `truncatingIfNeeded:` would return a plausible but wrong name (see PR #15 and its follow-up).
- **Special field types handled:** The generator knows about component fields (multi-value packed into one), masked fields (bitwise extraction), offset fields (value + offset), and reference fields (conditional interpretation).

- **Updates are run by hand, not by a scheduled action** (2026-12-27): pull requests nobody asked for would pile up unnoticed. Garmin made 14 releases in 2026. Most add a few names, some are large (21.217.0 changed about 3,000 generated lines), and skipping versions is fine, since each `Profile.xlsx` is complete.

## Patterns

- All generated files have a header comment: do not edit manually.
- Field names in generated code match Profile.xlsx exactly (snake_case).
- The generator creates both forward maps (type -> field names) and reverse maps (field value -> human string, field -> unit string).
- `fitsdkversion.txt` is a plain text file with just the version number.

## Gotchas

- Regeneration overwrites 5 files. Always regenerate, never patch. `swift test` then runs the golden tests ([Linux Port](./linux-port.md)): a profile update shows up as a golden diff, regenerated on purpose with `FITFILEPARSER_UPDATE_GOLDEN=1`.
- The generator needs `openpyxl`: `python3 -m venv venv && venv/bin/pip install openpyxl` at the repo root (`venv/` is ignored).
- Profile.xlsx format changes between SDK versions can break the parser. The Python script may need updates when Garmin changes the Excel structure.
- Since the github `fit-sdk-tools` releases (21.2xx), every cell is text: empty cells are `''` and numbers are strings. `Profile.normalize_rows` converts back to `None`/int/float, only in numeric columns so numeric value names (climbing grades `"1"`, `"2"`) stay strings.
- Some types have numeric value names that collide with values in the bidirectional reverse map; the generator keeps the first case only.
- `fit-sdk-tools` has no C sources; they are in github.com/garmin/fit-c-sdk (`example-sdk/`). The vendored `fit.h`/`fit.c`/`fit_crc`/`fit_convert` are still stamped 21.158: diffed against 21.222 the only real changes were a field count bound and a NULL check in `Fit_GetFieldDef`, both ported by hand (see [C Layer](./c-layer.md) for the local patches that prevent copying the files).
- The generated Swift files are large enough to slow down Xcode indexing. This is expected.
- Any conversion the generator emits on values read from the file must be non-trapping (`exactly:` with a fallback). The base type comes from the file's definition message, not from Profile.xlsx, so values can be wider than the profile type.
- Component fields (e.g., compressed_speed_distance) require special handling in the generator -- they pack multiple logical fields into one physical field with bit offsets.

## References

- [FitFile](./fit-file.md) -- consumes generated Swift code
- [C Layer](./c-layer.md) -- consumes generated C code
- Garmin FIT SDK release notes for Profile.xlsx changes
- Generated files: `Sources/FitFileParser/rzfit_swift_map.swift`, `rzfit_swift_reverse_map.swift`
- Generated files: `Sources/FitFileParserC/rzfit_c_field_info.c`, `rzfit_c_reference_mesg.c/.h`
