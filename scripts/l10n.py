#!/usr/bin/env python3
"""Keeps the UI translations in sync with the Chinese source strings.

The Chinese literals in Sources/ double as lookup keys (the source language is
zh-Hans), so a translation table only has to list the English for each of them.

    scripts/l10n.py extract     list every user-facing Chinese literal with its lookup key
    scripts/l10n.py sync        regenerate zh-Hans.lproj from en.lproj (identity mapping)
    scripts/l10n.py check       fail if a literal has no English, is not passed to
                                Localized.text, the tables diverge, or a translation's
                                format specifiers don't match its key
    scripts/l10n.py keys [core] the keys in use as a JSON array (the test suite compares
                                them with what its English exercise produced)
"""
import argparse
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE_DIRS = [os.path.join(ROOT, "Sources")]
EN_TABLE = os.path.join(ROOT, "Sources/App/Resources/en.lproj/Localizable.strings")
ZH_TABLE = os.path.join(ROOT, "Sources/App/Resources/zh-Hans.lproj/Localizable.strings")

CJK = re.compile(r"[\u3400-\u9fff\u3000-\u303f\uff00-\uffef]")
SPECIFIER = re.compile(r"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|L)?[@diufFeEgGxXoscpaA]")
LOCALIZED_CALL = re.compile(r"Localized\.text\(\s*$")
# The `--help` text is chosen by language in code rather than looked up by key.
HELP_TEXT = re.compile(r"\busageChinese\s*=\s*$")


def is_cjk(text):
    """True for literals shown to users: Chinese characters or full-width punctuation."""
    return bool(CJK.search(text))


def read_literal(source, i, line, closing):
    """Reads a literal's body starting just after its opening quotes.

    Returns (text, ranges of the `\\(...)` interpolations as (first index inside, index after
    the closing parenthesis, line there), index after the literal, line there, closed).
    """
    parts, expressions = [], []
    n = len(source)
    while i < n:
        if closing == '"""' and source.startswith(closing, i):
            return "".join(parts), expressions, i + 3, line, True
        c = source[i]
        if closing == '"' and c == '"':
            return "".join(parts), expressions, i + 1, line, True
        if closing == '"' and c == "\n":
            break  # unterminated: a `"` inside a comment or character literal
        if c == "\\" and i + 1 < n:
            nxt = source[i + 1]
            if nxt == "(":
                inner, i, line = skip_expression(source, i + 1, line)
                expressions.append(inner)
                parts.append(specifier_for(inner))
                continue
            simple = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "0": "\0"}
            if nxt in simple:
                parts.append(simple[nxt])
                i += 2
                continue
            if nxt == "u":
                close = source.find("}", i)
                digits = source[i + 3:close]
                parts.append(chr(int(digits, 16)) if digits else "")
                i = close + 1
                continue
            parts.append(nxt)
            i += 2
            continue
        if c == "\n":
            line += 1
        parts.append(c)
        i += 1
    return "".join(parts), expressions, i, line, False


def scan(source, begin=0, end=None, line=1):
    """Yields (line, key, interpolations, offset of the opening quote) for every string
    literal in source[begin:end], multi-line ones included.

    `key` is what Foundation looks up: the literal with each `\\(...)` replaced by its
    format specifier. A literal inside an interpolation, e.g. `\\(name ?? "未命名")`, is
    reported too, with its own line and offset in the full source. The `--help` text is
    left out: it is the one sentence that is worded per language in code.
    """
    n = len(source) if end is None else end
    i = begin
    while i < n:
        if source[i] == "\n":
            line += 1
            i += 1
        elif source.startswith("//", i):
            end_of_line = source.find("\n", i)
            i = n if end_of_line < 0 else end_of_line
        elif source.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if source.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif source.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    line += source[i] == "\n"
                    i += 1
        elif source[i] == '"' or source.startswith('"""', i):
            closing = '"""' if source.startswith('"""', i) else '"'
            start = i
            key, expressions, i, line, closed = read_literal(source, i + len(closing), line, closing)
            if closed and not (closing == '"""' and HELP_TEXT.search(source[max(0, start - 100):start])):
                yield line, key, expressions, start
                for inner_begin, inner_end, inner_line in expressions:
                    yield from scan(source, inner_begin, inner_end, inner_line)
        else:
            i += 1


def skip_expression(source, i, line):
    """Skips `(`…`)` starting at the parenthesis.

    Returns ((first index inside, index after the closing parenthesis, line there),
    index after the closing parenthesis, line after it).
    """
    depth, start, first_line = 0, i, line
    while i < len(source):
        c = source[i]
        if c == "\n":
            line += 1
            i += 1
        elif c == '"':
            # A nested literal: skip it wholesale, interpolation included.
            i += 1
            while i < len(source) and source[i] != '"':
                i += 2 if source[i] == "\\" else 1
            i += 1
        elif c == "(":
            depth, i = depth + 1, i + 1
        elif c == ")":
            depth, i = depth - 1, i + 1
            if depth == 0:
                return (start + 1, i - 1, first_line), i, line
        else:
            i += 1
    return (start + 1, len(source), first_line), i, line


def specifier_for(expression):
    """LocalisedText turns every interpolation into `%@`; the type only matters for
    `String(format:)` call sites, whose literals already spell their specifiers out."""
    return "%@"


def passed_to_localized(source, start):
    """True when the literal opening at `start` is the argument of `Localized.text(`."""
    before = source[max(0, start - 60):start]
    return LOCALIZED_CALL.search(before) is not None


def collect():
    """(file, line, key, source line, passed to Localized.text) for every literal that contains Chinese."""
    found = []
    for base, _, files in sorted(os.walk(SOURCE_DIRS[0])):
        for name in sorted(files):
            if not name.endswith(".swift"):
                continue
            path = os.path.join(base, name)
            with open(path, encoding="utf-8") as handle:
                source = handle.read()
            lines = source.split("\n")
            for line, key, _, start in scan(source):
                if not is_cjk(key):
                    continue
                text = lines[line - 1].strip() if line <= len(lines) else ""
                found.append((os.path.relpath(path, ROOT), line, key, text, passed_to_localized(source, start)))
    return found


def parse_strings(path):
    """Parses a .strings file into an ordered {key: value} dict."""
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    entries = {}
    pos = 0
    pattern = re.compile(r'\s*(?:(/\*.*?\*/)|(?://[^\n]*)|("((?:[^"\\]|\\.)*)")\s*=\s*"((?:[^"\\]|\\.)*)"\s*;)', re.S)
    while pos < len(text):
        match = pattern.match(text, pos)
        if not match:
            if text[pos].strip() == "":
                break
            raise SystemExit(f"{path}: cannot parse near: {text[pos:pos + 60]!r}")
        pos = match.end()
        if match.group(2) is None:
            continue
        key = unescape(match.group(3))
        value = unescape(match.group(4))
        if key in entries:
            raise SystemExit(f"{path}: duplicate key {key!r}")
        entries[key] = value
    return entries


ESCAPES = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}


def unescape(text):
    """Turns the escapes of a .strings literal into characters."""
    out, i = [], 0
    while i < len(text):
        if text[i] == "\\" and i + 1 < len(text):
            if text[i + 1] == "U" and i + 5 < len(text):
                out.append(chr(int(text[i + 2:i + 6], 16)))
                i += 6
                continue
            out.append(ESCAPES.get(text[i + 1], text[i + 1]))
            i += 2
            continue
        out.append(text[i])
        i += 1
    return "".join(out)


def quote(text):
    out = text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t").replace("\r", "\\r")
    return '"' + out + '"'


def specifiers(text):
    """Format specifiers in a strings-table key or value, positional indices removed."""
    return [re.sub(r"^\d+\$", "", item) for item in SPECIFIER.findall(text.replace("%%", ""))]


def command_extract(args):
    for path, line, key, source, wrapped in collect():
        mark = "" if wrapped else "NOT LOCALIZED  "
        print(f"{path}:{line}\t{mark}{key!r}\t{source[:110]}")
    return 0


def command_sync(args):
    entries = parse_strings(EN_TABLE)
    os.makedirs(os.path.dirname(ZH_TABLE), exist_ok=True)
    with open(ZH_TABLE, "w", encoding="utf-8") as handle:
        handle.write("/* Simplified Chinese is the source language: every entry maps a key to itself.\n"
                     "   Generated by scripts/l10n.py sync from en.lproj; do not edit by hand. */\n\n")
        for key in entries:
            if key.endswith("#one"):
                continue  # English plural variants only
            handle.write(f"{quote(key)} = {quote(key)};\n")
    print(f"zh-Hans.lproj/Localizable.strings: {len(entries)} entries")
    return 0


def command_check(args):
    english = parse_strings(EN_TABLE)
    chinese = parse_strings(ZH_TABLE) if os.path.exists(ZH_TABLE) else {}
    problems = []
    literals = collect()
    used = set()
    for path, line, key, source, wrapped in literals:
        used.add(key)
        if not wrapped:
            problems.append(f"not passed to Localized.text, so it ignores the language setting: {key!r} ({path}:{line})")
        if key not in english:
            problems.append(f"no English for {key!r} ({path}:{line})")
    for key in english:
        if not key.endswith("#one") and key not in chinese:
            problems.append(f"zh-Hans table is missing {key!r} (run: scripts/l10n.py sync)")
    for key in chinese:
        if key not in english:
            problems.append(f"zh-Hans table has a stale entry {key!r} (run: scripts/l10n.py sync)")
    for key in english:
        if key.endswith("#one"):
            if key[:-4] not in english:
                problems.append(f"plural variant {key!r} has no base entry")
            continue
        if key not in used:
            problems.append(f"English entry {key!r} is no longer used in the sources")
    for key, value in english.items():
        if specifiers(key) != specifiers(value):
            problems.append(f"format specifiers differ for {key!r}: key {specifiers(key)} vs en {specifiers(value)}")
    for problem in problems:
        print(problem)
    print(f"{len(english)} English entries, {len(chinese)} Chinese entries, {len(problems)} problems")
    return 1 if problems else 0


def command_keys(args):
    """The keys used in the sources as a JSON array, for tests that check which sentences
    an exercise actually produced."""
    prefixes = ("Sources/PortVaultCore/",) if args.scope == "core" else ("Sources/",)
    keys = sorted({key for path, _, key, _, _ in collect() if path.startswith(prefixes)})
    print(json.dumps(keys, ensure_ascii=False))
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["extract", "sync", "check", "keys"])
    parser.add_argument("scope", nargs="?", default="all", choices=["all", "core"],
                        help="for `keys`: every source, or only the core module")
    args = parser.parse_args()
    return {"extract": command_extract, "sync": command_sync, "check": command_check, "keys": command_keys}[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
