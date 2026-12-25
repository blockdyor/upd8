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
plugin_root=$(cd -- "$(dirname "$0")" && pwd -P) || exit 1
# shellcheck source=providers.sh
source "$plugin_root/providers.sh" || exit 1
self=io.github.blockdyor.upd8
plugins="$HOME/.config/omarchy/plugins"
shopt -s nullglob

cache="${XDG_CACHE_HOME:-$HOME/.cache}/upd8"
snapshot="$cache/results.json"

# Cache files are private to the desktop user. Check the directory before
# opening the lock, and never follow a link at a managed cache path.
private_cache() {
  [[ $cache == /* && ! -L $cache ]] || return 1
  (umask 077; mkdir -p -- "$cache") || return 1
  [[ -d $cache && -O $cache && ! -L $cache/checkupdates ]] || return 1
  chmod 700 -- "$cache" || return 1
  local path
  for path in "$snapshot" "$cache/scan.lock"; do
    [[ ! -L $path && ( ! -e $path || ( -f $path && -O $path ) ) ]] || return 1
  done
}

scan_lock() {
  private_cache || return 1
  exec 9>>"$cache/scan.lock" || return 1
  flock -w 120 9
}

valid_snapshot() {
  [[ -s $snapshot && $(stat -c %s -- "$snapshot") -le 12582912 ]] || return 1
  jq -se '
    length == 1 and (.[0] |
      type == "object" and (has("fresh") or has("detected") | not) and
      (.time|type=="number" and .>0 and .<=now and .==floor) and
      (.counts|type=="array" and length==4 and all(.[];type=="number" and .>=-1 and .<=100000 and .==floor)) and
      (.packages|type=="array" and length==3 and all(.[];type=="array" and length<=5000 and
        all(.[];type=="string" and length<=240))) and
      (.plugins|type=="array" and length<=1000 and all(.[];type=="array" and length==3 and
        all(.[];type=="string" and length<=255))) and
      ((.extra // {})|type=="object" and (keys - ["firmware","mise","uv","npm","brew","snap"]|length)==0)
    )' "$snapshot" >/dev/null 2>&1
}

# Keep only the presence of yay diagnostics. Bound both raw output and
# record count before any response reaches the widget.
packages() {
  local name=$1 rc
  shift
  probe "$@" 2>"$work/error" | awk 'NF { print substr($0,1,240); if (++n > 5000) exit 1 }' > "$work/$name"
  rc=$?
  if ((rc == 0)); then return; fi
  if [[ $name == arch && $rc == 2 && ! -s $work/$name ]]; then return; fi
  if [[ $name == aur && $rc == 1 && ! -s $work/$name && ! -s $work/error ]]; then return; fi
  echo -1 > "$work/$name"
}

# Multiple bar instances can start together. Serialize and recheck freshness
# inside the lock. Only an explicit refresh bypasses the 12-hour window.
scan_updates() (
  scan_lock || exit 1
  if [[ $1 == scheduled ]] && valid_snapshot &&
      jq -e '(.time | type) == "number" and .time <= now and .time > now-43200 and (.counts|length) == 4' "$snapshot" >/dev/null; then
    show_snapshot "${2:-all}"
    exit
  fi
  work=$(mktemp -d "$cache/scan.XXXXXXXX") || exit 1
  trap 'rm -rf -- "$work"' EXIT
  export CHECKUPDATES_DB="$cache/checkupdates"
  packages arch checkupdates --nocolor 9>&-
  packages aur yay -Qua 9>&-
  packages flatpak flatpak remote-ls --updates --columns=ref,commit,version 9>&-
  check_plugins 9>&- > "$work/plugins"
  : > "$work/extra"
  if [[ ${2:-all} != core ]]; then check_providers 9>&- > "$work/extra" || exit 1; fi
  jq -cn --slurpfile extra "$work/extra" --rawfile arch "$work/arch" --rawfile aur "$work/aur" \
      --rawfile flatpak "$work/flatpak" --rawfile plugins "$work/plugins" '
    def rows: split("\n") | map(select(length>0) | gsub("[[:cntrl:]\u0080-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]";" ") | sub(" -> ";" → "));
    [$arch,$aur,$flatpak] | map(rows) as $sources |
    ($plugins | rows | map(split(" "))) as $inventory |
    ($inventory | map(select(.[2] != "?" and .[1] != .[2]))) as $changed |
    {time:now|floor,
     counts: (($sources|map(if .==["-1"] then -1 else length end)) +
       [if any($inventory[]; .[2]=="?") then -1 else ($changed|length) end]),
     packages: ($sources|map(if .==["-1"] then [] else . end)),
     plugins: $inventory, extra: ($extra|add // {})}' > "$work/results" || exit 1
  [[ $(stat -c %s "$work/results") -le 12582912 ]] || exit 1
  mv -T "$work/results" "$snapshot" || exit 1
  # Only the process that performed the check may notify. Never cache this flag.
  jq -c '.fresh = true' "$snapshot"
)

# Discover optional clients locally so changing scope shows the commands
# before contacting any new registries. Do not write detection to the cache.
detected_providers() {
  local key
  for key in firmware mise uv npm brew snap; do
    [[ $key == firmware ]] || command -v "$key" >/dev/null || continue
    if [[ $key == npm ]]; then npm_writable || [[ $? != 2 ]] || continue; fi
    echo "$key"
  done | jq -Rcs 'split("\n") | map(select(length>0)) | map({key:.,value:"unchecked"}) | from_entries'
}

show_snapshot() {
  if [[ $1 == core ]]; then cat "$snapshot"; return; fi
  local detected
  detected=$(detected_providers) || return 1
  jq -c --argjson detected "$detected" '.extra = ($detected + (.extra // {})) | if $detected.npm then . else del(.extra.npm) end' "$snapshot"
}

# Reconcile the previous network result with local state only. Never advance
# its timestamp or treat a failed query as proof that an update succeeded.
cached() (
  local repo previous object
  export GIT_NO_LAZY_FETCH=1
  scan_lock || exit 1
  if ! valid_snapshot; then
    detected_providers | jq -c '{detected:.}'
    exit
  fi
  if ! jq -e 'any(.counts[]; . > 0) or any(.plugins[]; .[1] != .[2]) or any(.extra[]?; type=="array" and length>0)' "$snapshot" >/dev/null; then
    show_snapshot "${1:-all}"
    exit
  fi
  work=$(mktemp -d "$cache/local.XXXXXXXX") || exit 1
  trap 'rm -rf -- "$work"' EXIT
  : > "$work/done"

  if jq -e '.counts[0] > 0 or .counts[1] > 0' "$snapshot" >/dev/null &&
      [[ ! -e /var/lib/pacman/db.lck ]] && timeout -k 3 30 pacman -Q 9>&- > "$work/local" 2>/dev/null; then
    # Compare only changed packages with Arch's version ordering.
    jq -r '.packages[:2][][]' "$snapshot" | awk '
      NR==FNR { installed[$1]=$2; next }
      NF>=4 && $3=="→" && ($1 in installed) && installed[$1]!=$2 {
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
    # Display versions can be reused. Match the deployed commit of a
    # unique ref and retain legacy or ambiguous offers until a fresh scan.
    probe flatpak list --columns=ref,active 9>&- 2>/dev/null | awk -F '\t' '
      {count[$1]++; active[$1]=$2}
      END {for (ref in count) if (count[ref]==1 && ref~/\// && length(active[ref])>=12 &&
        active[ref]~/^[0-9a-f]+$/) print ref,active[ref]}' > "$work/apps" || : > "$work/apps"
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
  if [[ ${1:-all} != core ]]; then local_providers "$snapshot" 9>&- > "$work/versions"; fi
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
      .packages[2] |= map(select($installed[split(" ")[:2] | join(" ")] == null)) |
      ($heads|split("\n")|map(select(length>0) | split(" "))|INDEX(.[0])) as $updated |
      .plugins |= map(if $updated[.[0]] then [.[0], $updated[.[0]][1], $updated[.[0]][1]] else . end) |
      .counts = [range(3) as $i | if .counts[$i]<0 then -1 else (.packages[$i]|length) end] +
        [if .counts[3]<0 then -1 else ([.plugins[] | select(.[1]!=.[2])]|length) end]
    ' "$snapshot" > "$work/result" && mv "$work/result" "$snapshot"
  fi
  show_snapshot "${1:-all}"
)

gitp() {
  GIT_NO_LAZY_FETCH=1 git --no-pager -c core.hooksPath=/dev/null -c core.fsmonitor=false \
    -c protocol.version=2 -C "$dir" "$@"
}

# Public refs only. Never prompt for credentials, forward extra headers or
# follow a redirect. Do not let a network command consume approval input.
remote_git() {
  local limit=$1
  shift
  GIT_ASKPASS=/bin/false GIT_TERMINAL_PROMPT=0 timeout -k 3 "$limit" env -u GIT_SSL_NO_VERIFY git -C "$dir" \
    -c credential.helper= -c http.extraHeader= -c http.followRedirects=false \
    -c http.sslVerify=true -c core.hooksPath=/dev/null -c core.fsmonitor=false \
    -c fetch.fsckObjects=true -c fetch.recurseSubmodules=false "$@" </dev/null
}

# Read only the tracked ref. Do not fetch code during scheduled checks.
remote_tip() {
  local ref=$1 line
  line=$(remote_git 15 ls-remote --exit-code origin "$ref" 2>/dev/null) || return 1
  [[ ${line#*$'\t'} == "$ref" ]] || return 1
  tip=${line%%$'\t'*}
  [[ $tip =~ ^[0-9a-f]{40}$ ]]
}

identify() {
  id=${dir##*/}
  [[ $id =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,254}$ && ! -L $dir && ! -L $dir/.git ]] || return 1
  [[ $(gitp rev-parse --show-toplevel) == "$(cd "$dir" && pwd -P)" ]] || return 1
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
  base=$(gitp rev-parse --verify HEAD) && [[ $base =~ ^[0-9a-f]{40}$ ]] || return 1
  remote_tip "$ref"
}

check_plugins() {
  local dir
  for dir in "$plugins"/*; do
    [[ -e $dir/.git ]] || continue
    if identify 2>/dev/null; then
      printf '%s %s %s\n' "$id" "${base:0:12}" "${tip:0:12}"
    elif [[ $id =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,254}$ ]]; then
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
  jq -Rr '"  | " + (gsub("\t";"    ") | gsub("[[:cntrl:]\u0080-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]";"<control>"))'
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

# Only the already installed key can authorize a replacement. A hosting
# service merge is acceptable when it carries exactly the signed tree.
signed_by_maintainer() {
  local status
  status=$(gitp -c gpg.openpgp.program=/usr/bin/gpg -c gpg.program=/usr/bin/gpg \
    -c gpg.ssh.program=/bin/false -c gpg.x509.program=/bin/false \
    verify-commit --raw "$1" 2>&1) || return 1
  awk -v pin="$signer" '
    $1=="[GNUPG:]" && $2=="VALIDSIG" { valid++; if ($3==pin) matched=1 }
    $1=="[GNUPG:]" && $2~/^(BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|KEYREVOKED|KEYEXPIRED|SIGEXPIRED)$/ { bad=1 }
    END { exit !(valid==1 && matched && !bad) }
  ' <<<"$status"
}

verify_self() (
  local signer=3A2DB34D4BD35CC748B39C4FDE1B2E67A76023A1
  local previous_head=$1 candidate=$2 first signed extra parents merge_tree signed_tree
  export GNUPGHOME="$staging/gnupg"
  mkdir -m 700 "$GNUPGHOME"
  printf '%s\n' no-auto-key-retrieve no-auto-check-trustdb > "$GNUPGHOME/gpg.conf"
  /usr/bin/gpg --batch --no-autostart --import "$plugin_root/maintainer.asc" >/dev/null 2>&1 ||
    { echo 'Cannot load the installed upd8 public key. Refusing.'; exit 1; }
  if signed_by_maintainer "$candidate"; then
    echo 'Verified upd8 maintainer signature.'
    exit 0
  fi
  parents=$(gitp show -s --no-show-signature --format=%P "$candidate")
  read -r first signed extra <<<"$parents"
  if [[ -n $signed && -z $extra && $first != "$signed" ]] &&
      gitp merge-base --is-ancestor "$previous_head" "$first" &&
      gitp merge-base --is-ancestor "$first" "$signed" &&
      merge_tree=$(gitp rev-parse --verify "$candidate^{tree}") &&
      signed_tree=$(gitp rev-parse --verify "$signed^{tree}") && [[ $merge_tree == "$signed_tree" ]] &&
      signed_by_maintainer "$signed"; then
    printf 'Verified upd8 tree against signed commit %.12s.\n' "$signed"
    exit 0
  fi
  echo 'Could not verify the upd8 maintainer signature. Refusing.'
  exit 1
)

inspect() {
  local id url branch ref base tip target tree version='' file
  identify || { printf 'Unavailable or unsupported plugin: %q\n' "${dir##*/}"; exit 1; }
  [[ $base != "$tip" ]] || return 0
  printf '\n[upd8] %s\n' "$id"
  target=$tip
  printf '%s  %s → %s\n' "$url" "${base:0:12}" "${target:0:12}"
  gitp status --short | review_output
  remote_git 60 fetch --quiet --no-auto-maintenance --no-tags \
    --no-recurse-submodules origin "$ref" 2>&1 | review_output
  [[ $(gitp rev-parse FETCH_HEAD) == "$target" ]] || { echo 'Remote changed. Retry.'; exit 1; }
  gitp merge-base --is-ancestor "$base" "$target" || { echo 'Diverged history. Refusing.'; exit 1; }
  if [[ $id == "$self" ]]; then verify_self "$base" "$target"; fi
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
    [[ -s $tmp/stage/maintainer.asc ]] || { echo 'Missing upd8 public key. Refusing.'; exit 1; }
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
    self_version=${versions[$id]}
  else
    printf 'Applied %s at %s.\n' "$id" "${target:0:12}"
  fi
}

# Only the explicit password-required result qualifies. A cached grant,
# a missing sudo binary or an unknown policy error keeps the normal menu.
needs_password() {
  local message
  if message=$(LC_ALL=C sudo -nN true 2>&1); then return 1; fi
  [[ $message == 'sudo: a password is required' ]]
}

# Run under session's errexit, never as the condition of an if or ||.
# Git restrictions are local to review and must not affect system commands.
review_plan() {
  local -x LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=https GIT_NO_REPLACE_OBJECTS=1
  local dir id answer start="Enter to start" hint='' saved_mask
  local -a diff_args=(--no-ext-diff --no-textconv --no-color --no-renames)
  saved_mask=$(umask)
  umask 077
  if [[ $plan == *p* ]]; then
    staging=$(mktemp -d)
    trap 'rm -rf -- "$staging"' EXIT
    for dir in "$plugins"/*; do
      [[ -e $dir/.git ]] || continue
      inspect 2> >(review_output >&2)
    done
    if (( ${#pending[@]} )); then
      echo 'Plugins run as your user. Only upd8 signatures are verified.'
      hint=' · d for diffs'
    elif [[ $plan == p || $plan == pi ]]; then
      echo 'No pending plugin updates.'
      # Never change Enter from updating plugins to installing optional tools.
      exit 0
    fi
  fi
  if [[ $plan == *w* ]]; then
    reviewed_firmware=$(firmware_plan) ||
      { echo 'Cannot confirm pending firmware. Run Check again.'; exit 1; }
  fi
  if [[ $plan == i ]]; then
    start='Enter to install fwupd and check devices'
  elif [[ $plan == *i ]]; then
    hint+=' · i to start with fwupd setup'
  fi
  while true; do
    printf '\n[upd8] Update plan\n'
    if [[ $plan == s* ]]; then system_step show; fi
    for id in "${pending[@]}"; do
      printf '  %s → %.12s\n' "$id" "${targets[$id]}"
    done
    provider_commands "$plan" show "$install_efi" "$reviewed_firmware"
    if [[ $plan == *[sfmunbaw]* ]]; then
      echo 'Package managers may also update dependencies or other packages.'
    fi
    if [[ $plan == *w* ]]; then
      printf '%s\n' "$reviewed_firmware" | jq -r '.[] | "Firmware · \(.[1])  \(.[2]) → \(.[3])"'
      echo 'Firmware will update all eligible devices. Connect AC power. A reboot may be needed.'
    fi
    if [[ $plan == *i ]]; then
      if [[ $plan == i ]]; then echo 'Firmware setup'; else echo 'Optional firmware setup (i)'; fi
      echo '  omarchy pkg add fwupd'
      echo '  fwupdmgr refresh · fwupdmgr get-updates'
      echo 'New firmware waits for your next review.'
    fi
    if [[ $plan == s* || $plan == *w ]]; then
      echo 'If a restart is required, upd8 will ask after the last step.'
    fi
    # Only a click on Review may hand approval to Omarchy's own sudo
    # prompt. Keep the menu for unsigned plugins, firmware choices, cached
    # credentials and scripted callers. Never read a password in upd8.
    if [[ $from_review == from-review && -t 0 && -t 1 && $plan == s* && $plan != *[wi] ]] &&
        { (( ${#pending[@]} == 0 )) || [[ ${#pending[@]} == 1 && ${pending[0]} == "$self" ]]; } &&
        needs_password; then
      echo 'Authenticate with Omarchy to start the whole plan. Ctrl+C cancels at the password prompt.'
      break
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
      d) if (( ${#pending[@]} )); then show_diffs 2> >(review_output >&2); continue; fi ;;
    esac
    echo 'Unrecognized answer. No updates started.'
    exit 1
  done
  umask "$saved_mask"
}

apply_plugins() {
  local -x LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=https GIT_NO_REPLACE_OBJECTS=1
  local id saved_mask
  saved_mask=$(umask)
  umask 077
  for id in "${pending[@]}"; do
    if [[ $id != "$self" ]]; then apply_plugin "$id" 2> >(review_output >&2); fi
  done
  if [[ -n ${targets[$self]:-} ]]; then apply_plugin "$self" 2> >(review_output >&2); fi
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
  scan_lock
  if valid_snapshot && jq -e '.extra.firmware=="missing"' "$snapshot" >/dev/null; then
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

# Omarchy logs the update inside its own PTY, with a separate sudo
# timestamp. Let it authenticate first and manage its own keepalive.
system_step() {
  OMARCHY_UPDATE_UNATTENDED=1 step "$1" omarchy update -y
}

reboot_needed() {
  local notice
  if [[ $1 == s* ]] && command -v omarchy-update-restart >/dev/null; then
    # Ask Omarchy to check the running kernel, state marker and Hyprland
    # without restarting services or asking an interactive question.
    if notice=$(OMARCHY_UPDATE_UNATTENDED=1 omarchy-update-restart --reboot-only </dev/null) &&
        [[ $notice == *'omarchy-system reboot'* ]]; then
      return 0
    fi
  fi
  if [[ $1 == *w ]]; then
    probe fwupdmgr get-devices --json --no-authenticate --no-unreported-check --no-metadata-check --no-remote-check |
      jq -e 'any(.Devices[]; .UpdateState == "needs-reboot")' >/dev/null 2>&1
    return $?
  fi
  return 1
}

offer_reboot() {
  local key
  [[ -t 0 && -t 1 ]] || return 0
  reboot_needed "$1" || return 0
  # Discard typeahead from earlier prompts before accepting a fresh key.
  while IFS= read -rsn 1 -t 0.1 key; do :; done
  printf '\n[upd8] Restart required. Save your work first.\nEnter to reboot now · any other key to postpone  '
  if IFS= read -rsn 1 key && [[ -z $key ]]; then
    printf '\n'
    omarchy-system reboot
  else
    printf '\nReboot postponed.\n'
  fi
}

session() (
  set -e
  local from_review=${2:-}
  local -a pending=()
  local -A bases targets urls refs branches versions
  local plan=$1 install_efi=false setup=false self_version="" reviewed_firmware=""
  valid_plan "$plan" || exit 2
  cd "$HOME"
  private_cache
  exec 8<"$cache"
  flock -n 8 || { echo 'Update already in progress.'; exit 1; }
  if [[ -d /sys/firmware/efi && -f /usr/lib/fwupd/efi/fwupdx64.efi ]]; then install_efi=true; fi
  if [[ $plan == *i ]] && command -v fwupdmgr >/dev/null; then
    echo 'fwupd is already installed. Use Check to refresh device support.'
    plan=${plan%i}
    [[ -n $plan ]] || exit 0
  fi
  if [[ $plan == *n* ]] && ! npm_writable; then
    echo '[upd8] Skipping npm. Cannot confirm a writable global directory owned by you.'
    plan=${plan/n/}
    [[ -n $plan ]] || exit 0
  fi
  # A restarted shell or package manager must not inherit the session lock.
  review_plan
  if [[ $plan == s* ]]; then
    system_step run 8<&-
  elif [[ $plan == *w || $setup == true ]]; then
    sudo true 8<&-
  fi
  if (( ${#pending[@]} )); then apply_plugins; fi
  if [[ -n $self_version ]]; then
    echo 'Refreshing the bar…'
    refresh_widget "$self_version" 8<&-
  fi
  provider_commands "$plan" run "$install_efi" "$reviewed_firmware" 8<&-
  if [[ $setup == true ]]; then setup_firmware 8<&-; fi
  offer_reboot "$plan" 8<&-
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
    cp -- "$script" "$plugin_root/providers.sh" "$plugin_root/maintainer.asc" "$work/"
    script="$work/upd8.sh"
  fi
  args=(bash "$script" session "$1" from-review)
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
  session) session "${2:-}" "${3:-}" ;;
  review) session p ;;
  cached) cached "${2:-all}" ;;
  scheduled|refresh) scan_updates "$1" "${2:-all}" ;;
  check) scan_updates refresh | jq -r '.counts|join(" ")' ;;
  *) echo 'Usage: upd8.sh check|cached|scheduled|refresh|review' >&2; exit 2 ;;
esac
