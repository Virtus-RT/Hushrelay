#!/usr/bin/env python3
"""Summarise how a renamed upstream tree differs from ours: `delta.py <upstream-branch> <ours-ref>`.

    python3 scripts/upstream/delta.py vendor/hex dev > docs/upstream/our-delta.txt

Reports paths only on one side, files whose only difference is whitespace/line wrapping
(rustfmt after a longer name), binary files that differ, and the files with real token
differences, largest first. Everything listed is Hushrelay-owned (or an unfinished rename
rule). Stdlib only; trees are exported with `git archive` into a temp dir and read as data.
"""

import difflib
import os
import re
import subprocess
import sys
import tempfile

TOKEN = re.compile(r"\w+|[^\w\s]")


def export(ref: str, dest: str) -> None:
    arc = subprocess.Popen(["git", "archive", ref], stdout=subprocess.PIPE)
    subprocess.run(["tar", "-x", "-C", dest], stdin=arc.stdout, check=True)
    if arc.wait():
        sys.exit(f"git archive {ref} failed")


def files(root: str) -> set[str]:
    return {os.path.relpath(os.path.join(c, f), root) for c, _, fs in os.walk(root) for f in fs}


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    up_ref, our_ref = sys.argv[1:]
    with tempfile.TemporaryDirectory() as tmp:
        up, our = os.path.join(tmp, "up"), os.path.join(tmp, "our")
        os.makedirs(up)
        os.makedirs(our)
        export(up_ref, up)
        export(our_ref, our)
        a, b = files(up), files(our)
        fmt, binary, real = [], [], []
        same = 0
        for rel in sorted(a & b):
            x = open(os.path.join(up, rel), "rb").read()
            y = open(os.path.join(our, rel), "rb").read()
            if x == y:
                same += 1
                continue
            if b"\0" in x[:8192] or b"\0" in y[:8192]:
                binary.append(rel)
                continue
            tx, ty = TOKEN.findall(x.decode("latin-1")), TOKEN.findall(y.decode("latin-1"))
            if tx == ty or sorted(tx) == sorted(ty):
                fmt.append(rel)
                continue
            if len(tx) + len(ty) < 60000:
                ops = difflib.SequenceMatcher(None, tx, ty, autojunk=False).get_opcodes()
                n = sum(max(i2 - i1, j2 - j1) for t, i1, i2, j1, j2 in ops if t != "equal")
            else:
                n = abs(len(tx) - len(ty)) + 1
            real.append((n, rel))
        real.sort(key=lambda t: (-t[0], t[1]))
        print(f"# Hushrelay's delta from {up_ref} (renamed) to {our_ref}")
        body = subprocess.check_output(["git", "log", "-1", "--format=%B", up_ref], text=True)
        pin = re.search(r"^Upstream-Commit: (\w+)", body, re.M)
        print(f"# upstream vendor commit {subprocess.check_output(['git', 'rev-parse', up_ref], text=True).strip()}")
        if pin:
            print(f"# upstream source commit {pin.group(1)}")
        print(f"# ours     {subprocess.check_output(['git', 'rev-parse', our_ref], text=True).strip()}")
        print(f"identical files: {same}")
        print(f"formatting-only differences (rustfmt rewrapping, reordered `use` lines): {len(fmt)}")
        print(f"binary files that differ: {len(binary)}")
        print(f"files with real differences: {len(real)} ({sum(n for n, _ in real)} tokens)")
        print(f"only in upstream: {len(a - b)}")
        print(f"only in ours: {len(b - a)}")
        print("\n## Only in upstream (we deleted or never took them)")
        for rel in sorted(a - b):
            print(rel)
        print("\n## Only in ours (Hushrelay-owned files and later Hex work we carry)")
        for rel in sorted(b - a):
            print(rel)
        print("\n## Binary files that differ")
        for rel in binary:
            print(rel)
        print("\n## Real differences, by tokens changed")
        for n, rel in real:
            print(f"{n:6d} {rel}")
        print("\n## Formatting-only differences")
        for rel in fmt:
            print(rel)


if __name__ == "__main__":
    main()
