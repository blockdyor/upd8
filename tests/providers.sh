#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# All provider commands are replaced before probing.
set -euo pipefail
cd "$(dirname "$0")/.."
source ./providers.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp PATH="$tmp:$PATH" LC_ALL=C

# Exactly 4 MiB is allowed. A single extra byte must fail even when the
# producer's final write fits in the pipe buffer and exits successfully.
probe head -c 4194304 /dev/zero >/dev/null
if probe head -c 4194305 /dev/zero >/dev/null; then exit 1; fi

cat > "$tmp/fwupdmgr" <<'FIRMWARE'
#!/bin/bash
case $1 in
  refresh) exit 2 ;;
  get-updates)
    if [[ -f $HOME/updates ]]; then cat "$HOME/updates"; fi
    exit 2 ;;
  get-devices) cat "$HOME/devices" ;;
  *) exit 1 ;;
esac
FIRMWARE
for tool in mise uv npm brew snap; do
  cat > "$tmp/$tool" <<'STUB'
#!/bin/bash
if [[ $1 == root ]]; then echo "$HOME"; exit 0; fi
cat "$0.reply"
STUB
done
chmod +x "$tmp"/{fwupdmgr,mise,uv,npm,brew,snap}

echo '{"Devices":[{"Flags":["updatable"]}]}' > "$tmp/devices"
echo '{"Devices":[]}' > "$tmp/updates"
echo '{"node":{"current":"18","latest":"22"}} {}' > "$tmp/mise.reply"
echo '{"demo":{}}' > "$tmp/npm.reply"
echo '{"formulae":{},"casks":[]}' > "$tmp/brew.reply"
echo 'sample v1 [latest: 2' > "$tmp/uv.reply"
echo 'example 3 100 latest/stable publisher -' > "$tmp/snap.reply"
check_providers | jq -se 'length == 6 and add == {
  firmware:"unsupported",mise:null,npm:null,brew:null,uv:null,snap:[["example","","3 (rev 100)"]]}'

# An empty stdout with fwupd exit 2 still requires checking device support.
: > "$tmp/updates"
echo '{"Devices":[{"Flags":["supported"]}]}' > "$tmp/devices"
echo '{"node":{"current":"1","latest":"2\u2028spoof"}}' > "$tmp/mise.reply"
check_providers | jq -se 'add | .firmware==[] and .mise==null'
# An unflagged device must not mask other devices or leak identifiers.
echo '{"Devices":[{"DeviceId":"sample","Serial":"private"},{"Flags":["updatable"]}]}' > "$tmp/devices"
check_providers firmware | jq -e '. == {firmware:"unsupported"}'
echo '{"Devices":[{"DeviceId":"sample"},{"Flags":["supported"]}]}' > "$tmp/devices"
check_providers firmware | jq -e '. == {firmware:[]}'
for bad in 'null' '{}' '{"DeviceId":""}' '{"Flags":"unsupported"}' \
    '{"DeviceId":"sample","Flags":null}' '{"Flags":[true]}'; do
  printf '{"Devices":[{"Flags":["supported"]},%s]}\n' "$bad" > "$tmp/devices"
  check_providers firmware | jq -e '. == {firmware:null}'
done

# Multiple local documents cannot prove that a pending update was installed.
echo '{"extra":{"mise":[["node","18","22"]]}}' > "$tmp/cache"
echo '{} {"node":[{"installed":true,"active":true,"version":"22"}]}' > "$tmp/mise.reply"
[[ -z $(local_providers "$tmp/cache") ]]

# A system prefix must never be scanned or updated, even from a stale plan.
mkdir "$tmp/system-modules"
if (( EUID == 0 )); then chown 65534 "$tmp/system-modules"; else chmod 555 "$tmp/system-modules"; fi
cat > "$tmp/npm" <<'STUB'
#!/bin/bash
if [[ $1 == root ]]; then echo "$HOME/system-modules"; else touch "$HOME/unwanted"; fi
STUB
[[ -z $(check_providers npm) ]]
provider_commands nb run false '' > "$tmp/plan"
grep -q 'Skipping npm' "$tmp/plan"
grep -q 'brew upgrade' "$tmp/plan"
[[ ! -e $tmp/unwanted ]]
echo PROVIDERS_PASS
