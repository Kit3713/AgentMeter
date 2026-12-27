#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
flags=(-std=c11 -pthread -ISharedCore/include -Wall -Wextra -Werror)
"${CC:-cc}" "${flags[@]}" -c SharedCore/FleetRuntime.c -o "$scratch/transport.o"
nm -u "$scratch/transport.o" > "$scratch/imports"
if grep -Eq '[[:space:]]_?curl_' "$scratch/imports"; then
    echo "Fleet runtime imports libcurl at startup" >&2
    exit 1
fi
"${CC:-cc}" "${flags[@]}" Tests/FleetRuntimeHTTP.c -o "$scratch/mock"
for scenario in ok missing symbol unsafe init-error; do
    "$scratch/mock" "$scenario"
done
echo "PASS offline Fleet transport, bounded bodies, no redirects, optional libcurl"
