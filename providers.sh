#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Optional machine-wide providers. Only retain names and versions, never raw
# replies (fwupd can include serial numbers, GUIDs and device identifiers).
probe() {
  # A producer may exit successfully after writing past the cutoff. Check
  # for one more byte so a truncated reply can never look complete.
  # Drain stderr and preserve only a one-byte presence marker for yay.
  { timeout -k 3 60 "$@" </dev/null 2>&1 1>&3 | {
      if [[ $(head -c 1 | wc -c) == 1 ]]; then printf x >&2; fi
      cat >/dev/null
    }
  } 3>&1 | {
    head -c 4194304 || exit 65
    [[ $(head -c 1 | wc -c) == 0 ]] || exit 65
  }
}

firmware() {
  local rc=0 rows
  local -a opts=(--json --no-authenticate --no-unreported-check --no-metadata-check --no-remote-check)
  if ! command -v fwupdmgr >/dev/null; then echo '"missing"'; return; fi
  probe fwupdmgr refresh "${opts[@]}" >/dev/null || rc=$?
  # fwupdmgr returns 2 if the metadata is already fresh.
  ((rc == 0 || rc == 2)) || return 1
  # Some versions signal "nothing to do" with exit 2 and no JSON.
  rc=0
  rows=$(probe fwupdmgr get-updates "${opts[@]}" | jq -c '
    if (.Devices|type) != "array" then error("missing devices") else
    [.Devices[] | [.Name, .Version, .Releases[0].Version]] end') || rc=$?
  # Some builds print an empty Devices list *and* return 2. Never append
  # a second JSON result, which could hide the first in the snapshot.
  if ((rc == 2)) && [[ -z $rows || $rows == '[]' ]]; then rows='[]'
  elif ((rc != 0)) || [[ -z $rows ]]; then return 1
  fi
  if [[ $rows == '[]' ]]; then
    probe fwupdmgr get-devices "${opts[@]}" | jq -ec '
      # fwupd can omit Flags on a device with no flags. Validate every
      # record before checking support, even after a supported device.
      def device_flags:
        if type != "object" then error("invalid device")
        elif has("Flags") then
          if (.Flags|type) == "array" and all(.Flags[]; type == "string")
          then .Flags else error("invalid device flags") end
        elif (.DeviceId|type) == "string" and .DeviceId != "" then []
        else error("invalid device") end;
      if (.Devices|type) != "array" then error("missing devices")
      elif (.Devices | map(device_flags) | any(.[]; index("supported"))) then []
      else "unsupported" end'
  else
    printf '%s\n' "$rows"
  fi
}

# npm updates rename entries directly under the global module directory.
# Return 2 for a known unmanaged location, 1 for an inconclusive probe.
npm_writable() {
  local root
  root=$(probe npm root --global --offline --ignore-scripts --no-update-notifier 2>/dev/null) || return 1
  [[ $root == /* && $root != *$'\n'* ]] || return 1
  [[ -d $root && -O $root && -w $root && -x $root ]] || return 2
}

# One array per provider, containing [name, installed, available] tuples.
# An absent key means the tool is not installed. null means a failed check.
outdated() {
  case $1 in
    firmware) firmware ;;
    mise)
      probe mise outdated --global --json | jq -ec '
        if type != "object" then error("bad mise response") else
        [to_entries[] | [.key, .value.current, .value.latest]] end' ;;
    uv)
      probe uv tool list --outdated --color never | awk '
        /^- / || !NF {next}
        NF==4 && $3=="[latest:" && $4~/\]$/ {sub(/^v/,"",$2); sub(/\]$/,"",$4); print $1,$2,$4; next}
        {exit 1}' | jq -Rc -s 'split("\n") | map(select(length>0) | split(" "))' ;;
    npm)
      # npm exits 1 both for outdated packages and errors. Reject error objects.
      { probe npm outdated --global --no-all --json --ignore-scripts --no-update-notifier || [[ $? == 1 ]]; } |
        jq -ec 'if type != "object" or has("error") or
          any(.[]; (.current|type)!="string" or (.wanted|type)!="string")
          then error("npm failed") else
          [to_entries[] | select(.value.current != .value.wanted) |
            [.key, .value.current, .value.wanted]] end' ;;
    brew)
      # Never let an inventory check upgrade Homebrew itself.
      probe env HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 brew outdated --json=v2 |
        jq -ec 'if (.formulae|type)!="array" or (.casks|type)!="array" then error("bad brew response") else
          [.formulae[], .casks[] | select(.pinned != true) |
            [.name, .installed_versions[0], .current_version]] end' ;;
    snap)
      probe snap refresh --list | awk '
        /^Name +Version/ || /^All snaps up to date/ || !NF {next}
        NF>=3 && $3~/^[0-9]+$/ {print $1,$2,$3; next}
        {exit 1}' | jq -Rcs 'split("\n") | map(select(length>0) | split(" ") | [.[0], "", "\(.[1]) (rev \(.[2]))"])' ;;
  esac
}

check_providers() (
  cd / || exit 1
  local key result
  if (( $# == 0 )); then set -- firmware mise uv npm brew snap; fi
  for key in "$@"; do
    [[ $key == firmware ]] || command -v "$key" >/dev/null || continue
    if [[ $key == npm ]]; then
      npm_writable || {
        [[ $? == 2 ]] || echo '{"npm":null}'
        continue
      }
    fi
    if ! result=$(outdated "$key" 2>/dev/null | jq -enc --arg key "$key" '
        def clean: type == "string" and length <= 120 and (test("[[:cntrl:]\u0080-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]")|not);
        input | if any(inputs;true) then error("multiple provider replies") end |
        if ($key=="firmware" and (.=="missing" or .=="unsupported")) or
           (type=="array" and length<=1000 and all(.[];
             type=="array" and length==3 and all(.[];clean) and .[0]!="" and .[2]!=""))
        then {($key):.} else error("invalid result") end' 2>/dev/null); then
      result="{\"$key\":null}"
    fi
    printf '%s\n' "$result"
  done
)

# Re-read offers from existing metadata at review and immediately before
# privileged work. IDs distinguish identical devices and stay in memory.
firmware_plan() (
  LC_ALL=C probe fwupdmgr get-updates --json --no-authenticate --no-unreported-check \
    --no-metadata-check --no-remote-check | jq -enc '
      def field: type=="string" and length>0 and length<=120 and
        (test("[[:cntrl:]\u0080-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]")|not);
      input | if any(inputs;true) or (.Devices|type)!="array" then error("invalid reply") end |
      [.Devices[] | [.DeviceId, .Name, .Version, .Releases[0].Version]] |
      if length>0 and length<=1000 and all(.[]; all(.[];field))
      then sort else error("invalid or empty firmware plan") end' 2>/dev/null
)

# Preview and execute the same fixed argv. Never parse displayed text as code.
step() {
  local mode=$1
  shift
  if [[ $mode == run ]]; then
    printf '\n[upd8] %s\n' "$*"
    "$@"
  else
    printf '  %s\n' "$*"
  fi
}

provider_commands() {
  local plan=$1 mode=$2 install_efi=$3 reviewed_firmware=$4
  if [[ $plan == *s* ]]; then step "$mode" omarchy update -y; fi
  if [[ $plan == *f* ]]; then step "$mode" flatpak update --assumeyes; fi
  # The Omarchy system update already runs mise.
  if [[ $plan == *m* && $plan != *s* ]]; then step "$mode" mise upgrade --global --yes; fi
  if [[ $plan == *u* ]]; then step "$mode" uv tool upgrade --all; fi
  if [[ $plan == *n* ]]; then
    # The system step may have changed npm since review.
    if [[ $mode == run ]] && ! npm_writable; then
      echo '[upd8] Skipping npm. Cannot confirm a writable global directory owned by you.'
    else
      step "$mode" npm update --global
    fi
  fi
  if [[ $plan == *b* ]]; then step "$mode" brew upgrade; fi
  if [[ $plan == *a* ]]; then step "$mode" snap refresh; fi
  if [[ $plan == *w* ]]; then
    if [[ $mode == run ]]; then
      local current
      current=$(firmware_plan) && [[ $current == "$reviewed_firmware" ]] ||
        { echo 'Firmware offers changed or could not be confirmed. Run Check again.'; return 1; }
    fi
    # Match Omarchy's EFI setup when present at review time. Check already
    # refreshed metadata. Keep device checks and defer reboot to the user.
    if [[ $install_efi == true ]]; then
      step "$mode" sudo install -D /usr/lib/fwupd/efi/fwupdx64.efi /boot/EFI/arch/fwupdx64.efi
    fi
    step "$mode" sudo fwupdmgr update --assume-yes --no-reboot-check --no-unreported-check --no-remote-check --no-metadata-check
  fi
}

# Read installed versions only. Failure or ambiguity must leave a pending
# item visible. No update queries, refreshes or device IDs in this path.
installed_versions() {
  case $1 in
    mise)
      probe mise ls --global --json | jq -c '[to_entries[] | .key as $name |
        .value[] | select(.installed and .active) | [$name,.version]]' ;;
    uv)
      probe uv tool list --offline --color never | awk '!/^- / && NF>=2 {sub(/^v/,"",$2);print $1,$2}' |
        jq -Rcs 'split("\n") | map(select(length>0) | split(" "))' ;;
    npm)
      probe npm ls --global --no-all --offline --json --depth=0 --ignore-scripts --no-update-notifier |
        jq -c '[.dependencies | to_entries[] | [.key,.value.version]]' ;;
    brew)
      probe env HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 brew list --versions |
        jq -Rcs 'split("\n") | map(select(length>0) | split(" ") | select(length==2))' ;;
    snap)
      probe snap list | awk 'NR>1 && NF>=3 {print $1,$2,$3}' |
        jq -Rcs 'split("\n") | map(select(length>0) | split(" ") | [.[0], "\(.[1]) (rev \(.[2]))"])' ;;
    firmware)
      probe fwupdmgr get-devices --json --no-authenticate --no-unreported-check --no-metadata-check --no-remote-check |
        jq -c '[.Devices[] | select((.Name|type)=="string" and (.Version|type)=="string") | [.Name,.Version]]' ;;
    *) return 1 ;;
  esac
}

local_providers() (
  cd / || exit 1
  export MISE_OFFLINE=1
  local key result
  while read -r key; do
    if result=$(installed_versions "$key" 2>/dev/null | jq -enc --arg key "$key" --slurpfile state "$1" '
        input | if any(inputs;true) then error("multiple local replies") end |
        ($state[0].extra[$key] | INDEX(.[0])) as $pending |
        {($key): (map(select($pending[.[0]] != null)) | group_by(.[0]) |
          map(select(length==1)) | map(.[0]) | INDEX(.[0]))}' 2>/dev/null); then
      printf '%s\n' "$result"
    fi
  done < <(jq -r '(.extra // {}) | to_entries[] | select(.value|type=="array" and length>0) | .key' "$1")
)
