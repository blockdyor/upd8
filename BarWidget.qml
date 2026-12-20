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
  readonly property string mode: settings?.mode ?? "Manual"
  readonly property bool offline: mode === "Offline"
  readonly property int total: counts.reduce((sum, n) => sum + Math.max(n, 0), 0)
  readonly property bool partial: counts.includes(-1)
  readonly property string script: decodeURIComponent(Qt.resolvedUrl("upd8.sh").toString().slice(7))

  readonly property bool busy: scan.running || task.running
  readonly property string summary: task.running ? tr.t("working") : scan.running ? tr.t("busy")
    : !counts.length ? tr.t("unchecked")
    : counts.every(n => n < 0) ? tr.t("unknown")
    : tr.t("total") + " " + total + (partial ? "  ·  " + tr.t("partial") : "")

  function close() { popupOpen = false }
  function refresh() {
    if (!offline && !busy) scan.running = true
  }
  function launch(action) {
    if (offline || busy) return
    close()
    task.command = ["bash", root.script, "launch", action]
    task.running = true
  }

  Process {
    id: task
    onExited: function(exitCode, exitStatus) {
      if (exitCode === 0) Qt.callLater(root.refresh)
    }
  }

  Commons.Translations { id: tr; directory: Qt.resolvedUrl("i18n") }
  Timer {
    interval: 43200000
    running: root.mode === "Every 12 hours"
    triggeredOnStart: true
    repeat: true
    onTriggered: root.refresh()
  }
  Process {
    id: scan
    command: ["bash", root.script, "check"]
    stdout: StdioCollector {
      onStreamFinished: {
        const output = text.trim()
        root.counts = /^(?:-1|[0-9]{1,6})(?: (?:-1|[0-9]{1,6})){3}$/.test(output)
          ? output.split(" ").map(Number) : [-1, -1, -1, -1]
        root.checked = Qt.formatDateTime(new Date(), "MM-dd hh:mm")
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
      onTriggered: motion.ready = root.busy
    }
    Connections {
      target: root
      function onBusyChanged() {
        if (root.busy) startDelay.restart()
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
      LabelText { width: parent.width; text: root.summary; font.bold: true }
      Repeater {
        model: ["Arch Linux", "AUR", "Flatpak", tr.t("plugins")]
        delegate: Item {
          id: provider
          required property string modelData
          required property int index
          width: panel.width
          implicitHeight: name.implicitHeight
          LabelText { id: name; text: provider.modelData }
          LabelText {
            anchors.right: parent.right
            font.bold: true
            text: root.counts.length ? (root.counts[provider.index] < 0 ? "?" : String(root.counts[provider.index])) : "—"
          }
        }
      }
      LabelText {
        width: parent.width
        text: tr.t(root.offline ? "offline" : root.mode === "Manual" ? "manual" : "auto") + "   " + root.checked
      }
      LabelText { visible: root.partial; text: tr.t("unknown") }
      Button {
        width: parent.width
        bordered: true
        enabled: !root.offline && !root.busy
        text: tr.t(scan.running ? "busy" : "check")
        onClicked: root.refresh()
      }
      Row {
        width: parent.width
        spacing: Style.space(6)
        enabled: !root.offline && !root.busy
        Button {
          width: (parent.width - parent.spacing) / 2
          bordered: true
          text: tr.t("system")
          onClicked: root.launch("system")
        }
        Button {
          width: (parent.width - parent.spacing) / 2
          bordered: true
          text: "Flatpak"
          onClicked: root.launch("flatpak")
        }
      }
      Button {
        width: parent.width
        bordered: true
        enabled: !root.offline && !root.busy
        text: tr.t("review")
        onClicked: root.launch("review")
      }
    }
  }
}
