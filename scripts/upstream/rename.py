#!/usr/bin/env python3
"""Rename upstream Hex (anomalyco/hex) and Jex (joelhooks/jex) names to Hushrelay.

One deterministic, idempotent pass over a directory tree (a checkout or export of
upstream, or this repo). It renames paths and rewrites text files. A second run
changes nothing.

    rename.py --root DIR            rewrite DIR in place
    rename.py --root DIR --dry-run  list what would change, change nothing
    rename.py --root DIR --check    list residual hex/jex strings outside the allowlist
    rename.py --keep-allowlisted    rewrite this repo, leaving allowlisted leftovers (zero diff on dev)

The rules encode how this repo was first renamed from Hex 3.7.0 (see
docs/upstream/our-delta.txt for what still differs on purpose). Licence texts and
attributions are never rewritten (EXEMPT_FILES). The bundle id prefix stays
`ai.virtus.hushrelay` for now; changing it is a later, separate step.

Standard library only. Upstream trees are untrusted data: this script reads and
rewrites them as text and never executes anything from them.
"""

from __future__ import annotations

import argparse
import fnmatch
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_ALLOWLIST = os.path.join(HERE, "rename-allowlist.txt")

# Never rewritten (content or path): licence texts, attributions and this tooling.
EXEMPT_FILES = (
    "LICENSE",
    "LICENSE.*",
    "THIRD_PARTY_NOTICES.md",
    "tests/fixtures/vocabulary/manifest.json",  # the audio says "Hex"
    "scripts/upstream/*",
    "docs/upstream/*",
)

SKIP_DIRS = {".git", "target", "node_modules", ".gradle", "DerivedData", ".build"}

# Text that stays exactly as written. Each match is lifted out before the rules run
# and put back afterwards. Order matters only for overlapping patterns.
PROTECTED = [
    # Third-party hosts, buckets and model artifacts that Hex owns or published.
    r"downloads\.hex\.kitlangton\.(?:dev|com)",
    r"(?<![A-Za-z0-9])hex\.kitlangton\.(?:dev|com)",
    r"com\.kitlangton\.[Hh]ex\d*(?:\.debug)?",
    r"hex-(?:releases|voice-site|site-deploy|legacy-downloads)",
    r"github-actions-hex-aur",
    r"Hex(?:TypingLM|CleanupTagger)[A-Za-z0-9._-]*",
    # English words and standard-library names that merely contain "hex".
    r"(?:[Hh]ex(?:agon|agram|adecimal|digest|ad|ane|ameter|aemeron|apla|ateuch)|HEXAGON)[A-Za-z]*",
    r"is_ascii_hexdigit",
    r"(?<![A-Za-z])(?:is[Hh]ex|hex)Digit[A-Za-z]*",
    # A test title sized to the 80-character cap in src/meeting/export_name.rs: a longer word moves the cut.
    r"(?<=artifacts feature, )hex(?= word fixer)",
    r"(?<![A-Za-z])term-hex-\d",
    r"(?<![A-Za-z])hex::",
    r"(?<!self)\.hex\(",
    r"(?<![\w/.-])hex(?=\s*(?:>>|&\s*0x|:\s*UInt32))",
    r"crates\.io `hex`",
    # Hexadecimal numbers, colours and word-list entries.
    r"(?m:^hex[^\t\n]*(?=\t\d+$))",
    r"(?:(?<![-\d])\d+-|lowercase |valid |invalid )hex\b(?! (?:app|dump tool))",
    r"(?<![A-Za-z])hex(?= (?:digits?|ids?|values?|digest|string|dump|in \\\\u))",
    r"color::hex",
    r"PATHEXT",
    r"\d{4}-\d\d-\d\d-hex-(?:typing|swipe)",
    r"\"hexx\"|(?<=hexx\", )\"hex\"|(?<=final: )\"hex\"",
    r"expect\(\"hex\"\)",
    r"support@hex\.app|rate hex\.app today",
    r"hex-android(?:-preview)?",
    r"anoma\.ly/spaceman",
    r"hex dump tool|extra/hex",
    r"(?m:^hex(?=\s*[={.]))",
    r"(?<![A-Za-z])0x[0-9A-Fa-f]*[Hh]ex",
    r"HEXHEX",
    r"anomalyco/tap/hex(?![A-Za-z])",
    r"(?<![A-Za-z-])hex-bin",
]

# The crates.io `hex` crate in lock files stays as written.
PROTECTED_LOCK = r"(?m:^(?:name = |\s*\")\"?hex(?=\"(?:,|\s|$)))"

# Applied before protection, to fix what a protected pattern would otherwise keep.
PRE_RULES = [
    (r"pkgname=hex-bin", "pkgname=hushrelay-bin"),
    # Cargo.lock: the app package (version 1 or later) is ours, the crates.io `hex` (0.x) is not, and
    # once the app is renamed the lock names the crate without its version.
    (r'(?m)^name = "hex"\nversion = "(?=[1-9])', 'name = "hushrelay"\nversion = "'),
    (r'"hex (0\.\d+\.\d+)"', '"hex"'),
]

# (pattern, replacement) pairs applied in order after protection. All case-sensitive.
RULES = [
    # --- Identity and hosts. Order: most specific first. ---
    (r"ly\.anoma\.hex", "ai.virtus.hushrelay"),
    (r"ly/anoma/hex", "ai/virtus/hushrelay"),
    (r"ly_anoma_hex", "ai_virtus_hushrelay"),
    (r"(?<=vnd\.)anomaly\.hex", "anomaly.hushrelay"),
    (r"anomaly\.hex", "ai.virtus.hushrelay"),
    (r"anoma\.ly/hex", "virtusrt.ai/hushrelay"),
    (r"anoma\.ly", "virtusrt.ai"),
    (r"anomalyco/hex(?![A-Za-z0-9])", "Virtus-RT/Hushrelay"),
    (r"anomalyco\\/hex(?![A-Za-z0-9])", "Virtus-RT\\/Hushrelay"),
    (r"kitlangton/hex(?![A-Za-z0-9])", "kitlangton/hushrelay"),
    # --- Jex-specific names. ---
    (r"JEX_", "HUSHRELAY_"),
    (r"JEX(?=[A-Z-])", "HUSHRELAY"),
    (r"\bJEX\b", "HUSHRELAY"),
    (r"Jex", "Hushrelay"),
    (r"(?<![A-Za-z])jex(?![a-z])", "hushrelay"),
    (r"jex(?=relay|-lm|neural)", "hushrelay"),
    # --- Hex. ---
    # Directory-style names: HEXMobile -> HushrelayMobile.
    (r"HEX(?=(?:Mobile|Keyboard|Shared|Widgets|Activity|Research))", "Hushrelay"),
    (r"(?<=PRODUCT_NAME: )HEX\b|(?<=@testable import )HEX\b|(?<=\[\")HEX(?=\")|HEX(?=\.app)|(?<=\.app/\$\(BUNDLE_EXECUTABLE_FOLDER_PATH\)/)HEX\b|(?<=so )HEX(?= and)", "Hushrelay"),
    (r"HEX", "HUSHRELAY"),
    (r"Hex", "Hushrelay"),
    # Lowercase compounds that are plainly ours: hextm, hexwords, hexspeech, ...
    (r"(?<![A-Za-z])hex(?=(?:tm|words|speech|english|annotation|mark)(?![a-z]))", "hushrelay"),
    (r"(?<=lib)hex(?=_)|(?<=-P)hex(?=[A-Z])|(?<![A-Za-z])hexs(?![a-z])", "hushrelay"),
    # Standalone or punctuated: hex, hex_foo, foo_hex, hex-foo, hex.config.ts, hexFoo.
    (r"(?<![A-Za-z])hex(?![a-z])", "hushrelay"),
]

_PROTECT_RX = re.compile("|".join(f"(?:{p})" for p in PROTECTED))
_PROTECT_LOCK_RX = re.compile("|".join(f"(?:{p})" for p in PROTECTED + [PROTECTED_LOCK]))
_PRE = [(re.compile(p), r) for p, r in PRE_RULES]
_RULES = [(re.compile(p), r) for p, r in RULES]
_MARK = "\x00P%d\x00"
_MARK_RX = re.compile("\x00P(\\d+)\x00")


def rename_text(text: str, rel: str = "") -> str:
    """Apply the rename rules to one string (a file's text, or a path when rel is empty)."""
    kept: list[str] = []
    for rx, repl in _PRE:
        text = rx.sub(repl, text)

    def lift(match: re.Match) -> str:
        kept.append(match.group(0))
        return _MARK % (len(kept) - 1)

    protect = _PROTECT_LOCK_RX if rel.endswith("Cargo.lock") else _PROTECT_RX
    out = protect.sub(lift, text)
    for rx, repl in _RULES:
        out = rx.sub(repl, out)
    return _MARK_RX.sub(lambda m: kept[int(m.group(1))], out)


def rewrite_text(text: str, rel: str, allow) -> str:
    """rename_text, but lines the allowlist keeps stay as they are (allow is None: no allowlist)."""
    if allow is None:
        return rename_text(text, rel)
    rules = [rx for glob, rx in allow if fnmatch.fnmatch(rel, glob)]
    if any(rx is None for rx in rules):
        return text
    if not rules:
        return rename_text(text, rel)
    return "".join(
        line if any(rx.search(line) for rx in rules) else rename_text(line, rel)
        for line in text.splitlines(keepends=True)
    )


def is_exempt(rel: str) -> bool:
    return any(fnmatch.fnmatch(rel, pat) for pat in EXEMPT_FILES)


def rename_path(rel: str) -> str:
    if is_exempt(rel):
        return rel
    rel = re.sub(r"(?<![A-Za-z-])hex-bin(?![A-Za-z-])", "hushrelay-bin", rel)  # protected in text, renamed as a file
    return rename_text(rel)


def looks_binary(data: bytes) -> bool:
    return b"\x00" in data[:8192]


def walk(root: str):
    """Yield repo-relative file paths, tracked files first choice, else a plain walk."""
    if os.path.exists(os.path.join(root, ".git")):
        res = subprocess.run(
            ["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
            capture_output=True,
            check=True,
        )
        for name in res.stdout.decode("utf-8", "surrogateescape").split("\0"):
            if name and os.path.lexists(os.path.join(root, name)):
                yield name
        return
    for cur, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        for f in sorted(files):
            if f == ".git" and cur == root:
                continue
            yield os.path.relpath(os.path.join(cur, f), root)


def apply(root: str, dry_run: bool, allow=None) -> int:
    plan: list[tuple[str, str, bool]] = []  # (old rel, new rel, rewrite content)
    targets: dict[str, str] = {}
    for rel in walk(root):
        new_rel = rename_path(rel)
        if allow is not None and any(rx is None and fnmatch.fnmatch(rel, g) for g, rx in allow):
            new_rel = rel
        src = os.path.join(root, rel)
        rewrite = False
        if not os.path.islink(src) and not is_exempt(rel):
            with open(src, "rb") as fh:
                data = fh.read()
            if not looks_binary(data):
                text = data.decode("latin-1")  # rules are ASCII; other bytes pass through
                rewrite = rewrite_text(text, rel, allow) != text
        if new_rel != rel or rewrite:
            plan.append((rel, new_rel, rewrite))
        if new_rel in targets and targets[new_rel] != rel:
            sys.exit(f"collision: {rel} and {targets[new_rel]} both map to {new_rel}")
        targets[new_rel] = rel
    for rel, new_rel, rewrite in plan:
        print(("rename+edit" if rewrite and rel != new_rel else "rename" if rel != new_rel else "edit"), rel, "->" if rel != new_rel else "", new_rel if rel != new_rel else "")
    if dry_run:
        return len(plan)
    for rel, new_rel, rewrite in plan:
        src, dst = os.path.join(root, rel), os.path.join(root, new_rel)
        if rewrite:
            with open(src, "rb") as fh:
                text = fh.read().decode("latin-1")
            with open(src, "wb") as fh:
                fh.write(rewrite_text(text, rel, allow).encode("latin-1"))
        if new_rel != rel:
            os.makedirs(os.path.dirname(dst) or ".", exist_ok=True)
            os.replace(src, dst)
            parent = os.path.dirname(src)
            while parent and parent != root:
                try:
                    os.rmdir(parent)
                except OSError:
                    break
                parent = os.path.dirname(parent)
    return len(plan)




def load_allowlist(path: str) -> list[tuple[str, re.Pattern | None]]:
    """Lines: `glob` allows a whole path; `glob<TAB>regex` allows matching lines in it."""
    entries = []
    if os.path.exists(path):
        with open(path, encoding="utf-8") as fh:
            for raw in fh:
                line = raw.rstrip("\n")
                if not line.strip() or line.lstrip().startswith("#"):
                    continue
                glob, _, rx = line.partition("\t")
                entries.append((glob.strip(), re.compile(rx) if rx else None))
    return entries


def check(root: str, allowlist_path: str) -> int:
    allow = load_allowlist(allowlist_path)
    residual = 0
    for rel in walk(root):
        if is_exempt(rel):
            continue
        rules = [rx for glob, rx in allow if fnmatch.fnmatch(rel, glob)]
        if any(rx is None for rx in rules):
            continue
        if rename_path(rel) != rel and not any(rx.search(rel) for rx in rules if rx):
            print(f"{rel}: path")
            residual += 1
        src = os.path.join(root, rel)
        if os.path.islink(src):
            continue
        with open(src, "rb") as fh:
            data = fh.read()
        if looks_binary(data):
            continue
        lines = data.decode("latin-1").splitlines()
        for n, line in enumerate(lines, 1):
            if rename_text(line, rel) != line and not any(rx.search(line) for rx in rules if rx):
                print(f"{rel}:{n}: {line.strip()[:160]}")
                residual += 1
    return residual


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(HERE)), help="tree to rewrite (default: this repo)")
    ap.add_argument("--dry-run", action="store_true", help="print the plan, change nothing")
    ap.add_argument("--check", action="store_true", help="list residual hex/jex strings outside the allowlist")
    ap.add_argument("--allowlist", default=DEFAULT_ALLOWLIST)
    ap.add_argument(
        "--keep-allowlisted",
        action="store_true",
        help="when rewriting, leave allowlisted paths and lines alone (for running on this repo, never on an upstream import)",
    )
    args = ap.parse_args()
    root = os.path.abspath(args.root)
    if args.check:
        return 1 if check(root, args.allowlist) else 0
    changed = apply(root, args.dry_run, load_allowlist(args.allowlist) if args.keep_allowlisted else None)
    print(f"{'would change' if args.dry_run else 'changed'} {changed} file(s)", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
