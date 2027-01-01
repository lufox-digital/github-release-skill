#!/usr/bin/env -S uv run --script
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Compare the version ranges in README.md and Documentation/ with composer.json.

Run it in the root of a Composer package. It takes each dependency from
"require" of composer.json, and its range in ext_emconf.php when that file
names the extension. Then it looks in README.md and in the .md and .rst files of
Documentation/ for the name of the dependency with a range behind it, such as
"^0.56", "<0.56", "0.56+" or "0.56 or later".

A range in the text passes when it covers the same versions as composer.json or as
ext_emconf.php, or when it is one of the alternatives there, such as "^0.56" of
"^0.55 || ^0.56". An open range (">=0.55", "<0.57") passes when its one end is the
end there, and "5.x" when it has a version in common with one of them. Everything
else is printed with file and line.

Not compared: PHP, its extensions and the packages of TYPO3 (texts name their
versions for other reasons too), a plain number without an operator, a range that
does not stand directly behind the name, decision records, and pages whose path
says changelog, upgrade or migration. A line that names an old range
on purpose gets the comment "dependency-range: ignore" on it, or alone on the line
above. In a table, put it into a cell: a comment between two rows ends the table.

Exit status: 0 no difference, 1 at least one difference, 2 nothing was compared,
because composer.json is missing or cannot be read.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

Version = tuple[int, ...]
Interval = tuple[Version, Version | None]

NUMBER = r"v?\d+(?:\.\d+){0,2}(?:\.[*x])?"
TERM = rf"(?:(?:\^|~|[<>]=?|=)\s*{NUMBER}(?:\s*\+)?|{NUMBER}\s*(?:\+|or (?:later|newer|higher|above)\b)|{NUMBER}\s+-\s+{NUMBER}|v?\d+(?:\.\d+)?\.[*x])"
# What stands between two conditions, "^0.55, ^0.56 and ^0.57" included.
BETWEEN = r"(?:\s*(?:\|\|?|,)\s*(?:(?:and|or)\s+)?|\s+(?:(?:and|or)\s+)?)"
RANGE = rf"{TERM}(?:{BETWEEN}{TERM})*"
SKIPPED_PAGE = re.compile(r"changelog|upgrad|migrat|(?:^|/)adr(?:/|$)", re.IGNORECASE)
IGNORE = "dependency-range: ignore"
# The comment on a line of its own, in Markdown or reStructuredText.
ALONE = re.compile(rf"\s*(?:<!--|\.\.)\s*{IGNORE}\s*(?:-->)?\s*")


def version(text: str) -> Version:
    return tuple(int(part) for part in re.findall(r"\d+", text))


def full(numbers: Version) -> Version:
    return (numbers + (0, 0, 0))[:3]


def after(numbers: Version) -> Version:
    """The first version behind every version that starts with these numbers."""
    return full((*numbers[:-1], numbers[-1] + 1))


def term(text: str) -> Interval | None:
    """One condition as [low, high), high None for an open range."""
    text = text.strip()
    numbers = version(text)
    if not numbers:
        return None
    if re.fullmatch(rf"{NUMBER}\s*-\s*{NUMBER}", text):
        low, high = (version(part) for part in text.split("-"))
        return full(low), after(high)
    if text.startswith("^"):
        lead = next((i for i, n in enumerate(numbers) if n), len(numbers) - 1)
        return full(numbers), after(numbers[: lead + 1])
    if text.startswith("~"):
        return full(numbers), after(numbers[:-1] if len(numbers) > 1 else numbers)
    if text.startswith(">") or re.search(r"\+$|or \w+$", text):
        strict = text.startswith(">") and not text.startswith(">=")
        return (after(numbers) if strict else full(numbers)), None
    if text.startswith("<"):
        return (0, 0, 0), after(numbers) if text.startswith("<=") else full(numbers)
    if re.search(r"\.[*x]", text):
        return full(numbers), after(numbers)
    # One exact version, "1.2" means 1.2.0.
    return full(numbers), after(full(numbers))


def parse(text: str, prose: bool = False) -> list[Interval]:
    """A range as its alternatives. One that is no version, such as a branch, is left out.

    In a sentence, a list of "^" or "~" ranges names alternatives, also with a comma or
    a word between them. To Composer, a comma means "and".
    """
    found: list[Interval] = []
    # One space each: the patterns below slow down on long runs of spaces.
    text = " ".join(text.split())
    if prose:
        text = re.sub(r"(?: ?, ?(?:(?:and|or) )?| (?:and|or) )(?=[\^~])", " || ", text)
    for alternative in re.split(r"\s*\|\|?\s*", re.sub(r"@\w+", "", text).strip()):
        low: Version = (0, 0, 0)
        high: Version | None = None
        parts = re.findall(
            rf"{NUMBER}\s*-\s*{NUMBER}|{TERM}|{NUMBER}|\S+",
            alternative.replace(",", " "),
        )
        intervals = [
            term(part) if re.match(r"[\^~<>=v\d]", part) else None for part in parts
        ]
        known = [interval for interval in intervals if interval is not None]
        if not known or len(known) != len(intervals):
            continue
        for start, end in known:
            low = max(low, start)
            high = min((h for h in (high, end) if h is not None), default=None)
        found.append((low, high))
    return found


def overlap(one: Interval, other: Interval) -> bool:
    return (other[1] is None or one[0] < other[1]) and (
        one[1] is None or other[0] < one[1]
    )


def rounded(high: Version | None) -> Version | None:
    """ext_emconf.php writes "below 0.57" as 0.56.99, and "below 2" as 1.99.99."""
    if high is None:
        return None
    major, minor, patch = high
    if patch >= 99:
        minor, patch = minor + 1, 0
    if minor >= 99:
        major, minor = major + 1, 0
    return major, minor, patch


def merge(ranges: list[Interval]) -> list[Interval]:
    merged: list[Interval] = []
    for low, high in sorted(ranges, key=lambda i: i[0]):
        if merged and (merged[-1][1] is None or low <= merged[-1][1]):
            last = merged[-1][1]
            merged[-1] = (
                merged[-1][0],
                None if last is None or high is None else max(last, high),
            )
        else:
            merged.append((low, high))
    return merged


def same(text: list[Interval], declared: list[Interval]) -> bool:
    """Does the text name what this file declares, or one whole alternative of it?

    A list with some of the alternatives is a list that somebody did not complete.
    """
    whole, said = merge(declared), merge(text)
    if said == whole or (len(text) == 1 and text[0] in declared):
        return True
    if len(said) != 1:
        return False
    low, high = said[0]
    # ">=0.56" leaves out the end, "<0.57" the start.
    return (high is None and low == whole[0][0]) or (
        low == (0, 0, 0) and high == whole[-1][1]
    )


def declared_ranges() -> dict[str, dict[str, str]]:
    """Package name -> file -> range."""
    require = json.loads(Path("composer.json").read_text(encoding="utf-8")).get(
        "require", {}
    )
    emconf = Path("ext_emconf.php")
    constraints = emconf.read_text(encoding="utf-8") if emconf.is_file() else ""
    # Only "depends": a conflict names the versions that do not fit.
    depends = re.search(
        r"['\"]depends['\"]\s*=>\s*(?:\[|array\()(.*?)[\])]", constraints, re.DOTALL
    )
    keys = (
        dict(re.findall(r"['\"](\w+)['\"]\s*=>\s*['\"]([^'\"]*)['\"]", depends[1]))
        if depends
        else {}
    )
    found: dict[str, dict[str, str]] = {}
    for package, wanted in require.items():
        if "/" not in package or package.startswith("typo3/"):
            continue
        found[package] = {"composer.json": wanted}
        key = package.split("/")[1].replace("-", "_")
        if keys.get(key):
            found[package]["ext_emconf.php"] = keys[key]
    return found


def names(package: str) -> str:
    """The package, and its short name and extension key when they are no common word."""
    short = package.split("/")[1]
    spellings = [package]
    if "-" in short or "_" in short:
        spellings += [short, short.replace("-", "_")]
    return "|".join(re.escape(name) for name in dict.fromkeys(spellings))


def pages() -> list[Path]:
    found = [Path("README.md")] if Path("README.md").is_file() else []
    for page in sorted(Path("Documentation").rglob("*")):
        if page.suffix in {".md", ".rst"} and not SKIPPED_PAGE.search(str(page)):
            found.append(page)
    return found


def main() -> int:
    if sys.argv[1:]:
        print(__doc__)
        return 0 if sys.argv[1:] in (["-h"], ["--help"]) else 2
    try:
        declared = declared_ranges()
    except (OSError, ValueError, AttributeError) as error:
        print(f"composer.json cannot be read: {error}", file=sys.stderr)
        return 2
    differences = compared = 0
    # In a Markdown table, "||" is written as "\|\|".
    texts = {
        page: page.read_text(encoding="utf-8", errors="replace")
        .replace("\\|", "|")
        .splitlines()
        for page in pages()
    }
    for package, sources in declared.items():
        known = []
        for file, declaration in sources.items():
            ranges = parse(declaration)
            if ranges:
                known.append(ranges)
            if ranges and file == "ext_emconf.php":
                known.append([(low, rounded(high)) for low, high in ranges])
        if not known:
            continue
        mention = re.compile(
            rf"(?<![\w/.-])(?:{names(package)})(?![\w/-])[\x60\"'*)\]]*(?:\s*[:(|=]+|\s+(?:in |from )?version)?[\s\x60\"'*(|]*({RANGE})",
            re.IGNORECASE,
        )
        for page, lines in texts.items():
            for number, line in enumerate(lines, 1):
                if IGNORE in line or (
                    number > 1 and ALONE.fullmatch(lines[number - 2])
                ):
                    continue
                for match in mention.finditer(line):
                    said = parse(
                        re.sub(r"(\d)\s*(?:\+|or \w+)", r"\1+", match[1]), prose=True
                    )
                    compared += 1
                    coarse = re.search(r"\.[*x]", match[1]) is not None
                    if not any(
                        same(said, r)
                        or (coarse and any(overlap(a, b) for a in said for b in r))
                        for r in known
                    ):
                        differences += 1
                        wanted = ", ".join(
                            f"{file} says {text}" for file, text in sources.items()
                        )
                        print(
                            f"{page}:{number}: {package} {match[1].strip()}, {wanted}"
                        )
    print(f"{compared} range(s) compared, {differences} difference(s)")
    return 1 if differences else 0


if __name__ == "__main__":
    sys.exit(main())
