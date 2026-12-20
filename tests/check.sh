#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export XDG_CACHE_HOME="$tmp/test cache" HOME="$tmp" PATH="$tmp/bin:$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
dir="$tmp/.config/omarchy/plugins/test.plugin"
mkdir -p "$tmp/bin" "$dir"
git init -q -b main "$tmp/source"
cp BarWidget.qml "$tmp/source"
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
  export GIT_ALLOW_PROTOCOL=file
  exec /usr/bin/git -c "url.$HOME/source.insteadOf=https://github.com/example/plugin.git" "$@"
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
chmod +x "$tmp/bin/"*
[[ $(./upd8.sh check) == "0 1 -1 0" ]]
echo 'example' > "$tmp/source/file"
target=$(commit)
[[ $(./upd8.sh check) == "0 1 -1 1" ]]
head_id() { git -C "$dir" rev-parse HEAD; }
./upd8.sh review <<<no
[[ $(head_id) == "$base" ]]
touch "$dir/extra"
./upd8.sh review <<<"${target:0:12}"
[[ $(head_id) == "$base" ]]
rm "$dir/extra"
mkfifo "$tmp/in"
exec 3<>"$tmp/in"
./upd8.sh review < "$tmp/in" > "$tmp/log" &
pid=$!
for _ in {1..100}; do grep -q 'Enter to skip' "$tmp/log" && break; sleep .05; done
grep -q 'Enter to skip' "$tmp/log" || { cat "$tmp/log"; exit 1; }
echo 'more' >> "$tmp/source/file"
next=$(commit)
echo "${target:0:12}" >&3
wait "$pid"
grep -q 'State changed' "$tmp/log"
[[ $(head_id) == "$base" ]]
./upd8.sh review <<<"${next:0:12}"
[[ $(head_id) == "$next" ]]

# A new link or a missing entry point must never reach the live checkout.
refuse() {
  local candidate
  candidate=$(commit)
  ./upd8.sh review <<<"${candidate:0:12}"
  [[ $(head_id) == "$next" ]]
}
ln -s file "$tmp/source/link"
refuse
rm "$tmp/source/link"
rm "$tmp/source/BarWidget.qml"
refuse
cp BarWidget.qml "$tmp/source"
echo change >> "$tmp/source/file"
git -C "$dir" remote set-url origin https://example.invalid/other.git
[[ $(./upd8.sh check) == "0 1 -1 -1" ]]
refuse

# Simulate a detached terminal that outlives the update command.
export XDG_RUNTIME_DIR="$tmp/runtime with spaces"
mkdir "$XDG_RUNTIME_DIR"
cat > "$tmp/bin/omarchy-launch-floating-terminal-with-presentation" <<'LAUNCH'
#!/usr/bin/env bash
bash -c "$1"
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
cmp "$tmp/first" "$tmp/second"
./upd8.sh cached | cmp "$tmp/first" -
jq -e '.packages[0] == ["sample 1.0 → 1.1"] and .counts[0] == 1' "$tmp/first"
[[ $(wc -l < "$tmp/checks") == 1 ]]
jq '.time -= 43201' "$tmp/first" > "$XDG_CACHE_HOME/upd8/results.json"
./upd8.sh scheduled >/dev/null
./upd8.sh refresh >/dev/null
[[ $(wc -l < "$tmp/checks") == 3 ]]

# Use fake package managers to test exact command routing and cancellation.
cat > "$tmp/bin/omarchy" <<'SYSTEM'
#!/usr/bin/env bash
echo "system $*" >> "$HOME/actions"
exit "${MOCK_RC:-0}"
SYSTEM
cat > "$tmp/bin/flatpak" <<'FLATPAK'
#!/usr/bin/env bash
echo "flatpak $*" >> "$HOME/actions"
FLATPAK
chmod +x "$tmp/bin/omarchy" "$tmp/bin/flatpak"
./upd8.sh session sf
[[ $(cat "$tmp/actions") == $'system update\nflatpak update' ]]
: > "$tmp/actions"
if MOCK_RC=1 ./upd8.sh session sf; then exit 1; fi
if ./upd8.sh session 's;false'; then exit 1; fi
[[ $(cat "$tmp/actions") == 'system update' ]]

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
printf 'org.example.App\t2\n'
LOCAL
chmod +x "$tmp/bin/pacman" "$tmp/bin/flatpak"
cache="$XDG_CACHE_HOME/upd8/results.json"
jq -cn --arg hash "${next:0:12}" '{
  time: 12345, counts:[2,1,1,1],
  packages:[["mise-bin 2026.12.12-1 → 2026.12.13-1","pending 1 → 2"],["aur-sample 2 → 3"],["org.example.App 2"]],
  plugins:[["test.plugin","000000000000",$hash]]
}' > "$cache"
./upd8.sh cached > "$tmp/after"
jq -e '.time==12345 and .counts==[1,0,0,0] and .packages==[["pending 1 → 2"],[],[]]' "$tmp/after"
cmp "$cache" "$tmp/after"
jq -cn '{time:12345,counts:[1,-1,0,0],packages:[["mise-bin 2026.12.12-1 → 2026.12.13-1"],[],[]],plugins:[]}' > "$cache"
touch "$tmp/query-failed"
./upd8.sh cached | jq -e '.counts==[1,-1,0,0]'
rm "$tmp/query-failed"
./upd8.sh cached | jq -e '.time==12345 and .counts==[0,-1,0,0]'
[[ $(wc -l < "$tmp/checks") == 3 ]]
echo PASS
