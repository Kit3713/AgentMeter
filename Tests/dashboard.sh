#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
clang -I SharedCore/include -c SharedCore/FleetSetup.c -o "$scratch/setup.o"
clang -I SharedCore/include -c SharedCore/PhoneServer.c -o "$scratch/phone.o"
clang -I SharedCore/include -c SharedCore/GPU.c -o "$scratch/gpu.o"
clang -I SharedCore/include -c SharedCore/Tasks.c -o "$scratch/tasks.o"
swiftc -I SharedCore/include "$scratch/setup.o" "$scratch/phone.o" "$scratch/tasks.o" "$scratch/gpu.o" -framework IOKit -swift-version 5 \
  src/{Shared,Query,Impact,Archive,Drive,MacProbe,Machines,FleetPeer,Aggregator,PhoneFeed,PhoneView,Tokens,Views,LocalView,DirectFleet,History,ReadLogs,Antigravity,Collector,Setup,Brand,Dashboard,ProviderView,DesktopPanel}.swift \
  Tests/DashboardTests.swift -o "$scratch/check"
mkdir "$scratch/home"
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" "$scratch/check" "$scratch/home"
