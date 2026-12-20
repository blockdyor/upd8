#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -uo pipefail
export LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=https GIT_NO_REPLACE_OBJECTS=1
plugins="$HOME/.config/omarchy/plugins"
shopt -s nullglob
umask 077

# yay -Qua exits 1 with no output when there are no AUR upgrades.
# Keep diagnostics separate so a failed request never looks up to date.
aur_count() (
  local errors result rc
  errors=$(mktemp) || { echo -1; return; }
  trap 'rm -f -- "$errors"' EXIT
  result=$(timeout 60 yay -Qua 2>"$errors" | awk 'NF { n++ } END { print n+0 }')
  rc=$?
  if ((rc == 0)); then echo "$result"
  elif [[ $rc == 1 && $result == 0 && ! -s $errors ]]; then echo 0
  else echo -1
  fi
)

count() {
  local result rc
  result=$(timeout 60 "$@" 2>/dev/null | awk 'NF { n++ } END { print n+0 }')
  rc=$?
  if ((rc == 0)); then echo "$result"
  elif [[ $1 == checkupdates && $rc == 2 ]]; then echo 0
  else echo -1
  fi
}

gitp() {
  git --no-pager -c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.version=2 -C "$dir" "$@"
}

# Read only the tracked ref. Do not fetch code during scheduled checks.
remote_tip() {
  local ref=$1 line
  line=$(timeout 15 git -C "$dir" ls-remote --exit-code origin "$ref" 2>/dev/null) || return 1
  [[ ${line#*$'\t'} == "$ref" ]] || return 1
  tip=${line%%$'\t'*}
  [[ $tip =~ ^[0-9a-f]{40}$ ]]
}

identify() {
  id=${dir##*/}
  [[ $id =~ ^[a-zA-Z0-9._-]+$ && ! -L $dir ]] || return 1
  url=$(gitp remote get-url origin) || return 1
  [[ $url =~ ^https://github\.com/[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+$ ]] || return 1
  branch=$(gitp symbolic-ref --short HEAD) || return 1
  [[ $(gitp config --get "branch.$branch.remote") == origin ]] || return 1
  ref=$(gitp config --get "branch.$branch.merge") || return 1
  [[ $ref == refs/heads/* ]] && git check-ref-format "$ref" || return 1
  base=$(gitp rev-parse --verify HEAD) || return 1
  remote_tip "$ref"
}

check_plugins() {
  local n=0 dir
  for dir in "$plugins"/*; do
    [[ -e $dir/.git ]] || continue
    identify || { echo -1; return; }
    if [[ $tip != "$base" ]]; then ((n+=1)); fi
  done
  echo "$n"
}

clean() {
  local changes
  changes=$(gitp status --porcelain --ignored --untracked-files=normal) && [[ -z $changes ]]
}

inspect() (
  set -e
  printf '\n[upd8] %q\n' "${dir##*/}"
  identify || { echo 'Unavailable or unsupported origin / branch.'; exit 1; }
  printf '%s\nInstalled  %s\nUpstream   %s\n' "$url" "$base" "$tip"
  gitp status --short | cat -v | sed 's/^/  | /'
  [[ $base != "$tip" ]] || exit 0
  target=$tip
  timeout 60 git -C "$dir" -c core.hooksPath=/dev/null fetch --quiet --no-tags \
    --no-recurse-submodules origin "$ref" 2>&1 | cat -v | sed 's/^/  | /'
  [[ $(gitp rev-parse FETCH_HEAD) == "$target" ]] || { echo 'Remote changed. Retry.'; exit 1; }
  gitp merge-base --is-ancestor "$base" "$target" || { echo 'Diverged history. Refusing.'; exit 1; }
  gitp log --no-show-signature --format='%h %s' "$base..$target" | cat -v | sed 's/^/  | /'
  gitp diff --no-ext-diff --no-textconv --no-color --no-renames "$base" "$target" | cat -v | sed 's/^/  | /'
  if [[ $id == io.github.blockdyor.upd8 ]]; then echo 'Self-update disabled.'; exit 0; fi
  clean || { echo 'Local changes or extra files. Refusing.'; exit 1; }
  tree=$(gitp ls-tree -r "$target")
  if grep -qvE '^100(644|755) blob ' <<<"$tree"; then echo 'Unsupported file mode.'; exit 1; fi
  tmp=$(mktemp -d)
  trap 'rm -rf -- "$tmp"' EXIT
  # Use a private index so archive attributes cannot omit files from validation.
  export GIT_INDEX_FILE="$tmp/index"
  mkdir "$tmp/stage"
  gitp read-tree "$target"
  gitp checkout-index -a --prefix="$tmp/stage/"
  unset GIT_INDEX_FILE
  jq -e --arg id "$id" '.id == $id' "$tmp/stage/manifest.json" >/dev/null
  omarchy-plugin-validate "$tmp/stage" 2>&1 | cat -v | sed 's/^/  | /'
  printf '\nUnsandboxed code. No signature verification. Type %s to apply or Enter to skip: ' "${target:0:12}"
  read -r answer
  [[ $answer == "${target:0:12}" ]] || exit 0
  oldurl=$url oldbase=$base oldref=$ref oldbranch=$branch
  identify && clean && [[ $url == "$oldurl" && $ref == "$oldref" && $branch == "$oldbranch" &&
    $base == "$oldbase" && $tip == "$target" ]] || { echo 'State changed. Refusing.'; exit 1; }
  gitp merge --ff-only --no-edit "$target" 2>&1 | cat -v | sed 's/^/  | /'
  echo 'Applied. Reload plugins if needed.'
)

# The terminal detaches. Hold a lock only while its command is running,
# excluding the terminal's final "press any key" prompt.
launch() (
  set -e
  case $1 in
    system) args=(omarchy update) ;;
    flatpak) args=(flatpak update) ;;
    review) args=(bash "$0" review) ;;
    *) exit 2 ;;
  esac
  work=$(mktemp -d "${XDG_RUNTIME_DIR:?}/upd8.XXXXXXXX")
  trap 'rm -rf -- "$work"' EXIT
  # The positional parameters belong to the inner Bash process.
  # shellcheck disable=SC2016
  printf -v command '%q ' flock --close "$work/lock" bash -c \
    'touch "$1/started" && shift && exec "$@"' upd8 "$work" "${args[@]}"
  omarchy-launch-floating-terminal-with-presentation "$command" </dev/null >/dev/null 2>&1 &
  for _ in {1..300}; do
    if [[ -e $work/started ]]; then
      flock "$work/lock" true
      exit 0
    fi
    sleep 0.1
  done
  exit 1
)

case ${1:-} in
  launch) launch "${2:-}" ;;
  check)
    # Omarchy's own indicator can start at the same time. Keep its temporary
    # pacman database and lock independent of our refresh.
    export CHECKUPDATES_DB="${XDG_CACHE_HOME:-$HOME/.cache}/upd8/checkupdates"
    printf '%s %s %s %s\n' "$(count checkupdates --nocolor)" "$(aur_count)" \
      "$(count flatpak remote-ls --updates --columns=ref)" "$(check_plugins)"
    ;;
  review)
    for dir in "$plugins"/*; do
      [[ -e $dir/.git ]] || continue
      inspect
      # Keep inspect outside a conditional so Bash honors errexit during validation.
      # shellcheck disable=SC2181
      if (( $? != 0 )); then echo 'Skipped.'; fi
    done
    ;;
  *) echo 'Usage: upd8 check|review' >&2; exit 2 ;;
esac
