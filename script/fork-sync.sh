#!/usr/bin/env bash
# Fork danps/FrankMD: brings upstream changes into the fork's branches.
#   master              mirror of akitaonrails/FrankMD master (fast-forward only)
#   feature/*           one branch per feature, rebased on master (upstream PRs)
#   danps               production branch: master + features + fork-only files
# See FORK.md.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

if [ -n "$(git status --porcelain)" ]; then
  echo "Working tree has changes; commit or stash them first." >&2
  exit 1
fi

git remote get-url upstream >/dev/null 2>&1 || git remote add upstream git@github.com:akitaonrails/FrankMD.git
git fetch upstream --tags
git fetch origin

echo "==> master <- upstream/master (fast-forward)"
git switch -q master
git merge --ff-only upstream/master
git push origin master

echo "==> danps <- master (merge)"
git switch -q danps
git merge --ff-only origin/danps 2>/dev/null || true
git merge --no-edit master

echo
echo "Merged. Next steps:"
echo "  1. Run the tests (see FORK.md)."
echo "  2. git push origin danps   # publishes the image to Harbor"
