#!/usr/bin/env bash
# switch to the default branch (if not already on it)
set -euo pipefail

defaultbranch=$(git branch-default)
branch=$(git symbolic-ref --quiet --short HEAD || true)
if [[ "$branch" != "$defaultbranch" ]]; then
  git switch "$defaultbranch"
fi
