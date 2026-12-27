#!/usr/bin/env python3
"""Convert the repository's old Mutual declarations. Run from the repository root."""
from collections import Counter
from pathlib import Path
import re

# The corpus uses leading pipes for continuation lines, including the VM fixtures.
HEADER = re.compile(r"\btype ([A-Z]\w*(?:<[^\n`]*?>)?) *(\(|= *(?=[A-Z]|\n +\|))")
VARIANTS = re.compile(r"[^\n`\"]*(?:\n +\|[^\n`\"]*)*")


def convert(source, counts):
    out = []
    end = 0
    for m in HEADER.finditer(source):
        name, opener = m.groups()
        out.append(source[end:m.start()])
        if opener == "(":
            kind = "struct"
            depth = 1
            for i in range(m.end(), len(source)):
                depth += (source[i] == "(") - (source[i] == ")")
                if not depth:
                    break
            else:
                raise ValueError(f"unclosed fields for {name}")
            body = source[m.end():i]
            end = i + 1
        else:
            kind = "enum"
            variants = VARIANTS.match(source, m.end())
            end = variants.end()
            body = re.sub(r"^( +)\| ", r"\1", variants.group(), flags=re.M)
            body = body.replace(r" \| ", ", ").replace(" | ", ", ")
            if body.startswith("\n"):
                body += "\n"
            # These single-variant enums used the same name twice. Keep call sites.
            if name in ("P", "W") and body.startswith(name + "("):
                name += "Enum"
            elif name == body == "Bar":
                body = "BarValue"
            elif name == "Pair<a, b>" and body == "Pair(a, b)":
                body = "MkPair(a, b)"
        if body and "\n" not in body:
            body = " " + body.strip() + " "
        out.append(f"{kind} {name} {{{body}}}")
        counts[kind] += 1
    return "".join(out) + source[end:]


if __name__ == "__main__":
    assert convert("type T()\ntype E = A(u32) | B", Counter()) == "struct T {}\nenum E { A(u32), B }"
    for area, pattern in [
        ("tests", "**/*.mt"), ("examples", "**/*.mt"), ("experiments", "**/*.mt"),
        ("src/testdata", "**/*.mt"), ("src", "*.zig"), ("packages", "*/src/*.zig"),
        ("docs", "**/*.md"),
    ]:
        counts = Counter()
        for path in Path(area).glob(pattern):
            source = path.read_text()
            updated = convert(source, counts)
            if updated != source:
                assert convert(updated, Counter()) == updated, path
                path.write_text(updated)
        print(area, dict(counts))
