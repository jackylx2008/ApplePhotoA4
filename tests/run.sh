#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
xcrun swiftc -typecheck flows/*/*.swift
xcrun swiftc flows/modules/*.swift tests/ExportTests.swift -o "$temporary/tests"
"$temporary/tests"
xcrun swiftc -target "$(uname -m)-apple-macosx14.4" -typecheck flows/recognition/macOS/*.swift
xcrun swiftc flows/modules/*.swift flows/recognition/macOS/Rules.swift \
    flows/recognition/macOS/PageReader.swift flows/recognition/macOS/Excel.swift tests/ReaderTests.swift -o "$temporary/reader"
"$temporary/reader"
