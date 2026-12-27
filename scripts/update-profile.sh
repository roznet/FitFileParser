#!/usr/bin/env bash
#
# Update the FIT profile to the latest release of github.com/garmin/fit-sdk-tools:
# Profile.xlsx, python/fitsdkversion.txt and the generated code, then run the tests.
#
#   scripts/update-profile.sh [--check] [--sdk-version 21.223.0]
#
# - --check: only show the versions and what changed in the profile, change nothing.
# - Nothing is committed.
# - Python: $PYTHON, else venv/ of this checkout or of another worktree, else python3. It
#   needs openpyxl: python3 -m venv venv && venv/bin/pip install openpyxl
#
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
check=""
args=(--github)
while [ $# -gt 0 ]; do
    case "$1" in
        --check) check=1; args+=(--check); shift ;;
        --sdk-version) [ $# -ge 2 ] || { echo "missing version" >&2; exit 2; }; args+=(--sdk-version "$2"); shift 2 ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) echo "unknown argument $1" >&2; exit 2 ;;
    esac
done

python="${PYTHON:-}"
if [ -z "$python" ]; then
    python=python3
    while read -r tree; do
        if [ -x "$tree/venv/bin/python" ]; then python="$tree/venv/bin/python"; break; fi
    done < <(echo "$root"; git worktree list --porcelain | sed -n 's/^worktree //p')
fi
if ! "$python" -c "import openpyxl" 2>/dev/null; then
    echo "$python has no openpyxl; run: python3 -m venv venv && venv/bin/pip install openpyxl" >&2
    exit 2
fi

files=(python/Profile.xlsx python/fitsdkversion.txt Sources/FitFileParser/rzfit_swift_map.swift
       Sources/FitFileParser/rzfit_swift_reverse_map.swift Sources/FitFileParserC/rzfit_c_field_info.c
       Sources/FitFileParserC/rzfit_c_reference_mesg.c Sources/FitFileParserC/rzfit_c_reference_mesg.h)
if [ -z "$check" ] && [ -n "$(git status --porcelain -- "${files[@]}")" ]; then
    echo "the profile or the generated files have uncommitted changes, commit or restore them first:" >&2
    git status --short -- "${files[@]}" >&2
    exit 1
fi

"$python" python/fitsdkupdate.py "${args[@]}"
if [ -n "$check" ] || [ -z "$(git status --porcelain -- "${files[@]}")" ]; then
    exit 0
fi

git --no-pager diff --stat -- "${files[@]}"
echo "Running the tests. A golden difference means decoded values changed: see designs/code-generation.md"
swift test --parallel
