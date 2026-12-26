#!/bin/sh
# Usage: try.sh <pair-id> <file.mt>
# Runs the static checker and the dynamic oracle, logs the attempt under log/<pair-id>/,
# and prints PASS when the checker accepts and the run prints the `-- expect: N` value.
D=$(cd "$(dirname "$0")" && pwd); M=$D/../../zig-out/bin/mutualc
id=$1; f=$2; mkdir -p "$D/log/$id"
n=$(ls "$D/log/$id" | grep -c '\.mt$'); n=$((n + 1))
cp "$f" "$D/log/$id/$n.mt"
out=$($M oracle "$f" 2>&1); echo "$out" > "$D/log/$id/$n.out"
echo "$out"
want=$(grep -o -- '-- expect: [0-9a-z]*' "$f" | head -1 | cut -d' ' -f3)
got=$(echo "$out" | sed -n 's/^run: //p')
if echo "$out" | grep -q '^check: OK$' && [ -n "$want" ] && [ "$got" = "$want" ]; then echo PASS; else echo "FAIL (want ${want:-<missing -- expect>}, attempt $n)"; fi
