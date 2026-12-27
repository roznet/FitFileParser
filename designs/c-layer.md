# C Layer

> Plain C layer (`FitFileParserC`) on top of the Garmin FIT SDK: binary decoding, generic field interpretation, generated profile tables. Builds on Apple platforms and Linux.

## Intent

The Garmin FIT SDK is C. Rather than rewriting the decoder in Swift, the package keeps it in C and calls it from Swift. Until the Linux port (branch `linux-port`, see [Linux Port](./linux-port.md)) this layer was Objective-C (`FitFileParserObjc`). It is now plain C, so it needs no Foundation and builds anywhere Swift does. The parts that only built dictionaries and strings moved to Swift.

## Architecture

```
Binary FIT bytes
    |
    v
fit_convert.c (C) -- state machine: header -> definitions -> data records -> CRC
    |                 fills FIT_CONVERT_STATE: message buffer + developer data buffer
    |
    +--> .fast:    rzfit_swift_build_mesg (generated Swift) reads the message buffer as the
    |              generated C struct (rzfit_c_reference_mesg.h)
    |
    +--> .generic: fit_interpret.c (C) -- every field into doubles / strings / dates, using
    |              rzfit_c_field_info.c (generated C: scale, offset, type, unit, flags)
    |              FitInterpretMesg.swift owns the C state, builds the FitMessage
    |
    +--> FitDevDataParser.swift -- developer field definitions, units and values
    |
    v
Swift FitFile.init(data:parsingType:)
```

**Key files** (`Sources/FitFileParserC` unless noted):
- `fit_convert.c/.h`, `fit.c/.h`, `fit_crc.c/.h`, `include/fit_config.h`: Garmin SDK, with local patches
- `fit_interpret.c/.h`: generic interpreter (`FIT_INTERP_STATE`, `fit_interp_message`)
- `rzfit_c_field_info.c` (generated), `rzfit_c_field_info.h` (hand-written): field info tables
- `rzfit_c_reference_mesg.c/.h` (generated): message structs and reference definitions for `.fast`
- `Sources/FitFileParser/FitInterpretMesg.swift`: Swift owner of the interpreter state, `build_fit_message()`
- `Sources/FitFileParser/FitDevDataParser.swift`: developer fields (public class, since `FitFile.devDataParser` exposes it)

## Key Choices

- **C state machine (`fit_convert`):** directly from the Garmin SDK. It processes bytes one at a time, tracks message definitions and validates the CRC. It returns `FIT_CONVERT_MESSAGE_AVAILABLE` when a complete message is ready.
- **Interpreter in C, dictionaries in Swift.** `fit_interpret.c` runs for every field of every message in `.generic`, so it stays C. Its dynamic strings (strings from the file, numeric arrays joined as `"a|b|c"`) go in one growable byte buffer with an offset and length per string, and Swift decodes them. `FitDevDataParser` is bookkeeping, so it is Swift. Dropping the Objective-C made parsing faster, up to twice as fast on large files (no `NSString` or `NSDictionary` per message).
- **`FIT_INTERP_FIELD` structure:** parsed values in typed arrays (double, string, date values and their field numbers), matching the Swift `FitMessage` storage.
- **One C target in SPM:** `FitFileParserC` is a separate target, so SwiftPM compiles C and Swift independently. Headers Swift needs are symlinked in `include/`.
- **Portable formatting:** array elements are printed by `fit_interp_format_double` (the fewest of 15/16/17 significant digits that read back exactly), so the output is identical on macOS and Linux.

## Patterns

- Garmin SDK files (`fit.h`, `fit_crc.h`, `fit_convert.h`) are kept close to upstream (C SDK now at github.com/garmin/fit-c-sdk, `example-sdk/`), but `fit_convert` and `fit.c` carry local patches.
- Generated files (`rzfit_c_field_info.c`, `rzfit_c_reference_mesg.c/.h`) carry a header comment marking them as generated. Never hand-edit them.
- `fit_config.h` controls SDK compilation options (e.g., enabling developer data support).
- No Foundation, `@import` or Objective-C in this target. The generated Swift files import Foundation themselves.

## Gotchas

- The `fit_convert` state machine is **stateful and single-use**. The `FIT_CONVERT_STATE` struct accumulates definitions as the file is parsed. It cannot seek or restart.
- Developer field units come from the FIT file itself (in `field_description` messages), not from Profile.xlsx.
- `FIT_MESG_NUM` and other C types and macros are imported into Swift, but they originate in `fit.h` and `rzfit_c_reference_mesg.h`. `FitMessageType` is a typealias of `FIT_MESG_NUM`.
- CRC validation happens during parsing. An invalid CRC throws nothing: the messages are kept and `FitFile.decodeStatus` is `.error`.
- **Bounds come from the file, not the profile.**
  - A definition can declare up to 255 fields of up to 255 bytes.
  - `fit_convert` keeps a `FIT_MAX_FIELD_COUNT` (255) field table per local message and skips fields once it is full.
  - In generic (`raw_mesg`) mode it skips any field whose data would go past the `FIT_MESG_SIZE` (65535) message buffer. No message is that large; the check is a safety net.
  - A field size may not be a multiple of its type's size (damaged files). `.generic` reads whole elements only, and starts each field at its declared offset (`offset_local`), so an odd size neither reads past its field nor shifts the next ones. Count elements, not bytes: sizes 253 to 255 rounded up to 256 wrapped an 8-bit byte counter, and it never ended (up to 2.1.1).
  - `FIT_INTERP_MAX_FIELD` must stay larger than `FIT_MAX_FIELD_COUNT`, because the interpreter writes at `*_count` before checking it.
  - `testOversizedDefinitionsDoNotOverflow` and `DamagedFilesTests` cover this; run them with `swift test --sanitize=address` after touching `fit_convert.c` or `fit_interpret.c`.
- Generated `rzfit_c_reference_mesg.c` has `_Static_assert`s that every message struct fits in `FIT_MESG_SIZE` (session is 248 bytes at 21.222). A profile update that breaks this fails the build; raise `FIT_MESG_SIZE` then.
- From Swift, read interpreter results through `FitInterpretMesg.fieldsPointer()`. Copying `FIT_INTERP_FIELD` (~7 KB) per message is slow.
- `fit_convert.c` carries local patches (`raw_mesg` generic mode, dev data buffer) on top of Garmin's file, so SDK updates must be merged by hand, not copied.
- **Developer fields are decoded by definition** (`a8bd834`):
  - `fit_convert` keeps each local message's developer field definitions (`dev_field_defs`, local patch), and `FitDevDataParser` matches them to `field_description`s by (developer data index, field number), as the Garmin SDKs do.
  - In `.generic`, `field_description` is rebuilt with `fit_interp_to_reference`, because raw mode keeps fields in file order.
  - `devfields_synthetic.fit` (`scripts/make-devfields-sample.py`) pins this.
- **Invalid floats are compared as bits** (all bits set). The value is a NaN, so `!=` never filtered it.
- **`.generic` agrees with the Garmin SDK.** `scripts/crosscheck.sh` (CI job `crosscheck`) compares every field of every sample with the Garmin FIT Python SDK, and fails on any difference beyond named conventions. The fixes and conventions are listed in [Linux Port](./linux-port.md) ("Review against the Garmin SDK"). In the interpreter this means:
  - `FIT_MESG_SIZE` is 65535: raw messages are kept whole.
  - Invalid values follow the FIT spec: z types at 0, and `byte` is unsigned and invalid only if all 0xFF.
  - Empty strings are dropped.
  - Scale and offset are applied once the message is read, so sub-fields whose reference comes later get the right scale.
  - Arrays: numeric and enum arrays are joined `a|b|c`, with an empty slot for an invalid element. `string_is_array` is 1 for enum arrays (named in Swift) and 2 for numeric arrays; `FitMessage.isArray(key:)` exposes both, so a string from the file is never taken for an array.
  - Masked and offset types also give `<field>_value` / `<field>_unit`, as `.fast` does (`rzfit_swift_value_for_type`).

## References

- [FitFile](./fit-file.md): Swift layer that calls into this layer
- [Code Generation](./code-generation.md): generates `rzfit_c_*` and the Swift maps
- [Linux Port](./linux-port.md): why this layer is C, golden tests, benchmarks
- Garmin FIT SDK documentation for binary format details
