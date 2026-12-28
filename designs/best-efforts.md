# Best Efforts

> `BestEfforts`: the best average over each duration, or the shortest time over each distance, of an activity.

## Intent

One calculation for the ConnectStats app and server (roznet/connectstats#186). It lives here because `fitjson` is built here for the server, and this package has no dependencies: the one place both can use.

**The definition isn't here.** It is `designs/best-efforts.md` of connectstats_server, with the reasons for every limit. This is a port of its `api/lib/ActivityEfforts.php`, with the parts of `ActivityMetrics.php` it needs, and `BestEfforts.version` is its `VERSION`. Never change a rule on one side only.

## Files

| `Sources/BestEfforts/` | |
|---|---|
| `BestEfforts.swift` | Input and output types, limits, the search for the best window |
| `Timeline.swift` | The timer's time as nodes, what each step adds, and the holes: jumps, vehicles, lifts, wrong heart rate |
| `Records.swift` | The records of a session, its pauses, standing still |
| `Activity+FitFile.swift` | The input from a `FitFile`. The only file that imports anything |

## Choices

- **Columns in, not `FitMessage`s**: Strava's streams and the server's test files go through the same door. `Activity(fitFile:)` gives the same columns as `fitjson activity`, for both parsing types.
- **`Sizes` is an argument.** The default is the server's list. The app asks for more, for a smooth graph. Each size is exact and doesn't depend on the others, so a longer list never changes a value.
- `nil` in a column is "not recorded", never 0.
- `Point.value` is rounded to 0.1 like the server's, and `joined` is decided on rounded values: else the two sides would differ on ties.
- An empty curve doesn't say why (no sensor, too short, not for this sport). "The file couldn't be read" is for the caller to know, from `FitFile.decodeStatus`.
- No Foundation in the calculation: it builds wherever Swift does.

## How it is proved

- `Tests/BestEffortsTests/cases/`: a copy of the 22 files of connectstats_server `setup/efforts_cases/`. **After a new version there: copy them again, change `version`, make the tests pass.**
- Every duration against every window, on random activities.
- When it was written (2026-12-28): the same 506 points as the PHP, to the last digit, on 43 FIT files of this repository and the app's.

## Gotchas

- A start plus a duration can pass the last record by a rounding error when times aren't whole seconds: `point()` limits it. PHP only warns there, Swift would stop.
- 12 hours of records with the server's sizes: about 25 ms in release, 30 times that in debug.
