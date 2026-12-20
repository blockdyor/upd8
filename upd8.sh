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

inspect() {
  local id url branch ref base tip target tree version='' file
  identify || { printf 'Unavailable or unsupported plugin: %q\n' "${dir##*/}"; exit 1; }
  [[ $base != "$tip" ]] || return 0
  printf '\n[upd8] %s\n' "$id"
  target=$tip
  printf '%s  %s → %s\n' "$url" "${base:0:12}" "${target:0:12}"
  gitp status --short | review_output
  timeout 60 git -C "$dir" -c credential.helper= -c http.followRedirects=false -c core.hooksPath=/dev/null fetch --quiet --no-tags \
    --no-recurse-submodules origin "$ref" 2>&1 | review_output
  [[ $(gitp rev-parse FETCH_HEAD) == "$target" ]] || { echo 'Remote changed. Retry.'; exit 1; }
  gitp merge-base --is-ancestor "$base" "$target" || { echo 'Diverged history. Refusing.'; exit 1; }
  gitp diff "${diff_args[@]}" --shortstat "$base" "$target" | review_output
  clean || { echo 'Local changes or extra files. Refusing.'; exit 1; }
  tree=$(gitp ls-tree -r "$target")
  if grep -qvE '^100(644|755) blob ' <<<"$tree"; then echo 'Unsupported file mode.'; exit 1; fi
  local tmp="$staging/$id"
  mkdir "$tmp"
  # Use a private index so archive attributes cannot omit files from validation.
  export GIT_INDEX_FILE="$tmp/index"
  mkdir "$tmp/stage"
  gitp read-tree "$target"
  gitp checkout-index -a --prefix="$tmp/stage/"
  unset GIT_INDEX_FILE
  jq -se --arg id "$id" 'length == 1 and .[0].id == $id' "$tmp/stage/manifest.json" >/dev/null 2>&1 ||
    { echo 'Invalid manifest or plugin ID mismatch. Refusing.'; exit 1; }
  omarchy-plugin-validate "$tmp/stage" 2>&1 | review_output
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
    echo "upd8 v$version"
    echo 'The bar will reload. Omarchy may restart the shell.'
  fi
  # Keep the full pins in memory from review through approval.
  pending+=("$id")
  bases[$id]=$base
  targets[$id]=$target
  urls[$id]=$url
  refs[$id]=$ref
  branches[$id]=$branch
  versions[$id]=$version
}

show_diffs() {
  local id dir base target
  for id in "${pending[@]}"; do
    dir="$plugins/$id"
    base=${bases[$id]}
    target=${targets[$id]}
    printf '\n[upd8] %s\nInstalled  %s\nUpstream   %s\n' "$id" "$base" "$target"
    gitp log -3 --no-show-signature --format='%h %s' "$base..$target" | cut -c1-120 | review_output
    gitp diff "${diff_args[@]}" "$base" "$target" | review_output
  done
}

apply_plugin() {
  local expected=$1 dir="$plugins/$1" target=${targets[$1]}
  local id url branch ref base tip
  identify && clean && [[ $id == "$expected" && $url == "${urls[$expected]}" &&
    $ref == "${refs[$expected]}" && $branch == "${branches[$expected]}" &&
    $base == "${bases[$expected]}" && $tip == "$target" ]] ||
    { echo 'State changed. Refusing. Check and review again.'; exit 1; }
  gitp merge --quiet --ff-only --no-edit --no-overwrite-ignore "$target" 2>&1 | review_output
  [[ $(gitp rev-parse --verify HEAD) == "$target" ]] || { echo 'Unexpected installed commit.'; exit 1; }
  if [[ $id == "$self" ]]; then
    echo 'Refreshing the bar…'
    # Do not let a newly started desktop shell inherit the review lock.
    refresh_widget "${versions[$id]}" 8<&-
  else
    printf 'Applied %s at %s.\n' "$id" "${target:0:12}"
  fi
}

# Run under session's errexit, never as the condition of an if or ||.
# Git restrictions are local to review and must not affect system commands.
review_plan() {
  local -x LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=https GIT_NO_REPLACE_OBJECTS=1
  local dir id answer start="Enter to start" hint='' saved_mask
  local -a pending=() diff_args=(--no-ext-diff --no-textconv --no-color --no-renames)
  local -A bases targets urls refs branches versions
  saved_mask=$(umask)
  umask 077
  if [[ $plan == *p* ]]; then
    staging=$(mktemp -d)
    trap 'rm -rf -- "$staging"' EXIT
    for dir in "$plugins"/*; do
      [[ -e $dir/.git ]] || continue
      inspect
    done
    if (( ${#pending[@]} )); then
      echo 'Plugins run as your user. Signatures are not verified.'
      hint=' · d for diffs'
    elif [[ $plan == p || $plan == pi ]]; then
      echo 'No pending plugin updates.'
      plan=${plan/p/}
      [[ -n $plan ]] || exit 0
    fi
  fi
  if [[ $plan == i ]]; then
    start='Enter to install fwupd and check devices'
  elif [[ $plan == *i ]]; then
    hint+=' · i to start with fwupd setup'
  fi
  while true; do
    printf '\n[upd8] Update plan\n'
    for id in "${pending[@]}"; do
      printf '  %s → %.12s\n' "$id" "${targets[$id]}"
    done
    provider_commands "$plan" show "$install_efi"
    if [[ $plan == *[sfmunbaw]* ]]; then
      echo 'Package managers may also update dependencies or other packages.'
    fi
    if [[ $plan == *w* ]]; then
      echo 'Firmware will update all eligible devices. Connect AC power. A reboot may be needed.'
    fi
    if [[ $plan == *i ]]; then
      if [[ $plan == i ]]; then echo 'Firmware setup'; else echo 'Optional firmware setup (i)'; fi
      echo '  omarchy pkg add fwupd'
      echo '  fwupdmgr refresh · fwupdmgr get-updates'
      echo 'New firmware waits for your next review.'
    fi
    printf '\n%s%s · n to cancel  ' "$start" "$hint"
    IFS= read -r answer || { echo 'Input closed. No updates started.'; exit 1; }
    printf '\n'
    case ${answer,,} in
      ''|y|yes)
        if [[ $plan == i ]]; then setup=true; fi
        break ;;
      i) if [[ $plan == *i ]]; then setup=true; break; fi ;;
      n|no|q) echo 'Cancelled. No updates started.'; exit 0 ;;
      d) if (( ${#pending[@]} )); then show_diffs; continue; fi ;;
    esac
    echo 'Unrecognized answer. No updates started.'
    exit 1
  done
  for id in "${pending[@]}"; do apply_plugin "$id"; done
  umask "$saved_mask"
}

# Setup never flashes a newly discovered release. Recheck just firmware,
# leaving other results and the scheduled full check time unchanged.
setup_firmware() (
  step run omarchy pkg add fwupd
  command -v fwupdmgr >/dev/null || { echo 'fwupdmgr still missing. Check the installation.'; exit 1; }
  umask 077
  export LC_ALL=C
  local result
  result=$(check_providers firmware)
  exec 9>"$cache/scan.lock"
  flock 9
  if [[ -s $snapshot ]] && jq -e '.extra.firmware=="missing"' "$snapshot" >/dev/null; then
    updated=$(mktemp "$cache/firmware.XXXXXXXX")
    trap 'rm -f -- "$updated"' EXIT
    jq -c --slurpfile result /dev/stdin '.extra.firmware=$result[0].firmware' "$snapshot" <<<"$result" > "$updated"
    mv "$updated" "$snapshot"
  fi
  jq -r '.firmware |
    if .==null then "Firmware check failed. Try Check again."
    elif .=="unsupported" then "No supported devices found."
    elif .==[] then "Supported devices are up to date."
    else "Devices with firmware updates: \(length). Open Review to inspect them." end' <<<"$result"
)

session() (
  set -e
  local plan=$1 install_efi=false setup=false
  valid_plan "$plan" || exit 2
  cd "$HOME"
  (umask 077; mkdir -p "$cache")
  exec 8<"$cache"
  flock -n 8 || { echo 'Update already in progress.'; exit 1; }
  if [[ -d /sys/firmware/efi && -f /usr/lib/fwupd/efi/fwupdx64.efi ]]; then install_efi=true; fi
  if [[ $plan == *i ]] && command -v fwupdmgr >/dev/null; then
    echo 'fwupd is already installed. Use Check to refresh device support.'
    plan=${plan%i}
    [[ -n $plan ]] || exit 0
  fi
  # A restarted shell or package manager must not inherit the session lock.
  review_plan
  provider_commands "$plan" run "$install_efi" 8<&-
  if [[ $setup == true ]]; then setup_firmware 8<&-; fi
)

# System, Flatpak, plugins, mise, uv, npm, Homebrew, Snap, firmware update or optional setup.
valid_plan() {
  [[ -n $1 && $1 =~ ^s?f?p?m?u?n?b?a?[wi]?$ ]]
}

# The terminal detaches. Hold a lock only while its command is running,
# excluding the terminal's final "press any key" prompt.
launch() (
  set -e
  valid_plan "$1" || exit 2
  work=$(mktemp -d "${XDG_RUNTIME_DIR:?}/upd8.XXXXXXXX")
  trap 'rm -rf -- "$work"' EXIT
  # Keep the running terminal session on the code it started with, even
  # when it replaces upd8 before the remaining package updates.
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
  session) session "${2:-}" ;;
  review) session p ;;
  cached) cached "${2:-all}" ;;
  scheduled|refresh) scan_updates "$1" "${2:-all}" ;;
  check) scan_updates refresh | jq -r '.counts|join(" ")' ;;
  *) echo 'Usage: upd8.sh check|cached|scheduled|refresh|review' >&2; exit 2 ;;
esac
