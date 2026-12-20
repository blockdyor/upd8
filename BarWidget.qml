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

  readonly property string summary: scan.running ? tr.t("busy")
    : !counts.length ? tr.t("unchecked")
    : counts.every(n => n < 0) ? tr.t("unknown")
    : tr.t("total") + " " + total + (partial ? "  ·  " + tr.t("partial") : "")

  function close() { popupOpen = false }
  function refresh() {
    if (!offline && !scan.running) scan.running = true
  }
  function launch(action) {
    if (offline || !bar || scan.running) return
    close()
    bar.run("omarchy-launch-floating-terminal-with-presentation " + action) // qmllint disable missing-property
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
        enabled: !root.offline && !scan.running
        text: tr.t(scan.running ? "busy" : "check")
        onClicked: root.refresh()
      }
      Row {
        width: parent.width
        spacing: Style.space(6)
        enabled: !root.offline && !scan.running
        Button {
          width: (parent.width - parent.spacing) / 2
          bordered: true
          text: tr.t("system")
          onClicked: root.launch("omarchy update")
        }
        Button {
          width: (parent.width - parent.spacing) / 2
          bordered: true
          text: "Flatpak"
          onClicked: root.launch("flatpak update")
        }
      }
      Button {
        width: parent.width
        bordered: true
        enabled: !root.offline && !scan.running
        text: tr.t("review")
        onClicked: root.launch("bash '\"$HOME/.config/omarchy/plugins/io.github.blockdyor.upd8/upd8.sh\"' review")
      }
    }
  }
}
