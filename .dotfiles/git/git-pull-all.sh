#!/usr/bin/env bash
# git pull-all - fast-forward every local branch to its upstream.
#
#  - fetch --all --prune
#  - local branches that are only behind their upstream are fast-forwarded
#    without switching to them
#  - the checked out branch is fast-forwarded with merge --ff-only (clean tree only)
#  - diverged branches, branches with a gone upstream and branches checked out
#    in another worktree are reported and left alone
#  - nothing is ever rewritten, merged or deleted
set -euo pipefail

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
  echo "git pull-all: not a git repository" >&2
  exit 1
}

if [[ -n $(git remote) ]]; then
  git fetch --all --prune --quiet || echo "! fetch failed (offline?), using local data" >&2
fi

current=$(git symbolic-ref --quiet --short HEAD || true)
top=$(git rev-parse --show-toplevel)

updated=0
skipped=()

US=$'\x1f'
while IFS=$US read -r branch upstream track worktree _end; do
  [[ -n $upstream ]] || continue # no upstream, nothing to pull

  case $track in
    "") continue ;; # in sync
    "[gone]")
      skipped+=("$branch: upstream gone")
      continue
      ;;
    *"ahead "*"behind "*)
      skipped+=("$branch: diverged $track")
      continue
      ;;
    "[ahead "*) continue ;; # only local commits
    "[behind "*) ;;         # fast-forwardable
    *)
      skipped+=("$branch: unexpected state $track")
      continue
      ;;
  esac

  if [[ $branch == "$current" ]]; then
    if [[ -n $(git status --porcelain --untracked-files=no) ]]; then
      skipped+=("$branch: checked out with local changes")
    elif git merge --ff-only --quiet "$upstream"; then
      echo "updated $branch $track"
      updated=$((updated + 1))
    else
      skipped+=("$branch: fast-forward failed")
    fi
  elif [[ -n $worktree && $worktree != "$top" ]]; then
    skipped+=("$branch: checked out in $worktree")
  elif git fetch --quiet . "$upstream:refs/heads/$branch"; then
    echo "updated $branch $track"
    updated=$((updated + 1))
  else
    skipped+=("$branch: fast-forward failed")
  fi
done < <(git for-each-ref \
  --format='%(refname:short)%1f%(upstream)%1f%(upstream:track)%1f%(worktreepath)%1f.' refs/heads)

echo "updated $updated branch(es)"
if ((${#skipped[@]})); then
  echo "skipped:"
  printf '  %s\n' "${skipped[@]}"
fi
