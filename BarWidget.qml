// SPDX-License-Identifier: GPL-3.0-only
pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "io.github.blockdyor.upd8"
  implicitWidth: trigger.implicitWidth
  implicitHeight: trigger.implicitHeight
  property bool popupOpen: false
  property var counts: []
  property string checked: ""
  readonly property string symbol: {
    switch (settings?.icon) {
      case "Flat": return "󰃨"
      case "Vertical": return "󰓦"
      case "Fine": return ""
      default: return ""
    }
  }
  readonly property string mode: settings?.mode ?? "Every 12 hours"
  readonly property bool offline: mode === "Offline"
  readonly property int total: counts.reduce((sum, n) => sum + Math.max(n, 0), 0)
  readonly property bool partial: counts.includes(-1)
  readonly property string script: decodeURIComponent(Qt.resolvedUrl("upd8.sh").toString().slice(7))

  readonly property bool busy: scan.running || task.running
  readonly property bool animating: checking || task.running
  readonly property bool checking: scan.running && scan.command[2] !== "cached"
  readonly property string summary: task.running ? tr.t("working") : checking ? tr.t("busy")
    : !counts.length ? tr.t("unchecked")
    : counts.every(n => n < 0) ? tr.t("unknown")
    : total === 0 && !partial ? tr.t("current")
    : tr.t("total") + " " + total + (partial ? "  ·  " + tr.t("partial") : "")

  function close() { popupOpen = false }
  property double lastCheck: 0
  property var packages: [[], [], []]
  property var inventory: []
  property bool loaded: false
  property bool launchFailed: false
  readonly property var changes: inventory.filter(p => p[2] !== "?" && p[1] !== p[2])
  readonly property var rows: {
    const names = ["Arch", "AUR", "Flatpak"]
    const lines = []
    packages.forEach((list, i) => list.forEach(line => {
      const split = line.indexOf(" ")
      lines.push(names[i] + " · " + (split < 0 ? line : line.slice(0, split) + "\n" + line.slice(split + 1)))
    }))
    return lines.concat(changes.map(p => p[0] + "\n" + p[1] + " → " + p[2]
      + (p[0] === moduleName ? "\n" + tr.t("self") : "")))
  }

  function schedule() {
    clock.stop()
    if (!loaded || mode !== "Every 12 hours" || busy) return
    const delay = lastCheck + 43200000 - Date.now()
    clock.interval = Math.max(100, Math.min(43200000, delay))
    clock.start()
  }
  function refresh(automatic = false) {
    if (offline || busy || !loaded) return
    launchFailed = false
    clock.stop()
    scan.command = ["bash", root.script, automatic ? "scheduled" : "refresh"]
    scan.running = true
  }
  readonly property string plan: (counts[0] > 0 || counts[1] > 0 ? "s" : "")
    + (counts[2] > 0 ? "f" : "") + (changes.length ? "p" : "")
  // Local reconciliation never contacts an update source or resets the schedule.
  function reconcile() {
    if (!loaded || busy || !total) return
    scan.command = ["bash", root.script, "cached"]
    scan.running = true
  }
  onPopupOpenChanged: if (popupOpen) reconcile()
  Process {
    running: root.counts[0] > 0 || root.counts[1] > 0
    command: ["inotifywait", "-qm", "-e", "delete", "--format", "%f", "/var/lib/pacman"]
    stdout: SplitParser {
      onRead: data => { if (data === "db.lck") root.reconcile() }
    }
  }
  function launch() {
    if (offline || busy || !plan) return
    launchFailed = false
    close()
    task.command = ["bash", root.script, "launch", root.plan]
    task.running = true
  }

  Process {
    id: task
    onExited: function(exitCode, exitStatus) {
      root.launchFailed = exitCode !== 0 && exitCode !== 3
      if (root.launchFailed) root.popupOpen = true
      Qt.callLater(() => {
        root.reconcile()
        root.schedule()
      })
    }
  }

  Commons.Translations { id: tr; directory: Qt.resolvedUrl("i18n") }
  Component.onCompleted: scan.running = true
  onModeChanged: schedule()
  Timer {
    id: clock
    onTriggered: root.refresh(true)
  }
  Process {
    id: scan
    command: ["bash", root.script, "cached"]
    stdout: StdioCollector {
      onStreamFinished: {
        try {
          if (!text.trim() && !root.loaded) return
          const data = JSON.parse(text)
          if (!Number.isInteger(data.time) || data.time <= 0 || data.time * 1000 > Date.now()
              || !Array.isArray(data.counts) || data.counts.length !== 4
              || !data.counts.every(n => Number.isInteger(n) && n >= -1 && n <= 100000)
              || !Array.isArray(data.packages) || data.packages.length !== 3
              || !data.packages.every(a => Array.isArray(a) && a.length <= 5000 && a.every(s => typeof s === "string" && s.length <= 240))
              || !Array.isArray(data.plugins) || data.plugins.length > 1000
              || !data.plugins.every(p => Array.isArray(p) && p.length === 3 && p.every(s => typeof s === "string" && s.length <= 255)))
            throw new Error("Invalid snapshot")
          root.packages = data.packages
          root.inventory = data.plugins
          root.counts = data.counts
          root.lastCheck = data.time * 1000
          root.checked = Qt.formatDateTime(new Date(root.lastCheck), "MM-dd hh:mm")
        } catch (error) {
          root.counts = [-1, -1, -1, -1]
          root.packages = [[], [], []]
          root.inventory = []
          root.lastCheck = root.loaded ? Date.now() : 0
        } finally {
          root.loaded = true
          Qt.callLater(root.schedule)
        }
      }
    }
  }
  WidgetButton {
    id: trigger
    anchors.fill: parent
    bar: root.bar
    text: root.symbol
    textRotation: motion.angle
    // Avoid a flash for checks that complete immediately.
    Timer {
      id: startDelay
      interval: Style.duration(120)
      onTriggered: motion.ready = root.animating
    }
    Connections {
      target: root
      function onAnimatingChanged() {
        if (root.animating) startDelay.restart()
        else {
          startDelay.stop()
          motion.ready = false
        }
      }
    }
    FrameAnimation {
      id: motion
      // Only rotate the optically centered glyph. The hit area stays fixed.
      property real angle: 0
      property real speed: 0
      property real remaining: 0
      property real coast: 0
      property real stopTime: 0
      property real startAngle: 0
      property bool ready: false
      readonly property bool spinning: ready && !Style.reduceMotion
      running: spinning || remaining > 0
      onSpinningChanged: {
        if (spinning) {
          remaining = 0
        } else if (Style.reduceMotion || !speed) {
          angle = speed = remaining = 0
        } else {
          // Both arrows are identical after a half turn. Land on the next pair.
          coast = 180 - angle % 180
          startAngle = angle
          stopTime = Math.min(Style.duration(580) / 1000, 2 * coast / speed)
          remaining = 1
        }
      }
      onTriggered: {
        const dt = Math.min(frameTime, 0.05)
        if (Style.reduceMotion) {
          angle = speed = remaining = 0
        } else if (spinning) {
          speed += (360 - speed) * (1 - Math.exp(-dt / 0.07))
          angle = (angle + speed * dt) % 360
        } else {
          // Match the incoming angular speed, then coast to zero without snapping.
          remaining = Math.max(0, remaining - dt / stopTime)
          const t = 1 - remaining
          angle = startAngle + coast * t * t * (3 - 2 * t)
            + speed * stopTime * t * remaining * remaining
          if (!remaining) angle = speed = 0
        }
      }
    }
    active: root.total > 0
    readonly property bool darkBar: foreground.hslLightness > 0.5
    activeColor: root.total >= 10 ? (darkBar ? "#ff636d" : "#b91435")
               : root.total >= 5 ? (darkBar ? "#ff943d" : "#bc4700")
               : (darkBar ? "#ffdb57" : "#926900")
    tooltipText: "upd8 · " + root.summary
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.refresh()
      else root.popupOpen = !root.popupOpen
    }
  }
  PopupCard {
    id: card
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: card.fittedContentWidth(Style.space(330))
    contentHeight: card.fittedContentHeight(panel.implicitHeight)
    Column {
      id: panel
      width: parent.width
      spacing: Style.space(10)
      component LabelText: Text {
        textFormat: Text.PlainText
        color: Commons.Color.popups.text // qmllint disable missing-property
        font.family: Style.font.family // qmllint disable missing-property
        font.pixelSize: Style.font.body // qmllint disable missing-property
        elide: Text.ElideRight
      }
      Item {
        width: parent.width
        implicitHeight: Math.max(title.implicitHeight, maker.height)
        LabelText {
          id: title
          anchors.verticalCenter: parent.verticalCenter
          text: root.symbol + "  upd8"
          font.bold: true
          font.pixelSize: Style.font.subtitle // qmllint disable missing-property
        }
        Button {
          id: maker
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: "@blockdyor"
          tooltipText: "https://github.com/blockdyor"
          onClicked: {
            root.close()
            Qt.openUrlExternally("https://github.com/blockdyor")
          }
        }
      }
      Rectangle { width: parent.width; height: Style.space(2); color: "#f7931a" }
      LabelText {
        width: parent.width
        text: root.summary
        font.bold: true
      }
      Flickable {
        id: details
        visible: root.rows.length > 0
        width: parent.width
        height: Math.min(Style.space(150), contentHeight)
        contentHeight: lines.implicitHeight
        contentWidth: width
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        onContentHeightChanged: contentY = 0
        Column {
          id: lines
          width: parent.width
          spacing: Style.space(7)
          Repeater {
            model: root.rows
            delegate: LabelText {
              required property string modelData
              width: lines.width
              text: modelData
              wrapMode: Text.WrapAnywhere
              elide: Text.ElideNone
            }
          }
        }
      }
      LabelText { visible: root.launchFailed; text: tr.t("failed") }
      LabelText {
        width: parent.width
        text: tr.t(root.offline ? "offline" : root.mode === "Manual" ? "manual" : "auto") + "   " + root.checked
      }
      LabelText {
        visible: root.partial
        width: parent.width
        wrapMode: Text.Wrap
        text: tr.t("unknown") + " " + ["Arch", "AUR", "Flatpak", tr.t("plugins")]
          .filter((name, i) => root.counts[i] < 0).join(", ")
      }
      Button {
        id: updateAction
        width: parent.width
        enabled: !root.offline && !root.busy && root.plan.length > 0
        active: enabled
        bordered: true
        text: tr.t("update")
        tooltipText: tr.t("confirm")
        onClicked: root.launch()
      }
    }
  }
}
