#!/usr/bin/env bash
# Single source of truth for branches that must never be cleaned up.
# Sourced by git-flinch.sh, git-erase.sh and git-stale.sh - not meant to be run.
#
# Extend the list for all repositories with:
#   git config --global --add flinch.keep 'my-branch/*'
# The default branch of the repository is always protected as well.

KEEP_DEFAULT=(main master dev develop development 'releases/*' 'release/*' 'v[0-9]*' gh-pages 'hotfix/*')

# keep_load [default-branch]
# fills KEEP (glob patterns) and KEEP_DEFAULT_BRANCH
keep_load() {
  local lib_dir p
  lib_dir="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
  KEEP_DEFAULT_BRANCH=${1:-$(bash "$lib_dir/git-branch-default.sh")}
  KEEP=("${KEEP_DEFAULT[@]}")
  while IFS= read -r p; do
    if [[ -n $p ]]; then KEEP+=("$p"); fi
  done < <(git config --get-all flinch.keep 2>/dev/null || true)
}

# keep_is_protected <branch>   (plain branch name, without remote prefix)
# returns 0 if the branch is protected
keep_is_protected() {
  local b=$1 p
  if [[ -n ${KEEP_DEFAULT_BRANCH:-} && $b == "$KEEP_DEFAULT_BRANCH" ]]; then return 0; fi
  for p in "${KEEP[@]}"; do
    # shellcheck disable=SC2053
    if [[ $b == $p ]]; then return 0; fi
  done
  return 1
}
