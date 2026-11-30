#!/usr/bin/env bash
#
# Compare our decoding with the official Garmin FIT Python SDK, field by field, on every
# sample: fails (exit 1) on any difference beyond the known conventions listed in
# scripts/garmin-crosscheck.py.
#
#   scripts/crosscheck.sh [--fitjson PATH] [file.fit|dir ...] [-- garmin-crosscheck options]
#
# - Default files: Tests/FitFileParserSwiftTests/samples, plus $FITFILEPARSER_PRIVATE_SAMPLES
#   when it is set.
# - Without --fitjson, builds the release fitjson first.
# - Python: $PYTHON, else the repo venv (venv/), else python3. It needs garmin-fit-sdk:
#   python3 -m venv venv && venv/bin/pip install -r python/requirements.txt
#
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
fitjson=""
targets=()
extra=()
while [ $# -gt 0 ]; do
    case "$1" in
        --fitjson) fitjson="$2"; shift 2 ;;
        -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
        --) shift; extra=("$@"); break ;;
        *) targets+=("$1"); shift ;;
    esac
done

python="${PYTHON:-}"
if [ -z "$python" ]; then
    if [ -x "$root/venv/bin/python" ]; then python="$root/venv/bin/python"; else python=python3; fi
fi
if ! "$python" -c "import garmin_fit_sdk" 2>/dev/null; then
    echo "crosscheck: $python has no garmin_fit_sdk; install it with: $python -m pip install -r python/requirements.txt" >&2
    exit 2
fi

if [ -z "$fitjson" ]; then
    (cd "$root" && swift build -c release --product fitjson >&2)
    fitjson="$root/.build/release/fitjson"
fi

if [ ${#targets[@]} -eq 0 ]; then
    targets=("$root/Tests/FitFileParserSwiftTests/samples")
    if [ -n "${FITFILEPARSER_PRIVATE_SAMPLES:-}" ]; then
        targets+=("$FITFILEPARSER_PRIVATE_SAMPLES")
    fi
fi

exec "$python" -I "$root/scripts/garmin-crosscheck.py" --fitjson "$fitjson" ${extra[@]+"${extra[@]}"} "${targets[@]}"
