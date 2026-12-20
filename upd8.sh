#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -uo pipefail
# Keep scan restrictions local. The system updater needs the user's
# usual environment and file creation mask.
if [[ ${1:-} != launch && ${1:-} != session ]]; then
  export LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=https GIT_NO_REPLACE_OBJECTS=1
  export MISE_AUTO_INSTALL=false MISE_NOT_FOUND_AUTO_INSTALL=false MISE_YES=false
  umask 077
fi
# shellcheck source=providers.sh
source "$(dirname "$0")/providers.sh" || exit 1
self=io.github.blockdyor.upd8
plugins="$HOME/.config/omarchy/plugins"
shopt -s nullglob

cache="${XDG_CACHE_HOME:-$HOME/.cache}/upd8"
snapshot="$cache/results.json"

# Keep diagnostics out of the list. A failed source is different from zero.
packages() {
  local name=$1 rc
  shift
  timeout -k 3 60 "$@" </dev/null 2>"$work/error" | awk 'NF { print substr($0,1,240); if (++n > 5000) exit 1 }' > "$work/$name"
  rc=$?
  if ((rc == 0)); then return; fi
  if [[ $name == arch && $rc == 2 ]]; then return; fi
  if [[ $name == aur && $rc == 1 && ! -s $work/aur && ! -s $work/error ]]; then return; fi
  echo -1 > "$work/$name"
}

# Multiple bar instances can start together. Serialize and recheck freshness
# inside the lock. Only an explicit refresh bypasses the 12-hour window.
scan_updates() (
  mkdir -p "$cache" || exit 1
  exec 9>"$cache/scan.lock" || exit 1
  flock 9 || exit 1
  if [[ $1 == scheduled && -s $snapshot ]] &&
      jq -e '(.time | type) == "number" and .time <= now and .time > now-43200 and (.counts|length) == 4' "$snapshot" >/dev/null; then
    head -c 12582912 "$snapshot"
    exit
  fi
  work=$(mktemp -d "$cache/scan.XXXXXXXX") || exit 1
  trap 'rm -rf -- "$work"' EXIT
  export CHECKUPDATES_DB="$cache/checkupdates"
  packages arch checkupdates --nocolor
  packages aur yay -Qua
  packages flatpak flatpak remote-ls --updates --columns=application,version
  check_plugins > "$work/plugins"
  : > "$work/extra"
  if [[ ${2:-all} != core ]]; then check_providers > "$work/extra" || exit 1; fi
  jq -cn --slurpfile extra "$work/extra" --rawfile arch "$work/arch" --rawfile aur "$work/aur" \
      --rawfile flatpak "$work/flatpak" --rawfile plugins "$work/plugins" '
    def rows: split("\n") | map(select(length>0) | gsub("[[:cntrl:]\u202a-\u202e\u2066-\u2069]";" ") | sub(" -> ";" → "));
    [$arch,$aur,$flatpak] | map(rows) as $sources |
    ($plugins | rows | map(split(" "))) as $inventory |
    ($inventory | map(select(.[2] != "?" and .[1] != .[2]))) as $changed |
    {time:now|floor,
     counts: (($sources|map(if .==["-1"] then -1 else length end)) +
       [if any($inventory[]; .[2]=="?") then -1 else ($changed|length) end]),
     packages: ($sources|map(if .==["-1"] then [] else . end)),
     plugins: $inventory, extra: ($extra|add // {})}' > "$work/results" || exit 1
  mv "$work/results" "$snapshot" || exit 1
  # Only the process that performed the check may notify. Never cache this flag.
  jq -c '.fresh = true' "$snapshot"
)

# Reconcile the previous network result with local state only. Never advance
# its timestamp or treat a failed query as proof that an update succeeded.
cached() (
  local repo previous object
  export GIT_NO_LAZY_FETCH=1
  if [[ ! -s $snapshot ]]; then
    # Show which sources a first manual check would contact before it runs.
    for key in firmware mise uv npm brew snap; do
      [[ $key == firmware ]] || command -v "$key" >/dev/null || continue
      echo "$key"
    done | jq -Rc -s '{detected: (split("\n") | map(select(length>0)) | map({key:.,value:"unchecked"}) | from_entries)}'
    exit
  fi
  exec 9>"$cache/scan.lock" || exit 1
  flock 9 || exit 1
  if ! jq -e 'any(.counts[]; . > 0) or any(.plugins[]; .[1] != .[2]) or any(.extra[]?; type=="array" and length>0)' "$snapshot" >/dev/null; then
    head -c 12582912 "$snapshot"
    exit
  fi
  work=$(mktemp -d "$cache/local.XXXXXXXX") || exit 1
  trap 'rm -rf -- "$work"' EXIT
  : > "$work/done"

  if jq -e '.counts[0] > 0 or .counts[1] > 0' "$snapshot" >/dev/null &&
      [[ ! -e /var/lib/pacman/db.lck ]] && pacman -Q > "$work/local" 2>/dev/null; then
    # Compare only changed packages with Arch's version ordering.
    jq -r '.packages[:2][][]' "$snapshot" | awk '
      NR==FNR { installed[$1]=$2; next }
      NF==4 && $3=="→" && ($1 in installed) && installed[$1]!=$2 {
        print $1, installed[$1], $4
      }' "$work/local" - |
    while read -r name current target; do
      if [[ $current == "$target" || $(vercmp "$current" "$target") == 1 ]]; then
        printf '%s\n' "$name"
      fi
    done > "$work/done"
  fi
  : > "$work/apps"
  if jq -e '.counts[2] > 0' "$snapshot" >/dev/null; then
    flatpak list --columns=application,version 2>/dev/null | awk 'NF==2 {print $1, $2}' > "$work/apps" || : > "$work/apps"
  fi
  : > "$work/heads"
  while read -r id previous tip; do
    [[ $id =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ && $tip =~ ^[a-f0-9]{12}$ ]] || continue
    repo="$plugins/$id"
    [[ -e $repo/.git && ! -L $repo ]] || continue
    head=$(git -C "$repo" rev-parse --verify HEAD 2>/dev/null) || continue
    # Review can approve a newer commit than the one in the last scan.
    # Only clear a different tip if HEAD moved and contains that exact object.
    if [[ ${head:0:12} != "$tip" ]]; then
      [[ ${head:0:12} != "$previous" ]] || continue
      object=$(git -C "$repo" rev-parse --disambiguate="$tip" 2>/dev/null) || continue
      [[ $object =~ ^[a-f0-9]{40}$ ]] || continue
      git -C "$repo" merge-base --is-ancestor "$object" "$head" 2>/dev/null || continue
    fi
    printf '%s %s\n' "$id" "${head:0:12}" >> "$work/heads"
  done < <(jq -r '.plugins[] | select(.[1]!=.[2]) | @tsv' "$snapshot")

  : > "$work/versions"
  if [[ ${1:-all} != core ]]; then local_providers "$snapshot" > "$work/versions"; fi
  if [[ -s $work/done || -s $work/apps || -s $work/heads || -s $work/versions ]]; then
    jq -c --slurpfile versions "$work/versions" --rawfile completed "$work/done" --rawfile apps "$work/apps" --rawfile heads "$work/heads" '
      def remaining($list): ($list|split("\n")|INDEX(.)) as $seen |
        map(select($seen[split(" ")[0]] == null));
      ($versions | add) as $local |
      if $local then
        .extra |= with_entries(.key as $key | if $local[$key] then
          .value |= map(select($local[$key][.[0]][1] != .[2]))
        else . end)
      else . end |
      .packages[0] |= remaining($completed) |
      .packages[1] |= remaining($completed) |
      ($apps|split("\n")|INDEX(.)) as $installed |
      .packages[2] |= map(select($installed[.] == null)) |
      ($heads|split("\n")|map(select(length>0) | split(" "))|INDEX(.[0])) as $updated |
      .plugins |= map(if $updated[.[0]] then [.[0], $updated[.[0]][1], $updated[.[0]][1]] else . end) |
      .counts = [range(3) as $i | if .counts[$i]<0 then -1 else (.packages[$i]|length) end] +
        [if .counts[3]<0 then -1 else ([.plugins[] | select(.[1]!=.[2])]|length) end]
    ' "$snapshot" > "$work/result" && mv "$work/result" "$snapshot"
  fi
  head -c 12582912 "$snapshot"
)

gitp() {
  git --no-pager -c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.version=2 -C "$dir" "$@"
}

# Read only the tracked ref. Do not fetch code during scheduled checks.
remote_tip() {
  local ref=$1 line
  line=$(timeout 15 git -C "$dir" -c credential.helper= -c http.followRedirects=false ls-remote --exit-code origin "$ref" 2>/dev/null) || return 1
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
  # Apply the same origin policy to scans and reviews before contacting GitHub.
  if [[ $id == "$self" && ( ${url%.git} != https://github.com/blockdyor/upd8 ||
      $branch != main || $ref != refs/heads/main ) ]]; then
    echo 'Self-update requires the official upd8 repository on main.' >&2
    return 1
  fi
  base=$(gitp rev-parse --verify HEAD) || return 1
  remote_tip "$ref"
}

check_plugins() {
  local dir
  for dir in "$plugins"/*; do
    [[ -e $dir/.git ]] || continue
    if identify 2>/dev/null; then
      printf '%s %s %s\n' "$id" "${base:0:12}" "${tip:0:12}"
    elif [[ $id =~ ^[a-zA-Z0-9._-]+$ ]]; then
      printf '%s ? ?\n' "$id"
    fi
  done
}

clean() {
  local changes
  changes=$(gitp status --porcelain --ignored --untracked-files=normal) && [[ -z $changes ]]
}

# Prefix untrusted lines and strip terminal and directional controls without
# turning ordinary UTF-8 (including version arrows and icons) into byte escapes.
review_output() {
  jq -Rr '"  | " + (gsub("\t";"    ") | gsub("[[:cntrl:]\u0080-\u009f\u2028-\u202e\u2066-\u2069]";"<control>"))'
}

# reloadPlugins is asynchronous and can reuse cached QML. Check the version
# reported by the running widget before declaring a self-update complete.
widget_ready() {
  local running
  for _ in {1..20}; do
    sleep 0.2
    if running=$(OMARCHY_SHELL_IPC_TIMEOUT=0.5s omarchy-shell "$self" version 2>/dev/null) &&
        [[ $running == "$1" ]]; then
      printf 'Bar is running upd8 v%s.\n' "$running"
      return 0
    fi
  done
  return 1
}

refresh_widget() {
  if omarchy-shell shell reloadPlugins >/dev/null && widget_ready "$1"; then return 0; fi
  echo 'Restarting the Omarchy shell to load the new widget…'
  if omarchy restart shell && widget_ready "$1"; then return 0; fi
  echo 'Files installed, but the new widget could not be confirmed. Check the bar and run omarchy restart shell.'
  return 1
}

inspect() (
  set -e
  printf '\n[upd8] %q\n' "${dir##*/}"
  identify || { echo 'Unavailable or unsupported origin / branch.'; exit 1; }
  [[ $base != "$tip" ]] || { echo "Up to date."; exit 0; }
  target=$tip
  printf '%s  %s → %s\n' "$url" "${base:0:12}" "${target:0:12}"
  gitp status --short | review_output
  timeout 60 git -C "$dir" -c credential.helper= -c http.followRedirects=false -c core.hooksPath=/dev/null fetch --quiet --no-tags \
    --no-recurse-submodules origin "$ref" 2>&1 | review_output
  [[ $(gitp rev-parse FETCH_HEAD) == "$target" ]] || { echo 'Remote changed. Retry.'; exit 1; }
  gitp merge-base --is-ancestor "$base" "$target" || { echo 'Diverged history. Refusing.'; exit 1; }
  diff_args=(--no-ext-diff --no-textconv --no-color --no-renames)
  gitp diff "${diff_args[@]}" --shortstat "$base" "$target" | review_output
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
  jq -se --arg id "$id" 'length == 1 and .[0].id == $id' "$tmp/stage/manifest.json" >/dev/null 2>&1 ||
    { echo 'Invalid manifest or plugin ID mismatch. Refusing.'; exit 1; }
  omarchy-plugin-validate "$tmp/stage" 2>&1 | review_output
  label=$id
  if [[ $id == "$self" ]]; then
    # Only a short, printable version label may be echoed from the IPC query.
    version=$(jq -er '.version | select(type=="string" and length>0 and length<=64
      and (test("[^a-zA-Z0-9.+_-]") | not))' "$tmp/stage/manifest.json") ||
      { echo 'Invalid upd8 version. Refusing.'; exit 1; }
    for file in upd8.sh providers.sh; do
      if [[ ! -f $tmp/stage/$file ]] || ! bash -n "$tmp/stage/$file" 2>/dev/null; then
        echo "Missing or invalid $file. Refusing."
        exit 1
      fi
    done
    label="upd8 to v$version"
    echo 'The bar will reload. Omarchy may restart the shell.'
  fi
  echo 'Plugins run as your user. Signatures are not verified.'
  # Approval applies only to the pinned target, even after viewing the diff.
  while true; do
    printf 'Update %s? [y/N] (d for diff) ' "$label"
    IFS= read -r answer || { echo 'Input closed. No update applied.'; exit 1; }
    case ${answer,,} in
      y|yes) break ;;
      ''|n|no) echo 'Skipped. Update still pending.'; exit 0 ;;
      d)
        printf '\nInstalled  %s\nUpstream   %s\n' "$base" "$target"
        gitp log -3 --no-show-signature --format='%h %s' "$base..$target" | cut -c1-120 | review_output
        gitp diff "${diff_args[@]}" "$base" "$target" | review_output
        ;;
      *) echo 'Unrecognized answer. No update applied.'; exit 1 ;;
    esac
  done
  oldurl=$url oldbase=$base oldref=$ref oldbranch=$branch
  identify && clean && [[ $url == "$oldurl" && $ref == "$oldref" && $branch == "$oldbranch" &&
    $base == "$oldbase" && $tip == "$target" ]] || { echo 'State changed. Refusing.'; exit 1; }
  gitp merge --quiet --ff-only --no-edit --no-overwrite-ignore "$target" 2>&1 | review_output
  [[ $(gitp rev-parse --verify HEAD) == "$target" ]] || { echo 'Unexpected installed commit.'; exit 1; }
  if [[ $id == "$self" ]]; then
    echo 'Refreshing the bar…'
    # Do not let a newly started desktop shell inherit the review lock.
    refresh_widget "$version" 8<&-
  else
    printf 'Applied %s at %s.\n' "$id" "${target:0:12}"
  fi
)

# System, Flatpak, plugins, mise, uv, npm, Homebrew, Snap, firmware.
valid_plan() {
  [[ -n $1 && $1 =~ ^s?f?p?m?u?n?b?a?w?$ ]]
}

# The terminal detaches. Hold a lock only while its command is running,
# excluding the terminal's final "press any key" prompt.
launch() (
  set -e
  valid_plan "$1" || exit 2
  work=$(mktemp -d "${XDG_RUNTIME_DIR:?}/upd8.XXXXXXXX")
  trap 'rm -rf -- "$work"' EXIT
  # Keep the running terminal session on the code it started with, even
  # when it replaces upd8 before the remaining package manager prompts.
  script=$(realpath "$0")
  if [[ $1 == *p* ]]; then
    cp -- "$script" "${script%/*}/providers.sh" "$work/"
    script="$work/upd8.sh"
  fi
  args=(bash "$script" session "$1")
  # The positional parameters belong to the inner Bash process.
  # shellcheck disable=SC2016
  printf -v command '%q ' flock --close "$work/lock" bash -c \
    'state=$1; shift; touch "$state/started" || exit 1; "$@"; rc=$?; echo "$rc" > "$state/status"; exit "$rc"' upd8 "$work" "${args[@]}"
  omarchy-launch-floating-terminal-with-presentation "$command" </dev/null >/dev/null 2>&1 &
  for _ in {1..300}; do
    if [[ -e $work/started ]]; then
      flock "$work/lock" true
      [[ -f $work/status && $(<"$work/status") == 0 ]] || exit 3
      exit 0
    fi
    sleep 0.1
  done
  exit 1
)

case ${1:-} in
  launch) launch "${2:-}" ;;
  session)
    plan=${2:-}
    valid_plan "$plan" || exit 2
    # Stay out of project directories. Omarchy already runs mise during a
    # system update, so don't ask for a second mise update in that case.
    script=$(realpath "$0") || exit 1
    cd "$HOME" || exit 1
    # Omarchy can offer to reboot during a kernel update.
    if [[ $plan == *p* ]]; then bash "$script" review || exit $?; fi
    if [[ $plan == *s* ]]; then review_command omarchy update || exit $?; fi
    if [[ $plan == *f* ]]; then review_command flatpak update || exit $?; fi
    if [[ $plan == *m* ]]; then review_command mise upgrade --global || exit $?; fi
    if [[ $plan == *u* || $plan == *n* ]]; then
      echo 'upd8 counts top-level tools and packages. Their managers also list dependency changes.'
    fi
    if [[ $plan == *u* ]]; then review_command uv tool upgrade --all || exit $?; fi
    if [[ $plan == *n* ]]; then review_command npm update --global || exit $?; fi
    if [[ $plan == *b* ]]; then review_command brew upgrade || exit $?; fi
    if [[ $plan == *a* ]]; then review_command snap refresh || exit $?; fi
    if [[ $plan == *w* ]]; then
      echo 'Firmware can require AC power and a reboot. Review the devices and vendor instructions.'
      review_command omarchy update firmware || exit $?
    fi
    ;;
  cached) cached "${2:-all}" ;;
  scheduled|refresh) scan_updates "$1" "${2:-all}" ;;
  check) scan_updates refresh | jq -r '.counts|join(" ")' ;;
  review)
    # A bar reload or another monitor may launch a second terminal. Never
    # let two upd8 sessions approve or apply changes to the same plugins.
    [[ -d $plugins ]] || exit 0
    exec 8<"$plugins" || exit 1
    flock -n 8 || { echo 'Plugin review already in progress.'; exit 1; }
    review_rc=0
    for dir in "$plugins"/*; do
      [[ -e $dir/.git ]] || continue
      inspect
      # Keep inspect outside a conditional so Bash honors errexit during validation.
      # shellcheck disable=SC2181
      if (( $? != 0 )); then
        echo 'Plugin review failed. Check the message above.'
        review_rc=1
      fi
    done
    exit "$review_rc"
    ;;
  *) echo 'Usage: upd8.sh check|cached|scheduled|refresh|review' >&2; exit 2 ;;
esac
