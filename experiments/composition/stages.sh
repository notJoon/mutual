#!/bin/sh
# Usage: stages.sh file.mt -> "check|run|native" verdicts on one line.
M=${MUTUALC:-$(dirname "$0")/../../zig-out/bin/mutualc}
f=$1; t=$(mktemp -d)
c=$($M check "$f" 2>&1 | grep -o 'error\[[a-z_]*\]' | head -1); c=${c:-OK}
r=$($M run "$f" 2>&1 | tail -1); case "$r" in *error*) r=$(echo "$r" | grep -o 'error\[[a-z_]*\]\|interpreter error: [A-Za-z]*' | head -1);; esac
if $M emit-llvm "$f" --standalone > $t/p.ll 2>$t/e; then
  if clang -O2 -w $t/p.ll -o $t/p 2>/dev/null; then n=$($t/p); else n=clang_fail; fi
else n=$(grep -o 'error\[[a-z_]*\]' $t/p.ll | head -1); fi
rm -rf $t
printf '%-18s check=%-28s run=%-34s native=%s\n' "$(basename $f .mt)" "$c" "$r" "$n"
