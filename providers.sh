#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Optional machine-wide providers. Only retain names and versions, never raw
# replies (fwupd can include serial numbers, GUIDs and device identifiers).
probe() {
  timeout -k 3 60 "$@" </dev/null 2>/dev/null | head -c 4194304
}

firmware() {
  local rc=0 rows
  local -a opts=(--json --no-authenticate --no-unreported-check --no-metadata-check --no-remote-check)
  if ! command -v fwupdmgr >/dev/null; then echo '"missing"'; return; fi
  probe fwupdmgr refresh "${opts[@]}" >/dev/null || rc=$?
  # fwupdmgr returns 2 if the metadata is already fresh.
  ((rc == 0 || rc == 2)) || return 1
  # Some versions signal "nothing to do" with exit 2 and no JSON.
  rows=$({ probe fwupdmgr get-updates "${opts[@]}" || {
    [[ $? == 2 ]] || exit 1
    echo '{"Devices":[]}'
  }; } | jq -ec '
    if (.Devices|type) != "array" then error("missing devices") else
    [.Devices[] | [.Name, .Version, .Releases[0].Version]] end') || return 1
  if [[ $rows == '[]' ]]; then
    probe fwupdmgr get-devices "${opts[@]}" | jq -ec '
      if (.Devices|type) != "array" then error("missing devices")
      elif any(.Devices[]; (.Flags // []) | index("supported")) then []
      else "unsupported" end'
  else
    printf '%s\n' "$rows"
  fi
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
        NF==4 && $3=="[latest:" {sub(/^v/,"",$2); sub(/\]$/,"",$4); print $1,$2,$4; next}
        {exit 1}' | jq -Rc -s 'split("\n") | map(select(length>0) | split(" "))' ;;
    npm)
      # npm exits 1 both for outdated packages and errors. Reject error objects.
      local json rc=0
      json=$(probe npm outdated --global --json --ignore-scripts --no-update-notifier) || rc=$?
      ((rc <= 1)) || return 1
      jq -ec 'if type != "object" or has("error") then error("npm failed") else
        [to_entries[] | select(.value.current != .value.wanted) |
          [.key, .value.current, .value.wanted]] end' <<<"$json" ;;
    brew)
      # Never let an inventory check upgrade Homebrew itself.
      probe env HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 brew outdated --json=v2 |
        jq -ec '[.formulae[], .casks[] | select(.pinned != true) |
          [.name, .installed_versions[0], .current_version]]' ;;
    snap)
      probe snap refresh --list | awk '
        /^Name +Version/ || /^All snaps up to date/ || !NF {next}
        NF>=3 && $3~/^[0-9]+$/ {print $1,$2; next}
        {exit 1}' | jq -Rcs 'split("\n") | map(select(length>0) | split(" ") | [.[0], "", .[1]])' ;;
  esac
}

check_providers() (
  cd / || exit 1
  local key result
  for key in firmware mise uv npm brew snap; do
    [[ $key == firmware ]] || command -v "$key" >/dev/null || continue
    if ! result=$(outdated "$key" 2>/dev/null | jq -ec --arg key "$key" '
        def clean: type == "string" and length <= 120 and (test("[[:cntrl:]\u202a-\u202e\u2066-\u2069]")|not);
        if ($key=="firmware" and (.=="missing" or .=="unsupported")) or
           (type=="array" and length<=1000 and all(.[];
             type=="array" and length==3 and all(.[];clean) and .[0]!="" and .[2]!=""))
        then {($key):.} else error("invalid result") end' 2>/dev/null); then
      result="{\"$key\":null}"
    fi
    printf '%s\n' "$result"
  done
)

# Show fixed argv before execution. No argument is taken from a result row.
review_command() {
  printf '\n[upd8]  '
  printf '%q ' "$@"
  printf '\n'
  local answer
  read -r -p 'Run this command? [y/N] ' answer || return 1
  if [[ $answer == y || $answer == Y ]]; then
    "$@" || return $?
    # A successful system update already included mise.
    if [[ $1 == omarchy && $2 == update && $# == 2 ]]; then plan=${plan/m/}; fi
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
      probe npm ls --global --offline --json --depth=0 --ignore-scripts --no-update-notifier |
        jq -c '[.dependencies | to_entries[] | [.key,.value.version]]' ;;
    brew)
      probe env HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 brew list --versions |
        jq -Rcs 'split("\n") | map(select(length>0) | split(" ") | select(length==2))' ;;
    snap)
      probe snap list | awk 'NR>1 && NF>=3 {print $1,$2}' |
        jq -Rcs 'split("\n") | map(select(length>0) | split(" "))' ;;
    firmware)
      probe fwupdmgr get-devices --json --no-authenticate --no-unreported-check --no-metadata-check --no-remote-check |
        jq -c '[.Devices[] | [.Name,.Version]]' ;;
    *) return 1 ;;
  esac
}

local_providers() (
  cd / || exit 1
  export MISE_OFFLINE=1
  local key result
  while read -r key; do
    if result=$(installed_versions "$key" 2>/dev/null | jq -ec --arg key "$key" '
        {($key): (group_by(.[0]) | map(select(length==1)) | map(.[0]) | INDEX(.[0]))}' 2>/dev/null); then
      printf '%s\n' "$result"
    fi
  done < <(jq -r '(.extra // {}) | to_entries[] | select(.value|type=="array" and length>0) | .key' "$1")
)
