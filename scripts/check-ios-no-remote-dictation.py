#!/usr/bin/env python3
"""Fail when `ios/` carries a remote dictation route: a relay provider, its endpoint or its host.

Apple Speech and Parakeet are the only dictation engines on the phone, and nothing there sends audio to a
server. Scans every tracked file under `ios/` (paths and text), except the typing word lists, which are
data.

    python3 scripts/check-ios-no-remote-dictation.py [ROOT]
"""
import re
import subprocess
import sys
from pathlib import Path

DATA = ("ios/HushrelayKeyboard/TypingModel/",)

TEXT = re.compile(
    r"Astra"
    r"|\bastra\b"
    r"|\.ts\.net\b"
    r"|/v1/dictate\b"
    r"|HushrelayDictationRelay"
    r"|DictationProviderPicker"
    r"|[Rr]emote dictation"
)
PATH = re.compile(r"(^|/)(Astra[^/]*|relay)(/|$)")


def tracked(root: Path) -> list[str]:
    out = subprocess.check_output(["git", "-C", str(root), "ls-files", "-z", "ios"])
    return [p for p in out.decode().split("\0") if p and not p.startswith(DATA)]


def findings(root: Path) -> list[str]:
    found = []
    for rel in tracked(root):
        if PATH.search(rel):
            found.append(f"{rel}: remote dictation path")
        path = root / rel
        if not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for number, line in enumerate(text.splitlines(), 1):
            if TEXT.search(line):
                found.append(f"{rel}:{number}: {line.strip()[:120]}")
    return found


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent)
    found = findings(root)
    for line in found:
        print(line)
    if found:
        print(f"{len(found)} remote dictation reference(s) in ios/; Apple Speech and Parakeet are the only engines.")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
