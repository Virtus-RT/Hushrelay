#!/usr/bin/env bash
# Build one vendor commit without touching the working tree or the index:
#   rename(<upstream-ref>) as a commit on <branch>.
#
#   vendor.sh <upstream-ref> <branch> [--label hex|jex] [--parent <commit>] [--exclude <file> --base <ref>]
#
# The upstream tree is exported with `git archive`, listed paths are dropped (a path that
# --base also has takes the base's version), scripts/upstream/rename.py rewrites it, and
# the result is committed with commit-tree. Without --parent the commit is a root commit.
# Upstream content is read as data and never executed. Does not push.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(git -C "$here" rev-parse --show-toplevel)
ref=$1 branch=$2
shift 2
parent="" exclude="" base="" label=""
while [ $# -gt 0 ]; do
  case $1 in
    --parent) parent=$2 ;;
    --exclude) exclude=$2 ;;
    --base) base=$2 ;;
    --label) label=$2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done

sha=$(git -C "$repo" rev-parse --verify "$ref^{commit}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/tree" "$work/index"

git -C "$repo" archive "$sha" | tar -x -C "$work/tree"

if [ -n "$exclude" ]; then
  [ -n "$base" ] || { echo "--exclude needs --base" >&2; exit 2; }
  mkdir "$work/base"
  git -C "$repo" archive "$base" | tar -x -C "$work/base"
  python3 -I - "$exclude" "$work/tree" "$work/base" <<'PY'
import fnmatch, os, shutil, sys
patterns = [l.strip() for l in open(sys.argv[1]) if l.strip() and not l.startswith("#")]
tree, base = sys.argv[2], sys.argv[3]
def files(root):
    for cur, _, names in os.walk(root):
        for n in names:
            yield os.path.relpath(os.path.join(cur, n), root)
match = lambda rel: any(fnmatch.fnmatch(rel, p) for p in patterns)
for rel in files(tree):
    if match(rel):
        os.remove(os.path.join(tree, rel))
for rel in files(base):
    if match(rel):
        dst = os.path.join(tree, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(os.path.join(base, rel), dst)
PY
fi

python3 -I "$here/rename.py" --root "$work/tree" >"$work/rename.log"

export GIT_INDEX_FILE="$work/index/idx" GIT_WORK_TREE="$work/tree" GIT_DIR="$repo/.git"
export GIT_DIR=$(git -C "$repo" rev-parse --git-common-dir)
git add -A -f .
tree=$(git write-tree)
note=""
[ -z "$exclude" ] || note=" (excluding $(basename "$exclude"))"
msg="vendor: rename(${label:-$ref}@${sha:0:10})

Upstream-Commit: $sha
Renamed with scripts/upstream/rename.py$note."
[ -z "${VENDOR_COMMIT_TRAILER:-}" ] || msg="$msg

$VENDOR_COMMIT_TRAILER"
args=(-m "$msg")
[ -z "$parent" ] || args=(-p "$parent" "${args[@]}")
commit=$(git commit-tree "$tree" "${args[@]}")
git update-ref "refs/heads/$branch" "$commit"
echo "$branch $commit tree $tree"
