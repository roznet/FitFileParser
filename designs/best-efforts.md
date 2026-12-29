# Best Efforts

> `BestEfforts`: the best average over each duration, or the shortest time over each distance, of an activity.

## Intent

One calculation for the ConnectStats app and server (roznet/connectstats#186). It lives here because `fitjson` is built here for the server, and this package has no dependencies: the one place both can use.

**The definition isn't here.** It is `designs/best-efforts.md` of connectstats_server, with the reasons for every limit. `BestEfforts.version` is its version. **This is the only calculation**: the server takes its curves from `fitjson` (roznet/connectstats_server#105), and refuses a `fitjson` whose version isn't the one it expects. It started as a port of the server's PHP, which is gone. A new version needs a release here, then the server's `Dockerfile` and `ActivityEfforts::VERSION` together.

## Files

| `Sources/BestEfforts/` | |
|---|---|
| `BestEfforts.swift` | Input and output types, limits, the search for the best window |
| `Timeline.swift` | The timer's time as nodes, what each step adds, and the holes: jumps, vehicles, lifts, wrong heart rate |
| `Records.swift` | The records of a session, its pauses, standing still |
| `Activity+FitFile.swift` | The input from a `FitFile`. The only file that imports anything |

## In `fitjson`

`Sources/FitJSONCore/FitEfforts.swift` writes the curves, in the form the server stores: `fitjson activity --efforts` for a FIT file, `fitjson efforts` for a document of `fitjson activity`. The format is in its header comment and the README.

- **From the file, not from the document**: `--no-records --efforts` gives the curves too.
- **`fitjson efforts` is there for the server's tests**: the shared cases and random activities are columns, not FIT files, and must go through the binary that calculates in production.
- **"Not recorded" is `[]`, "not calculated" is never `[]`**: no `efforts` without the option, `"sessions": null` without records. The server stores the two differently.
- `efforts` is a new key only on request, so `schema` stays 1.
- It costs 45 ms and no memory worth noting on a 12-hour file (430 ms without), because the records are looked up once more. Not worth sharing them with the JSON columns, which are text by then.

## Choices

- **Columns in, not `FitMessage`s**: Strava's streams and the server's test files go through the same door. `Activity(fitFile:)` gives the same columns as `fitjson activity`, for both parsing types.
- **`Sizes` is an argument.** The default is the server's list. The app asks for more, for a smooth graph. Each size is exact and doesn't depend on the others, so a longer list never changes a value.
- `nil` in a column is "not recorded", never 0.
- `Point.value` is rounded to 0.1 like the server's, and `joined` is decided on rounded values: else the two sides would differ on ties.
- An empty curve doesn't say why (no sensor, too short, not for this sport). "The file couldn't be read" is for the caller to know, from `FitFile.decodeStatus`.
- No Foundation in the calculation: it builds wherever Swift does.

- **`developerPower` is its own metric, and never fills in for `power`** (roznet/connectstats_server#109): a foot pod and a watch don't measure the same. Any developer field counts that says it is FIT's power (`developer_power`, whatever its name), or that is called `Power` (`developer_Power`). Only running. `Sizes.power` is for both, so `Sizes` didn't change for the app.

## How it is proved

- `Tests/BestEffortsTests/cases/`: a copy of the 25 files of connectstats_server `setup/efforts_cases/`. **After a new version there: copy them again, change `version`, make the tests pass.**
- Every duration against every window, on random activities.
- When it was written (2026-12-28): the same 506 points as the PHP, to the last digit, on 43 FIT files of this repository and the app's. The output of `fitjson` too, on 44 sessions of such files and 400 random activities (5,629 points).
- The foot pod curve of `running.fit` (a Stryd) against a separate calculation, second by second.
- `GoldenTests` pin `activity-efforts` for every sample, and CI compares the static Linux binaries with them.

## Gotchas

- A start plus a duration can pass the last record by a rounding error when times aren't whole seconds: `point()` limits it. Swift would stop there.
- 12 hours of records with the server's sizes: about 25 ms in release, 30 times that in debug.
