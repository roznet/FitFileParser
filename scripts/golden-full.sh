#!/usr/bin/env bash
#
# Regenerate the full `fitjson dump` of the files whose golden reference is only a summary
# (SHA-256 + counts, see Tests/FitFileParserSwiftTests/GoldenTests.swift), so a changed
# hash can be diffed.
#
#   scripts/golden-full.sh [--ref <git-ref>] [file.fit ...]
#
# Files default to the samples above the summary threshold (large.fit).
# Without --ref: dumps with the working tree into .build/golden-full/current and checks
#   each hash against the committed summary.
# With --ref:    also builds <git-ref> in a temporary worktree, dumps into
#   .build/golden-full/<ref>, and prints a diff summary of the two dumps. Use any diff tool
#   on the two folders for the details.
#
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
samples="$root/Tests/FitFileParserSwiftTests/samples"
golden="$root/Tests/FitFileParserSwiftTests/golden"
out="$root/.build/golden-full"
ref=""
files=()

while [ $# -gt 0 ]; do
    case "$1" in
        --ref) ref="$2"; shift 2 ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) files+=("$1"); shift ;;
    esac
done

if [ ${#files[@]} -eq 0 ]; then
    for f in "$samples"/*.fit; do
        [ -f "$golden/$(basename "$f").generic.summary.json" ] && files+=("$f")
    done
fi

# build_and_dump <source dir> <output dir>
build_and_dump() {
    local src="$1" dest="$2"
    (cd "$src" && swift build -c release --product fitjson >&2)
    mkdir -p "$dest"
    for f in "${files[@]}"; do
        for mode in fast generic; do
            "$src/.build/release/fitjson" dump "$f" --mode "$mode" > "$dest/$(basename "$f").$mode.jsonl"
        done
    done
}

build_and_dump "$root" "$out/current"

status=0
for f in "${files[@]}"; do
    name="$(basename "$f")"
    for mode in fast generic; do
        dump="$out/current/$name.$mode.jsonl"
        sha="$(shasum -a 256 "$dump" | cut -c1-64)"
        summary="$golden/$name.$mode.summary.json"
        if [ -f "$summary" ] && grep -q "\"$sha\"" "$summary"; then
            echo "same    $name $mode $sha"
        else
            echo "changed $name $mode $sha  ($dump)"
            status=1
        fi
    done
done

if [ -n "$ref" ]; then
    safe="$(echo "$ref" | tr '/' '_')"
    tree="$out/worktree-$safe"
    rm -rf "$tree"
    git -C "$root" worktree add --detach "$tree" "$ref" >&2
    trap 'git -C "$root" worktree remove --force "$tree" >/dev/null 2>&1 || true' EXIT
    build_and_dump "$tree" "$out/$safe"
    for f in "${files[@]}"; do
        name="$(basename "$f")"
        for mode in fast generic; do
            a="$out/$safe/$name.$mode.jsonl"
            b="$out/current/$name.$mode.jsonl"
            n="$(diff "$a" "$b" | grep -c '^>' || true)"
            echo "diff    $name $mode: $n lines differ ($ref vs working tree)"
        done
    done
    echo "full dumps: $out/$safe and $out/current"
fi
exit $status
