---
name: update-fit-profile
description: Check whether Garmin released a newer FIT SDK profile (Profile.xlsx on github.com/garmin/fit-sdk-tools) and update this package to it. Use for "/update-fit-profile", "is there a new FIT SDK", "are we behind Garmin", "update the profile".
---

# Update the FIT profile

`scripts/update-profile.sh` does the work; this skill adds the review and the pull request.
Background: `designs/code-generation.md`.

1. **Check**: `git fetch`, then `scripts/update-profile.sh --check`. It prints the current and
   latest version, and every type value, message and field added, removed or changed.
   - "Up to date": say so and stop.
   - No `openpyxl`: it prints the command. Ask before creating the venv.
   - If the user only asked whether there is an update, summarise it, ask if they want it, and stop.
2. **Branch** from an up to date `origin/main`: `profile-<version>`. Look for an open pull request
   for an earlier profile first (`gh pr list`): update that one rather than adding another.
3. **Update**: `export FITFILEPARSER_PRIVATE_SAMPLES` if the private samples folder is known, then
   `scripts/update-profile.sh`. It regenerates the code and runs all the tests.
4. **Review**. Names added are routine. Look closely at anything **removed or changed**: a renamed
   field or enum value changes the keys and names that ConnectStats and connectstats_server read.
5. **Golden differences** mean decoded values changed. Show them to the user and explain each from
   the profile changes. Only once they agree, regenerate with
   `FITFILEPARSER_UPDATE_GOLDEN=1 swift test --filter GoldenTests`. Never do it just to make the
   tests pass. Describe private samples in general terms only, in the pull request too.
6. **Generator failure**: Garmin changed the spreadsheet. Fix `python/fitsdkparser.py`; never edit
   the generated files.
7. **Commit, push and open the pull request**, with the versions, a short list of what was added,
   and everything removed or changed. Don't merge, tag or release: that is the user's decision.
