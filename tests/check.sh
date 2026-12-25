#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export XDG_CACHE_HOME="$tmp/test cache" HOME="$tmp" PATH="$tmp/bin:$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
dir="$tmp/.config/omarchy/plugins/test.plugin"
mkdir -p "$tmp/bin" "$dir"
git init -q -b main "$tmp/source"
widget=$(jq -er .entryPoints.barWidget manifest.json)
[[ $widget =~ ^BarWidget_[0-9]+_[0-9]+_[0-9]+\.qml$ ]]
cp "$widget" "$tmp/source"
sed 's/io.github.blockdyor.upd8/test.plugin/g' manifest.json > "$tmp/source/manifest.json"
commit() {
  git -C "$tmp/source" add .
  git -C "$tmp/source" -c user.name=test -c user.email=test@example.org commit -qm test
  git -C "$tmp/source" rev-parse HEAD
}
base=$(commit)
git clone -q "$tmp/source" "$dir"
git -C "$dir" remote set-url origin https://github.com/example/plugin.git
cat > "$tmp/bin/git" <<'GIT'
#!/usr/bin/env bash
if [[ " $* " == *" fetch "* || " $* " == *" ls-remote "* ]]; then
  if [[ -e $HOME/no-network ]]; then touch "$HOME/unexpected-network"; exit 1; fi
  [[ $GIT_ASKPASS == /bin/false && $GIT_TERMINAL_PROMPT == 0 &&
    " $* " == *" credential.helper= "* && " $* " == *" http.extraHeader= "* &&
    " $* " == *" http.followRedirects=false "* ]] || exit 1
  export GIT_ALLOW_PROTOCOL=file
  exec /usr/bin/git -c "url.$HOME/source.insteadOf=https://github.com/example/plugin.git" \
    -c "url.$HOME/second-repo.insteadOf=https://github.com/example/second.git" \
    -c "url.$HOME/source.insteadOf=https://github.com/blockdyor/upd8.git" "$@"
fi
exec /usr/bin/git "$@"
GIT
cat > "$tmp/bin/checkupdates" <<'CHECK'
#!/usr/bin/env bash
[[ $CHECKUPDATES_DB == "$XDG_CACHE_HOME/upd8/checkupdates" ]] || exit 1
exit 2
CHECK
printf '#!/bin/bash\necho "<img src=bad>"\n' > "$tmp/bin/yay"
printf '#!/bin/bash\nexit 1\n' > "$tmp/bin/flatpak"
# Never contact real optional providers, even when installed on the test host.
for cmd in fwupdmgr mise uv npm brew snap; do
  cat > "$tmp/bin/$cmd" <<'PROVIDER'
#!/bin/bash
case "${0##*/} $1" in
  "fwupdmgr refresh") exit 2 ;;
  "fwupdmgr get-devices") echo '{"Devices":[{"Flags":["supported"]}]}' ;;
  "fwupdmgr get-updates") echo '{"Devices":[]}' ;;
  "mise outdated") echo '{}' ;;
  "npm root") echo "$HOME" ;;
  "npm outdated") echo '{}' ;;
  "brew outdated") echo '{"formulae":[],"casks":[]}' ;;
  "uv tool"|"snap refresh") [[ $2 == list || $2 == --list ]] || echo "${0##*/} $*" >> "$HOME/actions" ;;
  *) echo "${0##*/} $*" >> "$HOME/actions" ;;
esac
PROVIDER
done
chmod +x "$tmp/bin/"*
./upd8.sh cached | jq -e '.detected.mise=="unchecked" and .detected.firmware=="unchecked"'
[[ $(./upd8.sh check) == "0 1 -1 0" ]]
echo 'example' > "$tmp/source/file"
commit >/dev/null
[[ $(./upd8.sh check) == "0 1 -1 1" ]]
head_id() { git -C "$dir" rev-parse HEAD; }
./upd8.sh review <<<no
./upd8.sh review <<<N
if ./upd8.sh review </dev/null; then exit 1; fi
[[ $(head_id) == "$base" ]]
touch "$dir/extra"
if ./upd8.sh review <<<y; then exit 1; fi
[[ $(head_id) == "$base" ]]
rm "$dir/extra"
mkfifo "$tmp/in"
exec 3<>"$tmp/in"
./upd8.sh review < "$tmp/in" > "$tmp/log" &
pid=$!
for _ in {1..100}; do grep -Fq 'Enter to start' "$tmp/log" && break; sleep .05; done
grep -Fq 'Enter to start' "$tmp/log" || { cat "$tmp/log"; exit 1; }
# Another bar must not open a second approval or race the active review.
if ./upd8.sh review <<<y > "$tmp/concurrent"; then exit 1; fi
grep -q 'already in progress' "$tmp/concurrent"
[[ $(head_id) == "$base" ]]
echo 'more' >> "$tmp/source/file"
next=$(commit)
echo y >&3
if wait "$pid"; then exit 1; fi
grep -q 'State changed' "$tmp/log"
[[ $(head_id) == "$base" ]]
# Two different plugin revisions must share one prompt. An invalid second
# checkout must stop the first before either plugin is changed.
second="$tmp/.config/omarchy/plugins/z.plugin"
git clone -q "$tmp/source" "$tmp/second-repo"
sed -i 's/test.plugin/z.plugin/g' "$tmp/second-repo/manifest.json"
git -C "$tmp/second-repo" -c user.name=test -c user.email=test@example.org commit -qam second
git clone -q "$tmp/second-repo" "$second"
git -C "$second" remote set-url origin https://github.com/example/second.git
echo change >> "$tmp/second-repo/file"
git -C "$tmp/second-repo" -c user.name=test -c user.email=test@example.org commit -qam update
touch "$second/extra"
if ./upd8.sh review <<<''; then exit 1; fi
[[ $(head_id) == "$base" ]]
rm "$second/extra"
./upd8.sh review <<<'' > "$tmp/multi"
[[ $(grep -c 'Enter to start' "$tmp/multi") == 1 ]]
[[ $(head_id) == "$next" && $(git -C "$second" rev-parse HEAD) == "$(git -C "$tmp/second-repo" rev-parse HEAD)" ]]
mv "$second" "$tmp/updated-second"

# A new link or a missing entry point must never reach the live checkout.
refuse() {
  commit >/dev/null
  if ./upd8.sh review <<<y; then exit 1; fi
  [[ $(head_id) == "$next" ]]
}
ln -s file "$tmp/source/link"
refuse
rm "$tmp/source/link"
rm "$tmp/source/$widget"
refuse
cp "$widget" "$tmp/source"
echo change >> "$tmp/source/file"
git -C "$dir" remote set-url origin https://example.invalid/other.git
[[ $(./upd8.sh check) == "0 1 -1 -1" ]]
refuse

# Simulate a detached terminal that outlives the update command.
export XDG_RUNTIME_DIR="$tmp/runtime with spaces"
mkdir "$XDG_RUNTIME_DIR"
cat > "$tmp/bin/omarchy-launch-floating-terminal-with-presentation" <<'LAUNCH'
#!/usr/bin/env bash
bash -c "$1" <<<y
touch "$HOME/done"
sleep 2
[[ ! -d $HOME ]] || touch "$HOME/closed"
LAUNCH
cat > "$tmp/bin/flatpak" <<'FLATPAK'
#!/usr/bin/env bash
[[ $1 == update ]] || exit 1
touch "$HOME/active"
sleep 0.4
touch "$HOME/finished"
FLATPAK
chmod +x "$tmp/bin/"*
./upd8.sh launch f &
watcher=$!
for _ in {1..100}; do [[ -e $tmp/active ]] && break; sleep .02; done
[[ -e $tmp/active ]]
kill -0 "$watcher"
wait "$watcher"
[[ -e $tmp/finished && ! -e $tmp/closed ]]
if ./upd8.sh launch unknown; then exit 1; fi
printf '#!/bin/bash\nexit 1\n' > "$tmp/bin/yay"
export CHECKUPDATES_DB="$tmp/official"
[[ $(./upd8.sh check) == "0 0 -1 -1" ]]
printf '#!/bin/bash\necho offline >&2\nexit 1\n' > "$tmp/bin/yay"
[[ $(./upd8.sh check) == "0 -1 -1 -1" ]]

# A reload, another bar instance and the 12-hour timer share one snapshot.
cat > "$tmp/bin/checkupdates" <<'CHECK'
#!/usr/bin/env bash
echo check >> "$HOME/checks"
echo 'sample 1.0 -> 1.1'
CHECK
rm "$XDG_CACHE_HOME/upd8/results.json"
./upd8.sh scheduled > "$tmp/first" &
first=$!
./upd8.sh scheduled > "$tmp/second"
wait "$first"
jq -se 'map(select(.fresh)) | length == 1' "$tmp/first" "$tmp/second"
jq -c 'del(.fresh)' "$tmp/first" > "$tmp/clean"
jq -c 'del(.fresh)' "$tmp/second" | cmp "$tmp/clean" -
./upd8.sh cached | cmp "$tmp/clean" -
jq -e '.extra == {firmware:[],mise:[],uv:[],npm:[],brew:[],snap:[]}' "$tmp/clean"
jq -e '.packages[0] == ["sample 1.0 → 1.1"] and .counts[0] == 1' "$tmp/first"
[[ $(wc -l < "$tmp/checks") == 1 ]]
jq '.time -= 43201' "$tmp/clean" > "$XDG_CACHE_HOME/upd8/results.json"
./upd8.sh scheduled >/dev/null
./upd8.sh refresh >/dev/null
[[ $(wc -l < "$tmp/checks") == 3 ]]

# Reject linked or oversized cache files before reading them, and never
# let a stale snapshot claim to be a fresh check.
(
  safe="$tmp/cache safety/upd8"
  mkdir -p "$safe"
  echo untouched > "$tmp/sentinel"
  ln -s "$tmp/sentinel" "$safe/scan.lock"
  if XDG_CACHE_HOME="$tmp/cache safety" ./upd8.sh cached; then exit 1; fi
  [[ $(<"$tmp/sentinel") == untouched ]]
  rm "$safe/scan.lock"
  ln -s "$tmp/sentinel" "$safe/results.json"
  if XDG_CACHE_HOME="$tmp/cache safety" ./upd8.sh cached; then exit 1; fi
  rm "$safe/results.json"
  truncate -s 12582913 "$safe/results.json"
  XDG_CACHE_HOME="$tmp/cache safety" ./upd8.sh cached | jq -e 'has("detected")'
  jq '.fresh=true' "$tmp/clean" > "$safe/results.json"
  XDG_CACHE_HOME="$tmp/cache safety" ./upd8.sh cached | jq -e 'has("detected")'
  cat "$tmp/clean" "$tmp/clean" > "$safe/results.json"
  XDG_CACHE_HOME="$tmp/cache safety" ./upd8.sh cached | jq -e 'has("detected")'
  [[ $(stat -c %a "$safe") == 700 ]]
)

# Use fake package managers to test exact command routing and cancellation.
cat > "$tmp/bin/omarchy" <<'SYSTEM'
#!/usr/bin/env bash
if [[ $* == 'update -y' ]]; then
  [[ $OMARCHY_UPDATE_UNATTENDED == 1 && -z ${GIT_ALLOW_PROTOCOL:-} ]] || exit 1
  if [[ ${TEST_AUTH:-} == password ]]; then
    echo 'Mock system authentication'
    IFS= read -r answer && [[ $answer == approve ]] || exit 1
  fi
fi
echo "system $*" >> "$HOME/actions"
exit "${MOCK_RC:-0}"
SYSTEM
cat > "$tmp/bin/flatpak" <<'FLATPAK'
#!/usr/bin/env bash
echo "flatpak $*" >> "$HOME/actions"
FLATPAK
chmod +x "$tmp/bin/omarchy" "$tmp/bin/flatpak"
./upd8.sh session sf <<<n
[[ ! -s $tmp/actions ]]
./upd8.sh session sf <<<'' > "$tmp/batch"
[[ $(grep -c 'Enter to start' "$tmp/batch") == 1 ]]
grep -Fxq '  omarchy update -y' "$tmp/batch"
grep -Fxq '  flatpak update --assumeyes' "$tmp/batch"
[[ $(cat "$tmp/actions") == $'system update -y\nflatpak update --assumeyes' ]]
: > "$tmp/actions"
if MOCK_RC=1 ./upd8.sh session sf <<<y; then exit 1; fi
if ./upd8.sh session 's;false'; then exit 1; fi
[[ $(cat "$tmp/actions") == 'system update -y' ]]

# A completed update must disappear after a shell reload, even when the update
# terminal never reported completion. Do not lose skipped or unknown sources.
cat > "$tmp/bin/pacman" <<'PACMAN'
#!/usr/bin/env bash
[[ $1 == -Q ]] || exit 1
if [[ -f $HOME/query-failed ]]; then exit 1; fi
printf '%s\n' 'mise-bin 2026.12.13-1' 'pending 1' 'aur-sample 3'
PACMAN
cat > "$tmp/bin/flatpak" <<'LOCAL'
#!/usr/bin/env bash
[[ $1 == list ]] || exit 1
printf 'org.example.App/x86_64/stable\t%s\n' "${ACTIVE:-abcd1234abcd}"
LOCAL
chmod +x "$tmp/bin/pacman" "$tmp/bin/flatpak"
cache="$XDG_CACHE_HOME/upd8/results.json"
jq -cn --arg hash "${next:0:12}" '{
  time: 12345, counts:[2,1,1,1],
  packages:[["mise-bin 2026.12.12-1 → 2026.12.13-1","pending 1 → 2"],["aur-sample 2 → 3 [4h44m]"],["org.example.App/x86_64/stable abcd1234abcd 2"]],
  plugins:[["test.plugin","000000000000",$hash]]
}' > "$cache"
ACTIVE=abcd1234abce ./upd8.sh cached | jq -e '.counts[2]==1'
./upd8.sh cached core > "$tmp/after"
jq -e '.time==12345 and .counts==[1,0,0,0] and .packages==[["pending 1 → 2"],[],[]]' "$tmp/after"
cmp "$cache" "$tmp/after"
jq -cn '{time:12345,counts:[1,-1,0,0],packages:[["mise-bin 2026.12.12-1 → 2026.12.13-1"],[],[]],plugins:[]}' > "$cache"
touch "$tmp/query-failed"
./upd8.sh cached | jq -e '.counts==[1,-1,0,0]'
rm "$tmp/query-failed"
./upd8.sh cached | jq -e '.time==12345 and .counts==[0,-1,0,0]'
[[ $(wc -l < "$tmp/checks") == 3 ]]
# A single Enter covers every listed command. Never run real privileged tools.
cat > "$tmp/bin/sudo" <<'SUDO'
#!/bin/bash
case "$*" in
  '-nN true')
    case ${TEST_AUTH:-cached} in
      password) echo 'sudo: a password is required' >&2; exit 1 ;;
      cached) exit 0 ;;
      *) echo 'sudo: policy error' >&2; exit 1 ;;
    esac ;;
  true) echo auth >> "$HOME/auth"; exit "${AUTH_RC:-0}" ;;
esac
echo "sudo $*" >> "$HOME/actions"
SUDO
cat > "$tmp/bin/omarchy-update-restart" <<'RESTART'
#!/bin/bash
[[ $* == --reboot-only && $OMARCHY_UPDATE_UNATTENDED == 1 ]] || exit 1
if [[ -f $HOME/reboot-required ]]; then echo "Run omarchy-system reboot when ready."; fi
RESTART
cat > "$tmp/bin/omarchy-system" <<'REBOOT'
#!/bin/bash
[[ $* == reboot ]] || exit 1
echo reboot >> "$HOME/actions"
REBOOT
chmod +x "$tmp/bin/"{sudo,omarchy-update-restart,omarchy-system}
cat > "$tmp/bin/fwupdmgr" <<'OFFERS'
#!/bin/bash
[[ $1 == get-updates ]] || exit 1
id=private
if [[ -f $HOME/change ]]; then
  if [[ -f $HOME/seen ]]; then id=different; fi
  touch "$HOME/seen"
fi
printf '{"Devices":[{"DeviceId":"%s","Name":"Device","Version":"1","Releases":[{"Version":"2"}]}]}\n' "$id"
OFFERS
: > "$tmp/actions"
if AUTH_RC=1 ./upd8.sh session munbaw <<<''; then exit 1; fi
[[ ! -s $tmp/actions && -s $tmp/auth ]]
./upd8.sh session munbaw <<<'' > "$tmp/full"
[[ $(grep -c 'Enter to start' "$tmp/full") == 1 ]]
grep -q 'Connect AC power' "$tmp/full"
grep -q 'Firmware · Device  1 → 2' "$tmp/full"
if grep -q 'private' "$tmp/full"; then exit 1; fi
firmware='sudo fwupdmgr update --assume-yes --no-reboot-check --no-unreported-check --no-remote-check --no-metadata-check'
grep -Fxq "  $firmware" "$tmp/full"
[[ $(head -5 "$tmp/actions") == $'mise upgrade --global --yes\nuv tool upgrade --all\nnpm update --global\nbrew upgrade\nsnap refresh' ]]
[[ $(tail -1 "$tmp/actions") == "$firmware" ]]
# Every executed command, including conditional EFI setup, was shown up front.
sed -n 's/^  //p' "$tmp/full" | cmp - "$tmp/actions"
: > "$tmp/actions"
./upd8.sh session sm <<<''
[[ $(cat "$tmp/actions") == 'system update -y' ]]
: > "$tmp/actions"
./upd8.sh session smw <<<n
if ./upd8.sh session w </dev/null; then exit 1; fi
touch "$tmp/change"
if ./upd8.sh session w <<<'' > "$tmp/changed"; then exit 1; fi
grep -q 'Firmware offers changed' "$tmp/changed"
[[ ! -s $tmp/actions ]]

# No fwupdmgr on PATH, even on a CI host that has it installed. Firmware
# setup is opt-in in a mixed plan, and never authorizes flashing a device.
mkdir "$tmp/setup"
ln -s "$tmp/bin/sudo" "$tmp/setup/sudo"
for cmd in bash dirname mkdir flock cp jq timeout head wc mktemp mv rm cat chmod stat; do
  ln -s "$(command -v "$cmd")" "$tmp/setup/$cmd"
done
cat > "$tmp/setup/omarchy" <<'INSTALL'
#!/bin/bash
echo "$*" >> "$HOME/actions"
case "$*" in
  'pkg add fwupd') cp "$HOME/device-mock" "$HOME/setup/fwupdmgr" ;;
  'update -y') exit 0 ;;
  *) exit 1 ;;
esac
INSTALL
cat > "$tmp/device-mock" <<'DEVICE'
#!/bin/bash
echo "$1" >> "$HOME/actions"
case "$1" in
  refresh) exit 2 ;;
  get-updates) echo '{"Devices":[{"Name":"UEFI","Version":"1","Releases":[{"Version":"2"}]}]}' ;;
  *) exit 1 ;;
esac
DEVICE
chmod +x "$tmp/setup/omarchy" "$tmp/device-mock"
echo '{"time":12345,"counts":[0,0,0,0],"packages":[[],[],[]],"plugins":[],"extra":{"firmware":"missing","npm":[]}}' > "$cache"
# A mixed plan must not silently become setup-only if a plugin has
# already been updated elsewhere before the terminal opens.
mkdir "$tmp/empty-home"
HOME="$tmp/empty-home" PATH="$tmp/setup" ./upd8.sh session pi <<<''
[[ ! -e $tmp/empty-home/actions ]]
PATH="$tmp/setup" ./upd8.sh session i <<<n
if PATH="$tmp/setup" ./upd8.sh session wi <<<i; then exit 1; fi
[[ ! -s $tmp/actions ]]
PATH="$tmp/setup" ./upd8.sh session si <<<'' > "$tmp/optional"
grep -q 'i to start with fwupd setup' "$tmp/optional"
[[ $(cat "$tmp/actions") == 'update -y' ]]
: > "$tmp/actions"
PATH="$tmp/setup" ./upd8.sh session si <<<i > "$tmp/setup-result"
[[ $(cat "$tmp/actions") == $'update -y\npkg add fwupd\nrefresh\nget-updates' ]]
grep -q 'Devices with firmware updates: 1' "$tmp/setup-result"
jq -e '.time==12345 and .extra=={firmware:[["UEFI","1","2"]],npm:[]}' "$cache"
: > "$tmp/actions"
PATH="$tmp/setup" ./upd8.sh session i <<<''
[[ ! -s $tmp/actions ]]
rm "$tmp/setup/fwupdmgr"
PATH="$tmp/setup" ./upd8.sh session i <<<'' > "$tmp/only-setup"
grep -q 'Enter to install fwupd' "$tmp/only-setup"
[[ $(cat "$tmp/actions") == $'pkg add fwupd\nrefresh\nget-updates' ]]

cat > "$tmp/bin/fwupdmgr" <<'FIRMWARE'
#!/bin/bash
[[ " $* " == *" --no-authenticate "* && " $* " == *" --no-unreported-check "* ]] || exit 1
case $1 in
  refresh) exit "${FW_RC:-2}" ;;
  get-updates) echo "${FW_UPDATES}" ;;
  get-devices) echo '{"Devices":[{"Flags":["updatable"]}]}' ;;
  *) exit 1 ;;
esac
FIRMWARE
printf '%s\n' '#!/bin/sh' 'echo "demo v1.2 [latest: 1.4]"' 'echo "- demo"' > "$tmp/bin/uv"
printf '%s\n' '#!/bin/sh' 'echo "Name Version Rev Tracking Publisher Notes"' 'echo "demo 3 100 latest/stable publisher -"' > "$tmp/bin/snap"
cat > "$tmp/bin/mise" <<'MISE'
#!/bin/bash
echo '{"node":{"current":"20.1","latest":"20.3"}}'
MISE
cat > "$tmp/bin/brew" <<'BREW'
#!/bin/bash
echo '{"formulae":[{"name":"foo","installed_versions":["1"],"current_version":"2"}],"casks":[]}'
BREW
cat > "$tmp/bin/npm" <<'NPM'
#!/bin/bash
if [[ $1 == root ]]; then echo "$HOME"; exit 0; fi
echo '{"demo":{"current":"3","wanted":"4"},"held":{"current":"2","wanted":"2","latest":"3"}}'
exit 1
NPM
export FW_UPDATES='{"Devices":[{"Name":"System Firmware","Serial":"secret","Guid":["hidden"],"Version":"1","Releases":[{"Version":"2"},{"Version":"1.5"}]}]}'
./upd8.sh refresh > "$tmp/updated"
jq -e '.fresh and .extra == {firmware:[["System Firmware","1","2"]],mise:[["node","20.1","20.3"]],uv:[["demo","1.2","1.4"]],npm:[["demo","3","4"]],brew:[["foo","1","2"]],snap:[["demo","","3 (rev 100)"]]}' "$tmp/updated"
if grep -Eq 'secret|hidden|fresh' "$cache"; then exit 1; fi
FW_UPDATES='{"Devices":[]}' ./upd8.sh refresh | jq -e '.extra.firmware == "unsupported"'
cat > "$tmp/bin/npm" <<'NPM'
#!/bin/sh
if [ "$1" = root ]; then echo "$HOME"; else echo invalid; fi
NPM
FW_RC=1 ./upd8.sh refresh | jq -e '.extra.firmware == null and .extra.npm == null and (.extra.uv | length)==1'
# Local reconciliation must only drop exact targets. The firmware and npm
# probes fail, while uv and Snap match and mise is still on its old version.
cat > "$tmp/bin/uv" <<'UV'
#!/bin/bash
[[ $* == 'tool list --offline --color never' ]] || exit 1
echo 'demo v1.4'
UV
cat > "$tmp/bin/snap" <<'SNAP'
#!/bin/bash
[[ $1 == list ]] || exit 1
echo 'Name Version Rev'
echo 'demo 3 100'
SNAP
cat > "$tmp/bin/mise" <<'MISE'
#!/bin/bash
[[ $MISE_OFFLINE == 1 && $1 == ls ]] || exit 1
echo '{"node":[{"version":"20.1","installed":true,"active":true}]}'
MISE
jq 'del(.fresh)' "$tmp/updated" > "$cache"
./upd8.sh cached | jq -e '.extra.uv==[] and .extra.snap==[] and
  .extra.mise[0][2]=="20.3" and .extra.npm[0][2]=="4" and .extra.firmware[0][2]=="2"'
# Core mode must not invoke optional probes.
cat > "$tmp/bin/fwupdmgr" <<'STUB'
#!/bin/bash
touch "$HOME/unwanted"
STUB
./upd8.sh refresh core | jq -e '.extra=={}'
./upd8.sh cached all | jq -e '.extra.firmware=="unchecked" and .extra.npm=="unchecked"'
[[ ! -e $tmp/unwanted ]]
# Reproduce the reboot case with upd8 as the sole pending plugin. Use the
# installed scripts for launch and replace them with a new revision mid-session.
mv "$dir" "$tmp/other"
dir="$tmp/.config/omarchy/plugins/io.github.blockdyor.upd8"
cp manifest.json upd8.sh providers.sh "$tmp/source/"
cp -R i18n "$tmp/source/"
# Only the disposable test copy trusts this ephemeral signing key.
export GNUPGHOME="$tmp/signing"
mkdir -m 700 "$GNUPGHOME"
gpg --batch --pinentry-mode loopback --passphrase '' --quick-generate-key \
  'upd8 test <fixture@example.org>' ed25519 sign 0
fingerprint=$(gpg --batch --with-colons --list-keys | awk -F: '$1=="fpr"{print $10;exit}')
[[ $fingerprint =~ ^[A-F0-9]{40}$ ]]
gpg --batch --armor --export "$fingerprint" > "$tmp/source/maintainer.asc"
sed -i "s/local signer=[A-F0-9]\\{40\\}/local signer=$fingerprint/" "$tmp/source/upd8.sh"
git -C "$tmp/source" config user.signingkey "$fingerprint"
base=$(commit)
git clone -q "$tmp/source" "$dir"
git -C "$dir" remote set-url origin https://github.com/example/plugin.git
cat > "$tmp/bin/omarchy-shell" <<'RELOAD'
#!/bin/bash
case "$*" in
  "shell reloadPlugins") [[ -z ${GIT_ALLOW_PROTOCOL:-} ]] || exit 1; echo "$*" >> "$HOME/actions"; [[ ! -e $HOME/reload-failed ]] ;;
  "io.github.blockdyor.upd8 version")
    if [[ -e $HOME/stale ]] && ! grep -q '^system restart shell$' "$HOME/actions"; then
      echo 0.1.4
    else
      jq -r .version "$HOME/.config/omarchy/plugins/io.github.blockdyor.upd8/manifest.json"
    fi ;;
  *) exit 1 ;;
esac
RELOAD
chmod +x "$tmp/bin/omarchy-shell"
: > "$tmp/actions"
printf 'review → test\033[31m\u202e\n' >> "$tmp/source/file"
echo '# new version' >> "$tmp/source/upd8.sh"
commit >/dev/null
git -C "$dir" remote set-url origin https://github.com/blockdyor/upd8.git
if "$dir/upd8.sh" session sp <<<'' > "$tmp/unsigned"; then exit 1; fi
grep -q 'Could not verify the upd8 maintainer signature' "$tmp/unsigned"
[[ $(head_id) == "$base" && ! -s $tmp/actions ]]
git -C "$dir" remote set-url origin https://github.com/example/plugin.git
git -C "$tmp/source" config commit.gpgsign true
git -C "$tmp/source" switch -q -c signed
echo '# signed' >> "$tmp/source/upd8.sh"
commit >/dev/null
git -C "$tmp/source" switch -q main
git -C "$tmp/source" -c user.name=test -c user.email=test@example.org merge -q --no-gpg-sign --no-ff signed -m merge
target=$(git -C "$tmp/source" rev-parse HEAD)
prefix=${target:0:12}
# A mismatched upd8 origin must never be queried, including during Check.
touch "$tmp/no-network"
"$dir/upd8.sh" refresh core | jq -e '.counts[3]==-1 and .plugins[0][2]=="?"'
if "$dir/upd8.sh" session p <<<y; then exit 1; fi
[[ $(head_id) == "$base" && ! -s $tmp/actions && ! -e $tmp/unexpected-network ]]
rm "$tmp/no-network"
git -C "$dir" remote set-url origin https://github.com/blockdyor/upd8.git
jq -cn --arg base "${base:0:12}" --arg tip "$prefix" '{
  time:12345,counts:[0,0,0,1],packages:[[],[],[]],
  plugins:[["io.github.blockdyor.upd8",$base,$tip]]}' > "$cache"
"$dir/upd8.sh" session p <<<n > "$tmp/summary"
grep -q 'Cancelled. No updates started' "$tmp/summary"
grep -q 'Verified upd8 tree against signed commit' "$tmp/summary"
grep -Fq "upd8 v$(jq -r .version manifest.json)" "$tmp/summary"
grep -Fq "$prefix" "$tmp/summary"
if grep -Eq 'diff --git|Type [0-9a-f]{12}|^Upstream ' "$tmp/summary"; then exit 1; fi
"$dir/upd8.sh" session p <<<$'d\nn' > "$tmp/detail"
grep -q 'diff --git' "$tmp/detail"
grep -Fq "Upstream   $target" "$tmp/detail"
[[ $(grep -Fc 'Enter to start' "$tmp/detail") == 2 ]]
grep -Fq 'review → test<control>[31m<control>' "$tmp/detail"
if grep -q $'\033' "$tmp/detail"; then exit 1; fi
if "$dir/upd8.sh" session sp <<<$'wrong\ny'; then exit 1; fi
[[ $(head_id) == "$base" && ! -s $tmp/actions ]]
"$dir/upd8.sh" cached | jq -e '.counts[3]==1'
cat > "$tmp/bin/omarchy-launch-floating-terminal-with-presentation" <<'LAUNCH'
#!/bin/bash
bash -c "$1" < "$HOME/answers"
LAUNCH
printf 'wrong\ny\n' > "$tmp/answers"
rc=0
"$dir/upd8.sh" launch sp || rc=$?
[[ $rc == 3 && ! -s $tmp/actions ]]
# Exercise a real PTY with fake sudo, Omarchy and reboot. No real credentials
# or power actions. The native password prompt replaces Enter for signed upd8.
mkfifo "$tmp/keys"
exec 6<>"$tmp/keys"
start_terminal() {
  : > "$tmp/terminal"
  SHELL=/bin/bash TEST_AUTH="$1" timeout 15 script -qefc \
    "bash \"$dir/upd8.sh\" session $2 from-review" /dev/null <&6 > "$tmp/terminal" &
  terminal_pid=$!
}
wait_prompt() {
  for _ in {1..150}; do
    grep -Fq "$1" "$tmp/terminal" && return 0
    sleep .05
  done
  cat "$tmp/terminal"
  return 1
}
touch "$tmp/reboot-required"
for auth in cached error; do
  start_terminal "$auth" sp
  wait_prompt 'Enter to start'
  printf 'n\n' >&6
  wait "$terminal_pid"
  [[ ! -s $tmp/actions && $(head_id) == "$base" ]]
done
start_terminal password sp
wait_prompt 'Mock system authentication'
printf 'cancel\n' >&6
if wait "$terminal_pid"; then exit 1; fi
[[ ! -s $tmp/actions && $(head_id) == "$base" ]]
if grep -q 'Enter to reboot' "$tmp/terminal"; then exit 1; fi
start_terminal password sp
wait_prompt 'Mock system authentication'
[[ $(head_id) == "$base" ]]
if grep -q 'Enter to start' "$tmp/terminal"; then exit 1; fi
# A queued extra newline must not authorize a reboot.
printf 'approve\n\n' >&6
wait_prompt 'Enter to reboot now'
[[ $(head_id) == "$target" ]]
[[ $(cat "$tmp/actions") == $'system update -y\nshell reloadPlugins' ]]
printf '\n' >&6
wait "$terminal_pid"
[[ $(cat "$tmp/actions") == $'system update -y\nshell reloadPlugins\nreboot' ]]
: > "$tmp/actions"
start_terminal password s
wait_prompt 'Mock system authentication'
printf 'approve\n' >&6
wait_prompt 'Enter to reboot now'
printf 'n' >&6
wait "$terminal_pid"
grep -q 'Reboot postponed' "$tmp/terminal"
[[ $(cat "$tmp/actions") == 'system update -y' ]]
# A later provider failure suppresses the final reboot offer.
: > "$tmp/actions"
start_terminal password sf
wait_prompt 'Mock system authentication'
printf 'approve\n' >&6
if wait "$terminal_pid"; then exit 1; fi
grep -q 'flatpak update --assumeyes' "$tmp/terminal"
if grep -q 'Enter to reboot' "$tmp/terminal"; then exit 1; fi
[[ $(cat "$tmp/actions") == 'system update -y' ]]
rm "$tmp/reboot-required"
start_terminal password s
wait_prompt 'Mock system authentication'
printf 'approve\n' >&6
wait "$terminal_pid"
if grep -q 'Enter to reboot' "$tmp/terminal"; then exit 1; fi
exec 6>&-
"$dir/upd8.sh" cached | jq -e '.time==12345 and .counts==[0,0,0,0]'
# If a newer upstream revision landed between Check and Review, the older
# pending tip is already included. A missing object must stay pending.
jq -cn --arg base "${base:0:12}" --arg tip "$prefix" '{
  time:12345,counts:[0,0,0,1],packages:[[],[],[]],
  plugins:[["io.github.blockdyor.upd8",$base,$tip]]}' > "$cache"
echo '# another change' >> "$tmp/source/upd8.sh"
newer=$(commit)
# A successful IPC request can leave old QML loaded. Restart only then.
: > "$tmp/actions"
touch "$tmp/stale"
printf 'd\nyes\n' > "$tmp/answers"
"$dir/upd8.sh" launch p
[[ $(cat "$tmp/actions") == $'shell reloadPlugins\nsystem restart shell' ]]
"$dir/upd8.sh" cached | jq -e --arg head "${newer:0:12}" \
  '.time==12345 and .counts[3]==0 and .plugins[0][1:]==[$head,$head]'
jq '.plugins[0][1:] = ["000000000000","111111111111"] | .counts[3]=1' "$cache" > "$tmp/missing"
mv "$tmp/missing" "$cache"
"$dir/upd8.sh" cached | jq -e '.counts[3]==1'
# Never offer approval for a version that could control terminal output.
jq '.version = "1.0\u001b[31m"' manifest.json > "$tmp/source/manifest.json"
commit >/dev/null
if "$dir/upd8.sh" session p <<<y > "$tmp/invalid"; then exit 1; fi
grep -q 'Invalid upd8 version' "$tmp/invalid"
[[ $(head_id) == "$newer" ]]
# A completed checkout followed by an unconfirmed shell must fail the
# session without continuing into any package command.
cp manifest.json "$tmp/source/"
echo '# valid change' >> "$tmp/source/upd8.sh"
final=$(commit)
: > "$tmp/actions"
touch "$tmp/reload-failed"
if MOCK_RC=1 "$dir/upd8.sh" session fp <<<y > "$tmp/unconfirmed"; then exit 1; fi
grep -q 'Files installed' "$tmp/unconfirmed"
[[ $(head_id) == "$final" && $(cat "$tmp/actions") == $'shell reloadPlugins\nsystem restart shell' ]]
# A merge with extra changes cannot borrow a signature from its second parent.
git -C "$tmp/source" switch -q -c different
echo '# proposed' >> "$tmp/source/upd8.sh"
commit >/dev/null
git -C "$tmp/source" switch -q main
git -C "$tmp/source" -c user.name=test -c user.email=test@example.org merge --no-commit --no-ff different
echo '# extra' >> "$tmp/source/upd8.sh"
git -C "$tmp/source" -c user.name=test -c user.email=test@example.org commit -qam merge --no-gpg-sign
if "$dir/upd8.sh" session p <<<'' > "$tmp/unmatched"; then exit 1; fi
grep -q 'Could not verify' "$tmp/unmatched"
[[ $(head_id) == "$final" ]]
echo PASS
