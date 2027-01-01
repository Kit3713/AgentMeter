#!/bin/bash
set -eu
cd "$(dirname "$0")"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
source Packaging/engine.sh
compile_engine_support "$scratch"
swiftc -I SharedCore/include "${engine_objects[@]}" -framework IOKit -framework Security -D TESTING -swift-version 5 \
  "${engine_sources[@]}" Tests/Tests.swift -o "$scratch/check"
"$scratch/check"
