#!/usr/bin/env bash
# Builds the paper's prototype type checker (see CITATION.md) and prints its path.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=$(cd "$here/../.." && pwd)/target/rankn-oracle

mkdir -p "$out/build"
ghc -O -i"$here/src" -outputdir "$out/build" "$here/src/Main.lhs" -o "$out/oracle" >&2
printf '%s\n' "$out/oracle"
