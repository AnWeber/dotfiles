#!/usr/bin/env bash
# print the name of the default branch (main, master, ...)
# 1. local lookup via origin/HEAD (fast, no network)
# 2. local main/master branch
# 3. ask the remote (slow, needs network)

if ref=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) && [[ -n "$ref" ]]; then
  echo "${ref#origin/}"
  exit 0
fi

for candidate in main master v4; do
  if git show-ref --verify --quiet "refs/heads/$candidate" || git show-ref --verify --quiet "refs/remotes/origin/$candidate"; then
    echo "$candidate"
    exit 0
  fi
done

git remote show origin | sed -n '/HEAD branch/s/.*: //p'
