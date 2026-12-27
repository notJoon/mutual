"""One-way migration of the stage A corpus. Run from the repository root."""
from pathlib import Path
import re
import subprocess
import textwrap

# The old corpus uses one-line headers. Balance braces for multiline bodies.
def end_of_block(text, start):
    depth = 0
    for i in range(start, len(text)):
        depth += (text[i] == "{") - (text[i] == "}")
        if depth == 0:
            return i + 1
    return len(text)


def receiver(method, subject):
    param = re.match(r"fn \w+(?:<[^>]+>)?\((\w+):\s*(&mut\s+|&\s*)?" +
                     re.escape(subject) + r"(?=,|\))", method)
    if not param or param[1] == "self":
        return method
    prefix = method[:param.start(1)] + (param[2] or "").rstrip()
    if prefix.endswith("mut"):
        prefix += " "
    # A field (x.x) or a named argument is not a use of the binding.
    return prefix + "self" + re.sub(r"(?<!\.)\b" + param[1] + r"\b(?!\s*:(?!=))",
                                    "self", method[param.end():])


def declarations(text):
    header = r"\b(trait|instance(?:<[^>]+>)?) (\w+)<([^\n{}]+?)> *\{"
    for match in reversed(list(re.finditer(header, text))):
        end = end_of_block(text, match.end() - 1)
        subject, _, rest = match[3].partition(", ")
        body = text[match.end():end]
        if " for " in match[3] or re.search(r"\((?:&(?:mut )?|mut )?self[,)]", body):
            continue
        name = match[1] + " " + match[2] + (f"<{rest}>" if rest else "")
        if match[1] == "trait":
            subject, _, bounds = subject.partition(": ")
            if bounds:
                name += " where Self: " + bounds
            body = re.sub(r"\b" + subject + r"\b", "Self", body)
            subject = "Self"
        else:
            name += " for " + subject
        body = re.sub(r"fn \w+.*?(?=\bfn \w+|\Z)", lambda m: receiver(m[0], subject), body, flags=re.S)
        text = text[:match.start()] + name + " {" + body + text[end:]
    return text


def inherent(text):
    for match in reversed(list(re.finditer(r"^fn (\w+)\(\w+:\s*(?:&mut |&)?([A-Z]\w*)[,)]", text, re.M))):
        name, owner = match.groups()
        if not re.search(r"\." + name + r"\(", text) or not re.search(r"(struct|enum) " + owner + r"\b", text):
            continue
        end = text.find("\n", match.end())
        brace = text.find("{", match.end(), end)
        if brace >= 0:
            end = end_of_block(text, brace)
        item = textwrap.indent(receiver(text[match.start():end], owner), "    ")
        text = text[:match.start()] + f"impl {owner} {{\n{item}\n}}" + text[end:]
    return text


for file in subprocess.check_output(["git", "-c", "core.quotePath=false", "ls-files", "*.mt", "*.zig", "docs/*.md"], text=True).splitlines():
    path = Path(file)
    if not path.exists():
        continue
    old = path.read_text()
    text = declarations(old)
    if path.suffix == ".mt":
        text = inherent(text)
    if text != old:
        path.write_text(text)
