#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
xcrun swiftc -typecheck flows/*/*.swift
xcrun swiftc flows/modules/*.swift tests/ExportTests.swift -o "$temporary/tests"
"$temporary/tests"
