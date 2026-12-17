#!/usr/bin/env bash
# git flinch - reset a repository to a clean state after you are done.
#
#  - fetch + prune, switch to the default branch and fast-forward it
#  - delete all branches merged into the default branch
#  - ask for every branch that is not merged (or force/ignore with a flag)
#  - never touch branches matching the keep list
#  - autostash local changes first and restore them at the end
#  - optionally clear all stashes
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

# the list of protected branches lives in git-keep-branches.sh (shared with
# git-erase and git-stale)
# shellcheck source=git-keep-branches.sh
source "$SCRIPT_DIR/git-keep-branches.sh"

usage() {
  cat <<'EOF'
Usage: git flinch [options]

Resets the repository to a clean state:
  1. fetch --prune, switch to the default branch, pull --ff-only
  2. delete all branches merged into the default branch
  3. ask for every unmerged branch (see -y / -n)
  4. optionally clear stashes, prune worktrees, gc, update submodules

Unmerged branches:
  -y, --yes          delete all without asking (git branch -D)
  -n, --no, --ignore never delete, just list them as open branches at the end
  (default)          ask per branch: [y]es [N]o [a]ll [q]uit [l]og
                     without a terminal this behaves like --no

Options:
  --dry-run          only show what would happen
  --no-switch        stay on the current branch (it is never deleted)
  --no-fetch         do not fetch
  --no-pr-check      do not protect branches with an open PR/MR (gh / glab)
  --no-autostash     do not stash local changes (a dirty tree then aborts the switch)
  --stashes          clear all stashes (shas are written to .git/flinch.log)
  --prune-tags       also delete local tags missing on origin
  -h, --help         show this help
EOF
  echo
  echo "Protected branches (glob patterns, defined in git-keep-branches.sh):"
  echo "  ${KEEP_DEFAULT[*]} + the default branch"
  echo "Add more with: git config --global --add flinch.keep 'my-branch/*'"
}

# ---------------------------------------------------------------- arguments
mode=ask # ask | yes | no
dry_run=0
no_switch=0
no_fetch=0
pr_check=1
autostash=1
stashes=0
prune_tags=0
while (($#)); do
  case $1 in
    -y | --yes) mode=yes ;;
    -n | --no | --ignore) mode=no ;;
    --dry-run) dry_run=1 ;;
    --no-switch) no_switch=1 ;;
    --no-fetch) no_fetch=1 ;;
    --no-pr-check) pr_check=0 ;;
    --no-autostash) autostash=0 ;;
    --stashes) stashes=1 ;;
    --prune-tags) prune_tags=1 ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "git flinch: unknown option '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

# ------------------------------------------------------------------ output
if [[ -t 1 ]]; then
  C_RED=$'\e[31m' C_GREEN=$'\e[32m' C_YELLOW=$'\e[33m' C_CYAN=$'\e[36m' C_DIM=$'\e[2m' C_OFF=$'\e[0m'
else
  C_RED="" C_GREEN="" C_YELLOW="" C_CYAN="" C_DIM="" C_OFF=""
fi

say() { printf '%s\n' "$*"; }
warn() { printf '%s! %s%s\n' "$C_YELLOW" "$*" "$C_OFF" >&2; }
die() {
  printf '%sflinch: %s%s\n' "$C_RED" "$*" "$C_OFF" >&2
  exit 1
}
have() { command -v "$1" >/dev/null 2>&1; }

# ----------------------------------------------------------- repository
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not a git repository"
TOP=$(git rev-parse --show-toplevel)
cd "$TOP"
LOG_FILE="$(git rev-parse --path-format=absolute --git-common-dir)/flinch.log"

DEFAULT=$(bash "$SCRIPT_DIR/git-branch-default.sh")
[[ -n $DEFAULT ]] || die "could not determine the default branch"
keep_load "$DEFAULT"

has_remote=0
if [[ -n $(git remote) ]]; then has_remote=1; fi

if ((dry_run)); then say "${C_CYAN}dry run - nothing will be changed${C_OFF}"; fi

# keep the recovery log at a maximum of LOG_MAX_LINES entries
LOG_MAX_LINES=1000
if ((!dry_run)) && [[ -f $LOG_FILE ]] && (($(wc -l <"$LOG_FILE") > LOG_MAX_LINES)); then
  tail -n "$LOG_MAX_LINES" "$LOG_FILE" >"$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
fi

log_line() { # append to the recovery log
  if ((dry_run)); then return 0; fi
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG_FILE"
}

# ----------------------------------------------------------------- fetch
if ((has_remote && !no_fetch)); then
  if ! git fetch --all --prune --quiet; then warn "fetch failed (offline?), continuing with local data"; fi
  if ((prune_tags && !dry_run)); then
    git fetch origin --prune --prune-tags --quiet || warn "pruning tags failed"
  fi
fi

# ---------------------------------------------------------------- switch
current=$(git symbolic-ref --quiet --short HEAD || true)
is_dirty() { [[ -n $(git status --porcelain --untracked-files=no) ]]; }

# autostash: tracked changes are stashed up front and restored when the script
# ends (also on errors), so switching/pulling always works on a clean tree
AUTOSTASH_SHA=""
AUTOSTASH_FAILED=0 # 1: restoring failed, the changes only live in the stash
restore_autostash() {
  [[ -n $AUTOSTASH_SHA ]] || return 0
  local sha=$AUTOSTASH_SHA ref h
  AUTOSTASH_SHA=""
  if git stash apply --index --quiet "$sha" 2>/dev/null || git stash apply --quiet "$sha" 2>/dev/null; then
    # drop the matching entry from the stash list
    while read -r ref h; do
      if [[ $h == "$sha" ]]; then
        git stash drop --quiet "$ref" >/dev/null 2>&1 || true
        break
      fi
    done < <(git stash list --format='%gd %H')
    say "restored autostashed changes"
  else
    AUTOSTASH_FAILED=1
    warn "could not restore autostashed changes cleanly - they are kept in the stash (never cleared by --stashes), restore with: git stash apply ${sha:0:10}"
  fi
}
trap restore_autostash EXIT

if is_dirty && ((autostash)); then
  if ((dry_run)); then
    say "would autostash local changes"
  elif git stash push --quiet -m "flinch autostash"; then
    AUTOSTASH_SHA=$(git rev-parse --verify --quiet refs/stash)
    log_line "autostash $AUTOSTASH_SHA"
    say "autostashed local changes"
  else
    die "could not stash local changes"
  fi
fi

stay=0 # 1: the current branch stays checked out and is protected
if ((no_switch)); then
  stay=1
elif [[ $current != "$DEFAULT" ]]; then
  if is_dirty && ! ((dry_run && autostash)); then
    if ((dry_run)); then
      warn "working tree is dirty, a real run would abort (or use --no-switch / autostash)"
    else
      die "working tree is dirty - commit/stash your changes or use --no-switch"
    fi
  fi
  if [[ -z $current ]]; then
    warn "HEAD is detached at $(git rev-parse --short HEAD); recover later with: git switch --detach $(git rev-parse --short HEAD)"
  fi
  if ((dry_run)); then
    say "would switch to $DEFAULT"
  else
    git switch --quiet "$DEFAULT"
    say "switched to ${C_CYAN}$DEFAULT${C_OFF}"
    current=$DEFAULT
  fi
fi

if ((has_remote && !dry_run)) && [[ $current == "$DEFAULT" ]]; then
  if is_dirty; then
    warn "working tree is dirty, not pulling"
  elif ! git pull --ff-only --no-rebase --quiet; then
    warn "could not fast-forward $DEFAULT"
  fi
fi

if [[ -f .gitmodules ]] && ((!dry_run)); then
  git submodule update --init --recursive --quiet || warn "submodule update failed"
fi

# -------------------------------------------------------------- branches
if git show-ref --verify --quiet "refs/heads/$DEFAULT"; then
  DEFAULT_REF=$DEFAULT
elif git show-ref --verify --quiet "refs/remotes/origin/$DEFAULT"; then
  DEFAULT_REF=origin/$DEFAULT
else
  die "default branch '$DEFAULT' not found"
fi

declare -A MERGED=() SHA=() UPSTREAM=() WORKTREE=()
OPEN=()   # "branch<TAB>reason" of everything that survives
CAND=()
deleted=0

mark_merged() {
  local b
  while IFS= read -r b; do MERGED[$b]=1; done < <(git for-each-ref --merged="$1" --format='%(refname:short)' refs/heads)
}
mark_merged "$DEFAULT_REF"
if [[ $DEFAULT_REF == "$DEFAULT" ]] && git show-ref --verify --quiet "refs/remotes/origin/$DEFAULT"; then
  mark_merged "origin/$DEFAULT"
fi

US=$'\x1f'
declare -A TRACK=()
while IFS=$US read -r name wt upstream track sha _end; do
  SHA[$name]=$sha
  WORKTREE[$name]=$wt
  UPSTREAM[$name]=$upstream
  TRACK[$name]=$track
  CAND+=("$name")
done < <(git for-each-ref --format="%(refname:short)%1f%(worktreepath)%1f%(upstream:short)%1f%(upstream:track)%1f%(objectname:short)%1f." refs/heads)

# one line describing the state of a branch
describe() {
  local b=$1 unpushed last parts=()
  unpushed=$(git rev-list --count "$b" --not --remotes)
  if [[ -z ${UPSTREAM[$b]} ]]; then
    parts+=("${C_YELLOW}no upstream${C_OFF}")
  elif [[ ${TRACK[$b]} == "[gone]" ]]; then
    parts+=("${C_YELLOW}upstream gone (probably merged via squash/rebase)${C_OFF}")
  fi
  if ((unpushed > 0)); then
    parts+=("${C_RED}${unpushed} unpushed commit(s)${C_OFF}")
  else
    parts+=("${C_GREEN}everything pushed${C_OFF}")
  fi
  last=$(git log -1 --format='%cr: %s' "$b")
  local out="" p
  for p in "${parts[@]}"; do out+="$p | "; done
  printf '%s%s(%s) %s%s' "$out" "$C_DIM" "${SHA[$b]}" "$last" "$C_OFF"
}

delete_branch() {
  local b=$1 why=$2 full
  full=$(git rev-parse "$b")
  if ((dry_run)); then
    say "would delete ${C_CYAN}$b${C_OFF} ($why)"
    deleted=$((deleted + 1))
    return 0
  fi
  if git branch -D "$b" >/dev/null 2>&1; then
    log_line "deleted branch $b $full ($why)"
    say "deleted ${C_CYAN}$b${C_OFF} ($why)  ${C_DIM}restore: git branch $b ${full:0:10}${C_OFF}"
    deleted=$((deleted + 1))
  else
    OPEN+=("$b"$'\t'"could not be deleted")
  fi
}

ask_delete() { # 0 = delete, 1 = keep
  local b=$1 ans
  printf '\n%s%s%s\n  %s\n' "$C_CYAN" "$b" "$C_OFF" "$(describe "$b")"
  while true; do
    read -r -p "  delete? [y/N/a/q/l] " ans </dev/tty || ans=q
    case ${ans,,} in
      y | yes) return 0 ;;
      a | all)
        mode=yes
        return 0
        ;;
      q | quit)
        mode=no
        return 1
        ;;
      l | log) git --no-pager log --oneline --no-decorate -n 15 "$b" --not --remotes ;;
      "" | n | no) return 1 ;;
    esac
  done
}

# branches with an open PR/MR (one per line)
open_pr_branches() {
  local url
  url=$(git remote get-url origin 2>/dev/null) || return 0
  if [[ $url == *github.com* ]] && have gh; then
    timeout 20 gh pr list --state open --limit 200 --json headRefName --jq '.[].headRefName' 2>/dev/null || true
  elif have glab; then
    timeout 20 glab mr list --per-page 100 -F json 2>/dev/null |
      grep -o '"source_branch": *"[^"]*"' | sed 's/.*: *"\(.*\)"/\1/' || true
  fi
}

UNMERGED=()
for b in "${CAND[@]}"; do
  if keep_is_protected "$b"; then continue; fi
  wt=${WORKTREE[$b]}
  if [[ -n $wt ]] && { [[ $wt != "$TOP" ]] || ((stay)); }; then
    OPEN+=("$b"$'\t'"checked out in $wt")
    continue
  fi
  if [[ -n ${MERGED[$b]:-} ]]; then
    delete_branch "$b" "merged"
  else
    UNMERGED+=("$b")
  fi
done

if ((${#UNMERGED[@]})); then
  open_prs=""
  if ((pr_check && has_remote)); then open_prs=$(open_pr_branches); fi

  interactive=0
  if [[ -t 0 && -t 1 ]]; then interactive=1; fi
  if [[ $mode == ask ]] && ((!interactive)); then mode=no; fi

  for b in "${UNMERGED[@]}"; do
    if [[ -n $open_prs ]] && grep -Fxq -- "$b" <<<"$open_prs"; then
      OPEN+=("$b"$'\t'"has an open PR/MR")
      continue
    fi
    if ((dry_run)) && [[ $mode == ask ]]; then
      OPEN+=("$b"$'\t'"not merged (would ask)")
      continue
    fi
    case $mode in
      yes) delete_branch "$b" "not merged, forced" ;;
      no) OPEN+=("$b"$'\t'"not merged") ;;
      ask)
        if ask_delete "$b"; then
          delete_branch "$b" "not merged"
        else
          OPEN+=("$b"$'\t'"not merged")
        fi
        ;;
    esac
    # ask_delete may have switched the mode to yes ("all") or no ("quit")
  done
fi

# --------------------------------------------------------------- stashes
# put the autostashed changes back first, so --stashes cannot clear them
restore_autostash
stash_count=$(git stash list | wc -l)
if ((stashes && stash_count > 0 && AUTOSTASH_FAILED)); then
  warn "not clearing stashes: restoring your autostashed changes failed and they are still in the stash"
elif ((stashes && stash_count > 0)); then
  say ""
  git --no-pager stash list --format="%gd  %h  %cr  %gs"
  if ((dry_run)); then
    say "would clear $stash_count stash(es)"
  else
    while read -r hash line; do
      log_line "cleared stash $hash $line"
    done < <(git stash list --format="%H %gs")
    git stash clear
    say "cleared $stash_count stash(es) ${C_DIM}(shas in $LOG_FILE, restore: git stash store -m msg <sha>)${C_OFF}"
    stash_count=0
  fi
fi

# ---------------------------------------------------------------- prune
if ((!dry_run)); then
  git worktree prune
  git gc --auto --quiet || true
fi

# --------------------------------------------------------------- report
say ""
if ((${#OPEN[@]})); then
  say "${C_YELLOW}open branches (kept):${C_OFF}"
  for entry in "${OPEN[@]}"; do
    b=${entry%%$'\t'*}
    reason=${entry#*$'\t'}
    printf '  %s%-40s%s %s\n' "$C_CYAN" "$b" "$C_OFF" "$reason"
    printf '      %s\n' "$(describe "$b")"
  done
  say ""
fi
if ((stash_count > 0)); then say "$stash_count stash(es) remain (use --stashes to clear)"; fi
if ((dry_run)); then
  say "${C_GREEN}would delete $deleted branch(es)${C_OFF}, ${#OPEN[@]} stay open"
else
  say "${C_GREEN}deleted $deleted branch(es)${C_OFF}, ${#OPEN[@]} stay open"
fi
