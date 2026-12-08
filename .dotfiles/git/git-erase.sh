#!/usr/bin/env bash
# git erase [--remote|-r] [branch]
# deletes the local branch (default: current branch).
# with --remote the branch on origin is deleted as well.

# protected branches are defined in git-keep-branches.sh
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/git-keep-branches.sh"

while [[ "$#" -gt 0 ]]; do
    case $1 in
        -r|--remote) withRemote=1;;
        *) branch=$1;;
    esac
    shift
done
defaultbranch=$(git branch-default)
if [ -z "$branch" ]; then
  branch=$(git rev-parse --quiet --abbrev-ref HEAD)
fi
keep_load "$defaultbranch"
if keep_is_protected "$branch"; then
  echo "git erase: '$branch' is a protected branch, not supported" >&2
  exit 1
fi

git fetch --prune

if git show-ref --verify --quiet "refs/heads/$branch"; then
  if [[ "$(git branch --show-current)" == "$branch" ]]; then
    git switch --quiet "$defaultbranch"
  fi
  echo "git erase local $branch"
  git branch -D --quiet "$branch" &>/dev/null || true
fi

if [ -n "$withRemote" ]; then
  if git show-ref --verify --quiet "refs/remotes/origin/$branch"; then
    echo "git erase remote $branch"
    git push origin --quiet -d "$branch" || true
  fi
fi
