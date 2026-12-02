#!/usr/bin/env bash
#
# Build and test the package on Linux in Docker, with the golden tests.
#
#   scripts/linux-test.sh [--platform linux/amd64] [--image swift:6.4] [-- <command>]
#
# - The source is copied into the container (the macOS .build and venv are left out), and
#   the Linux build folder is kept in a Docker volume so later runs are incremental.
# - $FITFILEPARSER_PRIVATE_SAMPLES, when set, is mounted read-only so the private golden
#   tests run too. Nothing is written back to it.
# - Default command: swift test. After `--`, any other command runs in /work instead.
#   Example: scripts/linux-test.sh -- swift build -c release --product fitjson
#
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
platform=""
image="swift:6.4"
cmd=(swift test)

while [ $# -gt 0 ]; do
    case "$1" in
        --platform) platform="$2"; shift 2 ;;
        --image) image="$2"; shift 2 ;;
        --) shift; cmd=("$@"); break ;;
        -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
        *) echo "unknown argument $1" >&2; exit 2 ;;
    esac
done

arch="${platform#linux/}"
volume="fitfileparser-linux-build-${arch:-native}"
args=(--rm -v "$root":/src:ro -v "$volume":/work/.build)
if [ -n "$platform" ]; then
    args+=(--platform "$platform")
fi
if [ -n "${FITFILEPARSER_PRIVATE_SAMPLES:-}" ]; then
    args+=(-v "$FITFILEPARSER_PRIVATE_SAMPLES":/private-samples:ro -e FITFILEPARSER_PRIVATE_SAMPLES=/private-samples)
fi

docker run "${args[@]}" "$image" bash -c '
    set -e
    mkdir -p /work
    cd /src && tar --exclude=./.build --exclude=./venv --exclude=./.git -cf - . | tar -C /work -xf -
    cd /work
    "$@"
' bash "${cmd[@]}"
