#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Exercise the real scan and cache scripts with only optional updates pending.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp"/{config,widget,bin,home,run}
chmod 700 "$tmp/run"
for file in "${OMARCHY_PATH:-/usr/share/omarchy}"/shell/*; do
  [[ $file == */shell.qml ]] || ln -s "$file" "$tmp/config/"
done
widget=$(jq -er .entryPoints.barWidget manifest.json)
cp -R "$widget" i18n upd8.sh providers.sh "$tmp/widget"
sed -i '/^  id: root$/a\  readonly property var header: totalLabel\n  readonly property var action: primary\n  readonly property var view: details\n  readonly property var icon: trigger' "$tmp/widget/$widget"
export HOME="$tmp/home" XDG_RUNTIME_DIR="$tmp/run" XDG_CACHE_HOME="$tmp/home/.cache" XDG_CONFIG_HOME="$tmp/home/.config"
export PATH="$tmp/bin:$PATH" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_QPA_PLATFORMTHEME="" QT_STYLE_OVERRIDE=""
cat > "$tmp/bin/mock" <<'MOCK'
#!/bin/bash
case "${0##*/} $1" in
  "checkupdates "*) exit 2 ;;
  "fwupdmgr refresh") exit 2 ;;
  "fwupdmgr get-updates"|"fwupdmgr get-devices") echo '{"Devices":[]}' ;;
  "mise outdated") echo '{}' ;;
  "brew outdated") echo '{"formulae":[],"casks":[]}' ;;
  "snap refresh"|"flatpak remote-ls"|"yay -Qua") exit 0 ;;
  "uv tool")
    case $2 in
      list)
        if [[ $3 == --outdated ]]; then echo 'demo v1.0 [latest: 1.1]'
        elif [[ -e $HOME/done ]]; then echo 'demo v1.1'
        else echo 'demo v1.0'; fi ;;
      upgrade) touch "$HOME/done" ;;
    esac ;;
  "npm root") echo "$HOME" ;;
  "npm outdated") echo '{"npm":{"current":"10.0.0","wanted":"10.1.0","latest":"10.1.0"}}'; exit 1 ;;
  "npm ls")
    if [[ -e $HOME/npm-done ]]; then echo '{"dependencies":{"npm":{"version":"10.1.0"}}}'
    else echo '{"dependencies":{"npm":{"version":"10.0.0"}}}'; fi ;;
  "npm update") touch "$HOME/npm-done" ;;
  "omarchy-notification-send "*) echo "$*" >> "$HOME/toasts" ;;
  "omarchy-launch-floating-terminal-with-presentation "*) bash -c "$1" <<<'' > "$HOME/plan" ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$tmp/bin/mock"
for tool in checkupdates yay flatpak fwupdmgr mise uv npm brew snap omarchy omarchy-notification-send omarchy-launch-floating-terminal-with-presentation; do
  ln -s mock "$tmp/bin/$tool"
done
cat > "$tmp/config/shell.qml" <<QML
import QtQuick
import Quickshell
ShellRoot {
  id: app
  property var w
  property int step: 0
  FloatingWindow {
    implicitWidth: 640
    implicitHeight: 40
    Item { id: host; anchors.fill: parent }
  }
  Timer {
    interval: 350
    running: true
    repeat: true
    onTriggered: {
      const w = app.w
      if (w && (!w.loaded || w.busy)) return
      switch (app.step++) {
        case 0:
          app.w = Qt.createComponent("file://$tmp/widget/$widget").createObject(host, {height:32, settings:{mode:"Manual"}})
          break
        case 1:
          w.popupOpen = true
          if (w.action.text !== "[ Check ]" || !w.action.enabled) console.error("FAILED initial action")
          w.action.clicked()
          break
        case 2:
        case 4:
          console.log("TOOL_ROWS", w.header.text, w.plan, w.view.count, w.icon.active, w.action.enabled)
          if (w.counts.join() !== "0,0,0,0" || w.header.text !== "2 updates" || w.plan !== "un"
              || !w.icon.active || !w.action.enabled || w.action.text !== "[ Review ]" || w.view.count !== 2
              || w.sources.slice(0, 2).map(s => s.action).join("") !== "un"
              || !w.sources.slice(0, 2).every(s => w.sourceStatus(s) === "1 update"))
            console.error("FAILED tool rows")
          if (app.step === 3) w.popupOpen = false
          else w.action.clicked()
          break
        case 3:
          w.popupOpen = true
          break
        case 5:
          if (w.total !== 0 || w.plan || !w.action.enabled || w.action.text !== "[ Check ]") console.error("FAILED reconcile")
          console.log("TOOLS_PASS")
          Qt.quit()
      }
    }
  }
}
QML
timeout 15 quickshell -p "$tmp/config" --no-color >"$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
if ! grep -q TOOLS_PASS "$tmp/log" || grep -Eq 'FAILED|TypeError|ReferenceError|Binding loop' "$tmp/log"; then
  cat "$tmp/log"
  exit 1
fi
[[ -f $HOME/done && -f $HOME/npm-done && $(wc -l < "$HOME/toasts") == 1 ]]
grep -q -- '--transient upd8 2 updates' "$HOME/toasts"
[[ $(grep -c 'Enter to start' "$HOME/plan") == 1 ]]
grep -Fxq '  uv tool upgrade --all' "$HOME/plan"
grep -Fxq '  npm update --global' "$HOME/plan"
grep TOOL "$tmp/log"
