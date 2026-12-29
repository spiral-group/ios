#!/usr/bin/env python3
"""AGENT-PLATFORM: every Swift file says whose code it is (NOTICE, decision 86).

Prints the files that misstate it and exits 1. The merge gate runs it, and preflight-archive.sh before an archive.

Files Spiral made from Element's code (element-derived-files.txt, reviewed) keep Element's header and add
"Modified <year> by the Spiral authors." (AGPL-3.0 §5(a)); every other Swift file carries Element's header or
Spiral's, never both. Generated files and third-party "Copyright (c)" headers are exempt.
  (a) a listed file has Element's header and the Modified line, and a file with both is listed;
  (b) a file added since Element's base with Element's header is listed: a Spiral file never borrows Element's
      header without saying it was modified;
  (c) no file mixes a Spiral copyright line with Element's copyright or SPDX line.
"""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
# The Element X release the fork last merged (release/26.12.3 since the 1.0.5 sync). Every sync moves it. Files Element
# added up to it are Element's, and Spiral's changes in them are marked AGENT-PLATFORM (NOTICE).
ELEMENT_BASE = "b6336ef4a"
DERIVED_LIST = ROOT / "Tools/Scripts/element-derived-files.txt"
CHECKED = [f"{folder}/*.swift" for folder in (
    "ElementX", "NSE", "UnitTests", "PreviewTests", "UITests", "libraries", "SpiralUI", "SpiralComponents",
    "ShareExtension", "SpiralClip", "IntegrationTests")]

ELEMENT = re.compile(r"^// Copyright .*(Element Creations|New Vector)", re.M)
SPIRAL = re.compile(r"^// Copyright [0-9]{4} the Spiral authors\. AGPL-3\.0-or-later\.$", re.M)
SPIRAL_ANY = re.compile(r"^// Copyright .*the Spiral authors", re.M)
MODIFIED = re.compile(r"^// Modified [0-9]{4} by the Spiral authors\.$", re.M)
SPDX = re.compile(r"^// SPDX-License-Identifier:", re.M)
THIRD_PARTY = re.compile(r"Copyright \(c\) [0-9]{4} ")


def git(*arguments):
    return subprocess.run(["git", "-C", ROOT, *arguments], capture_output=True, text=True)


def head(name):
    with open(ROOT / name, encoding="utf-8", errors="replace") as file:
        return "".join(line for _, line in zip(range(12), file))


def faults():
    if not DERIVED_LIST.exists():
        yield f"{DERIVED_LIST.relative_to(ROOT)} is missing"
        return
    listed = {line.split("#")[0].strip() for line in DERIVED_LIST.read_text().splitlines()} - {""}
    for name in sorted(listed):
        if not (ROOT / name).exists():
            yield f"{name}: listed but missing"
            continue
        text = head(name)
        if not (ELEMENT.search(text) and MODIFIED.search(text)):
            yield f"{name}: listed as made from Element's code, needs Element's header and the Modified line"
        elif len(SPDX.findall(text)) != 1:
            yield f"{name}: needs Element's SPDX line exactly once"

    added = git("diff", "--no-renames", "--diff-filter=A", "--name-only", ELEMENT_BASE, "--", *CHECKED)
    if added.returncode:
        yield f"Element's base commit {ELEMENT_BASE} is not in this clone; check (b) cannot run"
    added = set(added.stdout.splitlines())

    for name in git("ls-files", "--", *CHECKED).stdout.splitlines():
        if "/Generated/" in name or not (ROOT / name).exists():
            continue
        text = head(name)
        if "Generated using" in text or THIRD_PARTY.search(text):
            continue
        element, modified = ELEMENT.search(text), MODIFIED.search(text)
        if SPIRAL_ANY.search(text) and (element or SPDX.search(text)):
            yield f"{name}: mixes Spiral's copyright line with Element's copyright or SPDX line"
        elif not element and not SPIRAL.search(text):
            yield f"{name}: neither Element's header nor Spiral's (// Copyright <year> the Spiral authors. AGPL-3.0-or-later.)"
        elif element and modified and name not in listed:
            yield f"{name}: has Element's header and the Modified line, but is not in element-derived-files.txt"
        elif element and name not in listed and name in added:
            yield f"{name}: added since {ELEMENT_BASE} with Element's header, but is not in element-derived-files.txt"


found = list(faults())
print("\n".join(found), end="\n" if found else "")
sys.exit(1 if found else 0)
