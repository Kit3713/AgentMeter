#!/bin/sh
set -eu
cd "$(dirname "$0")"
scratch=$(mktemp -d /private/tmp/agentmeter-es-check.XXXXXXXX)
trap 'rm -f "$scratch/fixture" "$scratch/observer.o" "$scratch/config-notice"; rmdir "$scratch"' EXIT
# An unlinked object only. No ES client, signature, profile or system probe.
/usr/bin/clang -std=c11 -fblocks -fobjc-arc -mmacosx-version-min=14.0 \
  -Wall -Wextra -Werror -c Observer.m -o "$scratch/observer.o"
/usr/bin/clang -std=c11 -Wall -Wextra -Werror FixtureTests.c -o "$scratch/fixture"
"$scratch/fixture"
/usr/bin/clang -std=c11 -fblocks -Wall -Wextra -Werror ConfigNotice.c -o "$scratch/config-notice"
"$scratch/config-notice"
