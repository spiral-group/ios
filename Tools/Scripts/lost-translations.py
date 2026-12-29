#!/usr/bin/env python3
#
# Copyright 2026 the Spiral authors.
# SPDX-License-Identifier: AGPL-3.0-or-later
#
"""Translations an upstream sync dropped although their English stayed the same.

Element's Localazy exports lose words now and then: the sync of 2026-12-14 turned
the Chats tab back into English in 22 languages. Run it after every sync, with the
last commit before it (or the version the App Store serves) as the base:

    Tools/Scripts/lost-translations.py <base>            # list them, exit 1 if any
    Tools/Scripts/lost-translations.py <base> --write    # put them back

`--write` adds the old words to the language's `Untranslated.strings`, which wins over
`Localizable.strings` (`Strings.swift`) and which a sync doesn't touch. Drop an entry
once upstream has the word again, or its English changed (`--stale` lists both).
"""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FOLDER = "ElementX/Resources/Localizations"
ENTRY = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M | re.S)
HEADER = "/* Upstream dropped these words though their English is the same (lost-translations.py). */"
# Android's keys, on no screen of this app.
UNUSED = {"common_poll_summary_prefix", "notification_room_action_mark_as_read"}
# The old words said «turn off»; the English has said «Delete» since. The language's own «Delete» is right.
INSTEAD = {"screen_key_backup_disable_confirmation_action_turn_off": "action_delete"}


def before(base, language):
    shown = subprocess.run(["git", "show", f"{base}:{FOLDER}/{language}.lproj/Localizable.strings"],
                           cwd=ROOT, capture_output=True)
    return dict(ENTRY.findall(shown.stdout.decode()))


def now(language, table="Localizable"):
    path = ROOT / FOLDER / f"{language}.lproj/{table}.strings"
    return dict(ENTRY.findall(path.read_text())) if path.exists() else {}


def main():
    arguments = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(arguments) != 1 or set(sys.argv[1:]) - {arguments[0], "--write", "--stale"}:
        sys.exit(__doc__)
    base = arguments[0]
    old_english, english = before(base, "en"), now("en")
    if not old_english:
        sys.exit(f"No English strings at {base}")

    count, unmended = 0, []
    for folder in sorted((ROOT / FOLDER).glob("*.lproj")):
        language = folder.stem
        if language.startswith("en"):
            continue
        old, new, ours = before(base, language), now(language), now(language, "Untranslated")
        if "--stale" in sys.argv:
            text = (folder / "Untranslated.strings").read_text()
            for key in [k for k, _ in ENTRY.findall(text.partition(HEADER)[2])]:
                if key not in english or old_english.get(key) != english[key]:
                    print(f"{language}: {key}: the English isn't what it was, translate it again")
                elif new.get(key, english[key]) != english[key]:
                    print(f"{language}: {key} is back upstream")
            continue
        lost = {}
        for key, words in old.items():
            if key in UNUSED or key in ours or key not in english or old_english.get(key) != english[key]:
                continue
            if words == english[key] or new.get(key, english[key]) != english[key]:
                continue
            # Only words, not a format such as «%1$@ (%2$@)».
            if not re.search(r"\w", re.sub(r"%(\d+\$)?[@a-z]", "", english[key])):
                continue
            if key in INSTEAD:
                # The replacement itself may be one the last sync dropped, so ours comes first.
                words = ours.get(INSTEAD[key]) or new.get(INSTEAD[key])
                if not words or words == english[key]:
                    unmended.append(f"{language}: {key} has no words to take")
                    continue
            lost[key] = words
        count += len(lost)
        for key, words in lost.items():
            print(f"{language}: {key} = {words}")
        if lost and "--write" in sys.argv:
            path = folder / "Untranslated.strings"
            text = path.read_text().rstrip("\n")
            header = "" if HEADER in text else f"\n\n{HEADER}"
            path.write_text(text + header + "".join(f'\n"{k}" = "{w}";' for k, w in lost.items()) + "\n")
    if "--stale" in sys.argv:
        return
    print("\n".join(unmended + [f"{count} lost"]))
    sys.exit(1 if unmended or count and "--write" not in sys.argv else 0)


if __name__ == "__main__":
    main()
