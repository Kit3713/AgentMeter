#!/bin/bash
set -eu
cd "$(dirname "$0")"
scratch=$(mktemp -d)
trap 'rm -f "$scratch/check"; rmdir "$scratch"' EXIT
swiftc -I SharedCore/include -D TESTING -swift-version 5 src/{Shared,Query,Impact,Archive,History,ReadLogs,Antigravity}.swift Tests/Tests.swift -o "$scratch/check"
"$scratch/check"
