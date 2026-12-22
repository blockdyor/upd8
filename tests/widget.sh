#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Offscreen Quickshell integration test. Isolate the home, providers and notifier.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp"/{config,widget,bin,home,run}
chmod 700 "$tmp/run"
for file in "${OMARCHY_PATH:-/usr/share/omarchy}"/shell/*; do
  [[ $file == */shell.qml ]] || ln -s "$file" "$tmp/config/"
done
# The shell caches QML by URL. Every release needs a distinct entry point.
widget=$(jq -er .entryPoints.barWidget manifest.json)
[[ $widget == "BarWidget_$(jq -r '.version | gsub("[.]";"_")' manifest.json).qml" ]]
cp -R "$widget" i18n "$tmp/widget"
# Expose the private views in this copy only.
sed -i '/^  id: root$/a\  readonly property var testList: details\n  readonly property var testCard: card\n  readonly property var testBanner: banner\n  readonly property var testTotal: totalLabel\n  readonly property var testTwinkle: twinkle\n  readonly property var testTrigger: trigger\n  readonly property var testStars: stars\n  readonly property var testSky: sky\n  readonly property var testAction: primary\n  readonly property var testClock: clock\n  readonly property var testActionHint: actionHint\n  readonly property var testGithubHint: githubHint\n  readonly property var testSources: sourceRows' "$tmp/widget/$widget"
sed -i '/^              id: sourceRow$/a\              readonly property var testHint: sourceHint' "$tmp/widget/$widget"
# Simulate link transitions without touching the host's network or clock.
sed -i -e 's/Networking\./root.testNetwork./g' -e '/^  id: root$/a\
  readonly property QtObject testNetwork: QtObject {\
    property int backend: NetworkBackendType.NetworkManager\
    property int connectivity: NetworkConnectivity.Full\
    property bool canCheckConnectivity: true\
    property bool connectivityCheckEnabled: true\
  }' "$tmp/widget/$widget"
export HOME="$tmp/home" XDG_RUNTIME_DIR="$tmp/run" XDG_CACHE_HOME="$tmp/home/.cache" XDG_CONFIG_HOME="$tmp/home/.config"
export PATH="$tmp/bin:$PATH" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_QPA_PLATFORMTHEME="" QT_STYLE_OVERRIDE=""
cat > "$tmp/widget/upd8.sh" <<'STUB'
case $1 in
  cached) cat "$HOME/data" ;;
  refresh) sleep 0.6; jq '.fresh=true' "$HOME/data" ;;
  scheduled)
    echo scheduled >> "$HOME/checks"
    jq -cn '{fresh:true,time:now|floor,counts:[0,0,0,0],packages:[[],[],[]],plugins:[]}' ;;
  *) exit 1 ;;
esac
STUB
cat > "$tmp/bin/omarchy-notification-send" <<'NOTIFY'
#!/bin/sh
echo "$@" >> "$HOME/toasts"
NOTIFY
chmod +x "$tmp/bin/omarchy-notification-send"
jq -cn '{time:now|floor,counts:[5000,0,-1,-1],
  packages:[["<img> 1 → 2"]+[range(1;5000) | "example-\(.) 1.0 → 2.0"],[],[]],
  plugins:[["sample","123456789012","222222222222"],["unknown","?","?"]],
  extra:{firmware:[["System Firmware","1.2","1.3"]],mise:[],npm:[],uv:[],brew:[],snap:[]}}' > "$HOME/data"
cat > "$tmp/config/shell.qml" <<QML
import QtQuick
import Quickshell
import Quickshell.Networking
import qs.Commons
ShellRoot {
  id: app
  property var w
  property int step: 0
  property int originalWidth
  property int originalHeight
  property bool sawChecking: false
  function check(condition, message) {
    if (!condition) {
      console.error("FAILED", message)
      Qt.quit()
    }
  }
  function checkHint(hint) {
    const label = hint.contentItem
    const point = label.mapToItem(w.testBanner, 0, 0)
    check(hint.visible && hint.opened && label.text.length > 0 && label.textFormat === Text.PlainText, "plain tooltip")
    check(!label.truncated && label.contentWidth <= label.width + 1 && label.contentHeight <= label.height + 1,
      "tooltip text fits " + hint.text)
    check(point.x >= hint.leftPadding - 1 && point.x + label.width + hint.rightPadding <= w.testBanner.width + 1,
      "tooltip inside panel " + hint.text)
  }
  function showHint(hint) {
    hint.delay = 0
    hint.requested = true
  }
  FloatingWindow {
    implicitWidth: 640
    implicitHeight: 40
    Item { id: host; anchors.fill: parent }
  }
  Timer {
    interval: 300
    running: true
    repeat: true
    onTriggered: {
      const w = app.w
      if (w && w.checking && w.testTotal.text === "Checking…" && !w.testAction.enabled
          && w.testAction.text === "Checking…" && !w.testSky.visible && !w.testTwinkle.running) app.sawChecking = true
      if (w && (!w.loaded || w.busy)) return
      switch (app.step++) {
        case 0:
          const c = Qt.createComponent("file://$tmp/widget/$widget")
          app.check(c.status === Component.Ready, c.errorString())
          app.w = c.createObject(host, {height:32, settings:{mode:"Manual"}})
          break
        case 1:
          app.check(w.widgetVersion === "$(jq -r .version manifest.json)", "widget version matches manifest")
          app.check(!w.validExtras({npm:[["name","1","2\u202e"]]}) && !w.validExtras({npm:[["","1","2"]]}),
            "reject direction controls and incomplete tool records")
          app.check(!w.validPlugin(["item","unknown","222222222222"]) && !w.validText("line\nbreak", 240),
            "reject malformed plugin and package records")
          app.check(!w.testTwinkle.running, "closed popup is idle")
          w.popupOpen = true
          break
        case 2:
          app.check(w.total === 5002 && w.plan === "spw" && w.partial, "mixed sources")
          app.check(w.testTotal.text === "5002 updates · Incomplete" && !w.testTotal.truncated, "partial total")
          app.check(w.testList.height <= Style.space(150) && w.testList.contentItem.children.length < 100, "list size")
          const first = w.testList.itemAtIndex(0)
          app.check(first.children[0].textFormat === Text.PlainText && first.children[1].textFormat === Text.PlainText, "plain text")
          app.check(first.row.name === "Arch/<img>" && first.row.version === "1 → 2", "package and version")
          for (let i = 0; i < w.testStars.count; ++i) {
            const star = w.testStars.itemAt(i)
            app.check(star.width === Math.max(1, Style.space(1)) && star.height === star.width
              && star.opacity <= 0.58 && Qt.colorEqual(star.color, w.testTrigger.activeColor), "subtle star")
          }
          app.check(w.summary.indexOf("<") === -1, "tooltip")
          app.check(w.testBanner.children.length === 2, "header contains only title and status")
          app.check(w.testTwinkle.running === !Style.reduceMotion, "twinkle respects motion setting")
          const mise = w.sources.find(s => s.action === "m")
          app.check(mise.check === "Checks global mise tools\n$ mise outdated --global" && w.sourceStatus(mise) === "Up to date",
            "mise command and status are distinct")
          app.check(w.sources.every(s => s.check.includes("\n$ ") && !s.check.split("\n")[0].endsWith("Hint")),
            "each check has a description")
          app.originalWidth = w.implicitWidth
          app.originalHeight = w.testCard.contentHeight
          app.check(w.testAction.text === "[ Review ]" && w.testSky.visible && w.testSky.parent === w.testAction
            && w.testAction.width === w.testBanner.width && w.testSky.width === w.testAction.width, "full-width review carries stars")
          break
        case 3:
          w.showSource(w.sources.findIndex(s => s.action === "w"))
          break
        case 4:
          app.check(w.testList.itemAtIndex(5001).row.name.includes("System Firmware"), "jump to last source")
          w.testAction.rightClicked()
          break
        case 5:
          app.check(app.sawChecking, "refresh hides stale count")
          w.settings = {mode:"Manual",notifications:"Off"}
          w.refresh()
          break
        case 6:
          w.settings = {mode:"Manual"}
          w.refresh(true)
          break
        case 7:
          app.check(w.total === 0 && !w.plan && !w.partial, "empty")
          app.check(w.testAction.enabled && w.testAction.text === "[ Check ]"
            && !w.testSky.visible && !w.testTwinkle.running, "Check hides and stops stars")
          app.check(w.testTotal.text === "0 pending", "empty queue")
          app.check(w.implicitWidth === app.originalWidth && w.testCard.contentHeight < app.originalHeight, "geometry")
          break
        case 8:
          w.packages = [["example 1 → 2"], [], []]
          Style.reduceMotion = true
          app.check(w.testSky.visible && !w.testTwinkle.running, "reduced motion keeps Review stars static")
          Style.reduceMotion = false
          for (const n of [1, 4, 5, 9, 10]) {
            w.packages = [Array(n).fill("example 1 → 2"), [], []]
            app.check(w.testSky.parent === w.testAction && Qt.colorEqual(w.testStars.itemAt(0).color,
              w.testTrigger.activeColor), "review stars follow icon for " + n)
          }
          w.settings = {mode:"Offline"}
          app.check(!w.testAction.enabled && w.testAction.text === "[ Offline ]", "offline disables the action")
          app.check(!w.testSky.visible && !w.testTwinkle.running, "Offline hides stars even with pending updates")
          w.packages = [[], [], []]
          w.settings = {mode:"Manual"}
          w.extra = {npm:[["npm","10.0.0","10.1.0"]]}
          app.check(w.plan === "n" && w.total === 1 && w.testTotal.text === "1 update"
            && w.rowAt(0).version === "10.0.0 → 10.1.0", "global npm alone counts with all core sources at zero")
          w.extra = {npm:[]}
          app.check(w.total === 0 && !w.plan && w.testTotal.text === "0 pending", "npm completed")
          w.extra = {firmware:"missing"}
          app.check(w.plan === "i" && w.total === 0 && w.testAction.text === "[ Check ]"
            && w.sourceStatus(w.sources.find(s => s.action === "w")) === "Set up fwupd", "setup leaves Check available")
          w.extra = {firmware:"missing", npm:[["npm","1","2"]]}
          app.check(w.plan === "ni" && w.total === 1, "optional setup alongside updates")
          w.extra = {firmware:"unsupported"}
          const firmware = () => w.sources.find(s => s.action === "w")
          app.check(!w.plan && !w.partial && w.sourceStatus(firmware()) === "Up to date"
            && firmware().check.includes("No supported devices"), "zero offers with a coverage note")
          w.extra = {firmware:null}
          app.check(w.partial && w.sourceStatus(firmware()) === "Unavailable", "failed firmware check")
          w.extra = {firmware:[]}
          app.check(!w.partial && w.sourceStatus(firmware()) === "Up to date"
            && !firmware().check.includes("No supported devices"), "supported devices with no updates")
          w.packages = [["sample 1 → 2"], [], []]
          app.check(w.testTotal.text === "1 update", "singular total")
          w.inventory = [["io.github.blockdyor.upd8","123456789012","222222222222"]]
          w.packages = [[], [], []]
          app.check(w.plan === "p" && w.total === 1 && w.rowAt(0).version.includes("Updating upd8 reloads the bar"), "self review")
          Style.fontBaseSize = 16
          w.testCard.contentWidth = 270
          w.lastCheck = Date.now()
          w.settings = {mode:"Every 12 hours"}
          w.extra = {firmware:"unsupported",mise:[]}
          w.inventory = []
          w.packages = [["example " + "1".repeat(90) + " → 2"], [], []]
          w.counts = [1,0,0,-1]
          break
        case 9:
          app.check(w.testClock.running, "scheduled checks still active")
          app.check(w.testBanner.width <= w.testBanner.parent.width && w.testAction.width === w.testBanner.width,
            "large text fits narrow popup")
          const longVersion = w.testList.itemAtIndex(0).children[1]
          app.check(!longVersion.truncated && longVersion.lineCount > 1, "long version wraps")
          app.showHint(w.testActionHint)
          break
        case 10:
          app.checkHint(w.testActionHint)
          const hintTop = w.testActionHint.contentItem.mapToItem(w.testAction, 0, 0).y - w.testActionHint.topPadding
          app.check(hintTop >= w.testAction.height - 1, "review hint leaves update details visible")
          w.testActionHint.requested = false
          app.showHint(w.testGithubHint)
          break
        case 11:
          app.checkHint(w.testGithubHint)
          app.check(w.testGithubHint.contentItem.lineCount > 1, "long URL wraps")
          w.testGithubHint.requested = false
          app.showHint(w.testSources.itemAt(w.sources.findIndex(s => s.action === "w")).testHint)
          break
        case 12:
          const firmwareHint = w.testSources.itemAt(w.sources.findIndex(s => s.action === "w")).testHint
          app.checkHint(firmwareHint)
          firmwareHint.requested = false
          w.packages = [[], [], []]
          w.counts = [0,0,0,0]
          w.taskFailure = "sessionFailed"
          app.showHint(w.testActionHint)
          break
        case 13:
          app.checkHint(w.testActionHint)
          app.check(w.testActionHint.text === "Check all detected sources", "check hint follows action")
          w.packages = [["sample 1 → 2"], [], []]
          w.popupOpen = false
          app.check(!w.testTwinkle.running, "closing stops twinkle")
          app.check(w.testClock.interval === 60000 && w.testClock.repeat, "local deadline check every minute")
          w.testClock.interval = 60
          w.lastCheck = Date.now() - 8 * 3600000
          break
        case 14:
          app.check(w.lastCheck < Date.now() - 7 * 3600000, "short sleep keeps the original deadline")
          // Jump across the deadline with no signal from NetworkManager.
          w.lastCheck -= 5 * 3600000
          break
        case 15:
          app.check(Date.now() - w.lastCheck < 60000 && w.testClock.running, "catch up once after sleep with link up")
          w.testClock.interval = 60000
          w.testNetwork.connectivity = NetworkConnectivity.None
          w.lastCheck = Date.now() - 48 * 3600000
          break
        case 16:
          app.check(!w.testClock.running, "wait for network")
          w.testNetwork.connectivity = NetworkConnectivity.Portal
          app.check(!w.testClock.running, "wait for captive portal")
          w.testNetwork.connectivity = NetworkConnectivity.Full
          break
        case 17:
          app.check(Date.now() - w.lastCheck < 60000, "catch up on reconnect without waiting for the next tick")
          w.testNetwork.connectivity = NetworkConnectivity.None
          w.testNetwork.connectivity = NetworkConnectivity.Full
          break
        case 18:
          w.settings = {mode:"Manual"}
          w.lastCheck = Date.now() - 13 * 3600000
          w.testNetwork.connectivity = NetworkConnectivity.None
          w.testNetwork.connectivity = NetworkConnectivity.Full
          break
        case 19:
          app.check(!w.testClock.running, "manual stays manual after reconnect")
          w.settings = {mode:"Offline"}
          w.testNetwork.connectivity = NetworkConnectivity.None
          w.testNetwork.connectivity = NetworkConnectivity.Full
          break
        case 20:
          app.check(!w.testClock.running && Date.now() - w.lastCheck >= 13 * 3600000, "offline ignores reconnect")
          w.testNetwork.connectivity = NetworkConnectivity.Limited
          w.testNetwork.connectivityCheckEnabled = false
          app.check(w.networkReady, "disabled connectivity tests do not block a connected link")
          w.testNetwork.backend = NetworkBackendType.None
          w.testNetwork.connectivity = NetworkConnectivity.None
          app.check(w.networkReady, "wall clock fallback without NetworkManager")
          console.log("WIDGET_PASS")
          Qt.quit()
      }
    }
  }
}
QML
timeout 15 quickshell -p "$tmp/config" --no-color >"$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
if ! grep -q WIDGET_PASS "$tmp/log" || grep -Eq 'FAILED|TypeError|ReferenceError|Binding loop' "$tmp/log"; then
  cat "$tmp/log"
  exit 1
fi
# One explicit scheduled fixture, one wake and one overdue reconnect.
[[ $(wc -l < "$HOME/checks") == 3 ]]
[[ $(wc -l < "$HOME/toasts") == 1 ]]
grep -q -- '--transient upd8 5002' "$HOME/toasts"
if grep -Eq 'img|bad|sample|Firmware|example' "$HOME/toasts"; then exit 1; fi
echo WIDGET_PASS
