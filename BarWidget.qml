// SPDX-License-Identifier: GPL-3.0-only
pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "io.github.blockdyor.upd8"
  // Keep the version in the loaded component. Reading manifest.json would
  // report the new files even when the shell is still running older QML.
  readonly property string widgetVersion: "0.2.1"
  Commons.ShellIpc {
    target: root.moduleName
    function version(): string { return root.widgetVersion }
  }
  implicitWidth: trigger.implicitWidth
  implicitHeight: trigger.implicitHeight
  property bool popupOpen: false
  property bool verifying: false
  property var counts: []
  property var extra: ({})
  readonly property string checked: lastCheck > 0 && counts.length
    ? new Date(lastCheck).toLocaleString(Qt.locale(Commons.I18n.formatLocale), "MM-dd hh:mm") : ""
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
  readonly property string scope: settings?.scope === "Core only" ? "core" : "all"
  readonly property var providers: ({
    firmware: [tr.t("firmware"), "w", "fwupdmgr refresh · fwupdmgr get-updates"],
    mise: ["mise", "m", "mise outdated --global"],
    uv: ["uv", "u", "uv tool list --outdated"],
    npm: ["npm", "n", "npm outdated --global"],
    brew: ["Homebrew", "b", "brew outdated"],
    snap: ["Snap", "a", "snap refresh --list"]
  })
  // Keep the action codes and labels local. A result can only supply data.
  readonly property var sources: {
    const list = [
      {name: tr.t("arch"), shortName: "Arch", action: "s", check: "checkupdates --nocolor", rows: packages[0]},
      {name: "AUR", action: "s", check: "yay -Qua", rows: packages[1]},
      {name: "Flatpak", action: "f", check: "flatpak remote-ls --updates", rows: packages[2]},
      {name: tr.t("plugins"), action: "p", check: "git ls-remote · GitHub", rows: changes}
    ]
    list.forEach((source, i) => { source.failed = counts[i] < 0 })
    if (scope === "core") return list
    for (const key of Object.keys(providers)) {
      if (extra[key] === undefined) continue
      const [name, action, check] = providers[key]
      const value = extra[key]
      list.push({ name, action, check, failed: value === null, rows: Array.isArray(value) ? value : [],
        note: typeof value === "string" ? tr.t(value) : "" })
    }
    return list
  }
  readonly property int total: sources.reduce((sum, source) => sum + source.rows.length, 0)
  readonly property bool partial: sources.some(source => source.failed)
  readonly property string script: decodeURIComponent(Qt.resolvedUrl("upd8.sh").toString().slice(7))

  readonly property bool busy: scan.running || task.running
  readonly property bool animating: checking || task.running
  readonly property bool checking: scan.running && scan.command[2] !== "cached"
  readonly property string summary: task.running ? tr.t("working") : checking ? tr.t("busy")
    : !counts.length ? tr.t("unchecked")
    : !total && sources.every(s => s.failed || s.note) ? tr.t("unknown")
    : total === 0 && !partial ? tr.t("current")
    : resultSummary
  readonly property string resultSummary: updateCount(total) + (partial ? " · " + tr.t("partial") : "")

  function close() { popupOpen = false }
  property double lastCheck: 0
  property var packages: [[], [], []]
  property var inventory: []
  property bool loaded: false
  property string taskFailure: ""
  readonly property var changes: inventory.filter(p => p[2] !== "?" && p[1] !== p[2])

  function updateCount(n) {
    return tr.tn("updates", n).arg(Commons.I18n.formatNumber(n))
  }
  function sourceStatus(source) {
    if (!counts.length) return tr.t(checking ? "busy" : "unchecked")
    if (source.note) return source.note
    const n = source.rows.length
    if (!n) return tr.t(source.failed ? "unknown" : "current")
    return updateCount(n) + (source.failed ? " · " + tr.t("partial") : "")
  }
  function notifyUpdates() {
    // Desktop history and lock screens should not expose the machine inventory.
    Quickshell.execDetached(["omarchy-notification-send", "--app-name", "upd8", "-g", symbol,
      "-u", "normal", "--transient", "upd8", resultSummary])
  }

  // Resolve only the rows ListView needs, even for thousands of packages.
  function rowAt(index) {
    if (index < 0) return ""
    for (const source of sources) {
      if (index < source.rows.length) {
        const row = source.rows[index]
        if (typeof row === "string")
          return (source.action === "s" && source.name !== "AUR" ? "Arch" : source.name)
            + " · " + row.replace(" ", "\n")
        return source.name + " · " + row[0] + "\n" + (row[1] ? row[1] + " → " : "") + row[2]
          + (source.action === "p" && row[0] === moduleName ? "\n" + tr.t("self") : "")
      }
      index -= source.rows.length
    }
    return ""
  }
  function validExtras(value) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return false
    return Object.keys(value).every(key => {
      if (!Object.keys(providers).includes(key)) return false
      const rows = value[key]
      return rows === null || rows === "unchecked" || (key === "firmware" && ["missing", "unsupported"].includes(rows))
        || (Array.isArray(rows) && rows.length <= 1000 && rows.every(row =>
          Array.isArray(row) && row.length === 3 && row.every(s => typeof s === "string" && s.length <= 120)))
    })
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
    taskFailure = ""
    clock.stop()
    scan.command = ["bash", root.script, automatic ? "scheduled" : "refresh", scope]
    scan.running = true
  }
  readonly property string plan: "sfpmunbaw".split("").filter(code =>
    sources.some(s => s.action === code && s.rows.length > 0)).join("")
  // Local reconciliation never contacts an update source or resets the schedule.
  function reconcile() {
    if (!loaded || busy) return
    scan.command = ["bash", root.script, "cached", root.scope]
    scan.running = true
  }
  onPopupOpenChanged: {
    if (popupOpen && total) reconcile()
    if (!popupOpen) verifying = false
  }
  onVerifyingChanged: sourceView.contentY = 0
  onScopeChanged: if (loaded) reconcile()
  Process {
    running: root.counts[0] > 0 || root.counts[1] > 0
    command: ["inotifywait", "-qm", "-e", "delete", "--format", "%f", "/var/lib/pacman"]
    stdout: SplitParser {
      onRead: data => { if (data === "db.lck") root.reconcile() }
    }
  }
  function launch() {
    if (offline || busy || !plan) return
    taskFailure = ""
    close()
    task.command = ["bash", root.script, "launch", root.plan]
    task.running = true
  }

  Process {
    id: task
    onExited: function(exitCode, exitStatus) {
      root.taskFailure = exitCode === 0 ? "" : exitCode === 3 ? "sessionFailed" : "failed"
      if (root.taskFailure) root.popupOpen = true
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
    command: ["bash", root.script, "cached", root.scope]
    stdout: StdioCollector {
      onStreamFinished: {
        try {
          if (!text.trim() && !root.loaded) return
          const data = JSON.parse(text)
          if (scan.command[2] === "cached" && data.detected && root.validExtras(data.detected)) {
            root.extra = data.detected
            return
          }
          if (!root.validExtras(data.extra ?? {}) || !Number.isInteger(data.time) || data.time <= 0 || data.time * 1000 > Date.now()
              || !Array.isArray(data.counts) || data.counts.length !== 4
              || !data.counts.every(n => Number.isInteger(n) && n >= -1 && n <= 100000)
              || !Array.isArray(data.packages) || data.packages.length !== 3
              || !data.packages.every(a => Array.isArray(a) && a.length <= 5000 && a.every(s => typeof s === "string" && s.length <= 240))
              || !Array.isArray(data.plugins) || data.plugins.length > 1000
              || !data.plugins.every(p => Array.isArray(p) && p.length === 3 && p.every(s => typeof s === "string" && s.length <= 255)))
            throw new Error("Invalid snapshot")
          root.extra = data.extra ?? {}
          root.packages = data.packages
          root.inventory = data.plugins
          root.counts = data.counts
          root.lastCheck = data.time * 1000
          if (data.fresh === true) details.positionViewAtBeginning()
          if (!root.offline && scan.command[2] !== "cached" && data.fresh === true && root.total > 0
              && root.settings?.notifications !== "Off") Qt.callLater(root.notifyUpdates)
        } catch (error) {
          root.extra = ({})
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
    ColumnLayout {
      id: panel
      anchors.fill: parent
      spacing: Style.space(8)
      component LabelText: Text {
        textFormat: Text.PlainText
        color: Commons.Color.popups.text // qmllint disable missing-property
        font.family: Style.font.family // qmllint disable missing-property
        font.pixelSize: Style.font.body // qmllint disable missing-property
        elide: Text.ElideRight
      }
      Rectangle {
        id: banner
        Layout.fillWidth: true
        implicitHeight: Math.max(Style.space(38), title.implicitHeight + Style.space(14))
        readonly property color ink: trigger.active && trigger.useActiveColor ? trigger.activeColor : trigger.foreground
        radius: Style.cornerRadius
        clip: true
        gradient: Gradient {
          orientation: Gradient.Horizontal
          GradientStop { position: 0; color: Util.alpha(banner.ink, 0.21) }
          GradientStop { position: 0.5; color: Util.alpha(banner.ink, 0.07) }
          GradientStop { position: 1; color: Util.alpha(banner.ink, 0.16) }
        }

        // One clock for the whole field. Fixed positions keep the text clear
        // and give reduced-motion users the same composition at rest.
        Timer {
          id: twinkle
          property int frame: 0
          interval: Style.duration(125)
          repeat: true
          running: root.popupOpen && !Style.reduceMotion
          onTriggered: frame = (frame + 1) % 48
        }
        Repeater {
          model: 29
          delegate: LabelText {
            required property int index
            readonly property real phase: (index * 17 + twinkle.frame * (2 + index % 3)) % 48
            readonly property real light: (1 - Math.cos(phase * Math.PI / 24)) / 2
            readonly property real center: banner.width * (index + 0.5) / 29
            readonly property bool edge: (center > title.x - Style.space(8) && center < title.x + title.width + Style.space(8))
              || (center > totalLabel.x - Style.space(8) && center < totalLabel.x + totalLabel.width + Style.space(8))
            readonly property bool bright: edge ? index % 5 === 1 : index % 3 !== 0
            readonly property real inset: 0.10 + ((index * 3) % 7) * 0.012
            x: Math.round(center - width / 2)
            y: Math.round(banner.height * (edge ? (index % 2 ? 1 - inset : inset)
              : 0.16 + ((index * 7) % 11) * 0.068) - height / 2)
            text: !bright || light < 0.4 ? "·" : light < 0.8 ? "+" : "✦"
            color: banner.ink
            opacity: (edge ? 0.16 : 0.28) + light * (edge ? 0.45 : 0.72)
            font.pixelSize: bright && !edge ? Style.font.body : Style.font.caption
          }
        }
        LabelText {
          id: title
          anchors.left: parent.left
          anchors.leftMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          text: root.symbol + "  upd8"
          font.bold: true
          font.pixelSize: Style.font.subtitle // qmllint disable missing-property
        }
        LabelText {
          id: totalLabel
          anchors.right: parent.right
          anchors.rightMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          width: Math.min(implicitWidth, Math.max(0, banner.width - title.width - Style.space(32)))
          text: root.total || (root.counts.length && !root.partial) ? root.resultSummary : root.summary
          font.bold: true
          fontSizeMode: Text.HorizontalFit
          minimumPixelSize: Style.font.caption // qmllint disable missing-property
        }
      }
      Flickable {
        id: sourceView
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(overview.implicitHeight, Style.space(root.verifying ? 320 : 210))
        Layout.minimumHeight: Style.space(36)
        contentWidth: width
        contentHeight: overview.implicitHeight
        clip: true
        interactive: contentHeight > height
        boundsBehavior: Flickable.StopAtBounds
        Controls.ScrollBar.vertical: Controls.ScrollBar {
          id: sourceScroll
          policy: sourceView.interactive ? Controls.ScrollBar.AlwaysOn : Controls.ScrollBar.AlwaysOff
        }
        Column {
          id: overview
          width: sourceView.width - (sourceView.interactive ? sourceScroll.width + Style.space(4) : 0)
          spacing: Style.space(root.verifying ? 9 : 4)
          LabelText {
            visible: root.verifying
            width: parent.width
            text: tr.t("privacy")
            wrapMode: Text.Wrap
            elide: Text.ElideNone
          }
          Repeater {
            model: root.sources
            delegate: Item {
              id: sourceRow
              required property int index
              required property var modelData
              width: overview.width
              implicitHeight: Math.max(sourceName.implicitHeight, status.implicitHeight)
                + (root.verifying ? commandLabel.implicitHeight : 0)
              LabelText {
                id: commandLabel
                anchors.bottom: parent.bottom
                width: parent.width
                visible: root.verifying
                opacity: 0.8
                text: sourceRow.modelData.check
                wrapMode: Text.Wrap
                elide: Text.ElideNone
              }
              LabelText {
                id: sourceName
                text: sourceRow.modelData.name
                width: Math.max(0, parent.width - status.width - Style.space(5))
              }
              LabelText {
                id: status
                anchors.right: parent.right
                text: root.sourceStatus(sourceRow.modelData)
                font.bold: sourceRow.modelData.rows.length > 0
                opacity: font.bold ? 1 : 0.75
              }
              HoverHandler {
                id: hover
                cursorShape: status.font.bold ? Qt.PointingHandCursor : Qt.ArrowCursor
              }
              PanelToolTip { visible: !root.verifying && hover.hovered; text: sourceRow.modelData.check }
              TapHandler {
                enabled: status.font.bold
                onTapped: {
                  root.verifying = false
                  const first = root.sources.slice(0, sourceRow.index).reduce((sum, s) => sum + s.rows.length, 0)
                  details.positionViewAtIndex(first, ListView.Beginning)
                }
              }
            }
          }
        }
      }
      Rectangle {
        Layout.fillWidth: true
        visible: !root.verifying && root.total > 0
        implicitHeight: Style.space(1)
        color: Commons.Color.popups.text // qmllint disable missing-property
        opacity: 0.22
      }
      ListView {
        id: details
        visible: !root.verifying && count > 0
        Layout.fillWidth: true
        Layout.minimumHeight: Math.min(Style.space(40), contentHeight)
        Layout.preferredHeight: Math.min(Style.space(150), Math.max(1, contentHeight))
        spacing: Style.space(7)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: root.total
        Controls.ScrollBar.vertical: Controls.ScrollBar {
          id: scroll
          policy: details.contentHeight > details.height ? Controls.ScrollBar.AlwaysOn : Controls.ScrollBar.AlwaysOff
          minimumSize: 0.08
        }
        delegate: LabelText {
          required property int index
          width: details.width - scroll.width - Style.space(4)
          text: root.rowAt(index)
          wrapMode: Text.WrapAnywhere
          elide: Text.ElideNone
        }
      }
      RowLayout {
        Layout.fillWidth: true
        visible: root.verifying
        Button {
          text: tr.t("files")
          bordered: true
          onClicked: {
            root.close()
            Qt.openUrlExternally(Qt.resolvedUrl("."))
          }
        }
        Item { Layout.fillWidth: true }
        Button {
          text: tr.t("back")
          onClicked: root.verifying = false
        }
      }
      LabelText {
        Layout.fillWidth: true
        visible: root.taskFailure !== ""
        text: visible ? tr.t(root.taskFailure) : ""
        wrapMode: Text.Wrap
      }
      Item {
        Layout.fillWidth: true
        implicitHeight: Math.max(modeLabel.implicitHeight, info.implicitHeight)
        opacity: 0.8
        LabelText {
          id: modeLabel
          anchors.verticalCenter: parent.verticalCenter
          text: tr.t(root.offline ? "offline" : root.mode === "Manual" ? "manual" : "auto")
        }
        Button {
          id: info
          anchors.left: modeLabel.right
          anchors.leftMargin: Style.space(4)
          anchors.verticalCenter: parent.verticalCenter
          horizontalPadding: Style.space(3)
          verticalPadding: 0
          iconText: "󰋽"
          tooltipText: tr.t(root.verifying ? "back" : "verifyHint")
          onClicked: root.verifying = !root.verifying
        }
        LabelText {
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: root.checked
        }
      }
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(6)
        Button {
          Layout.fillWidth: true
          enabled: root.loaded && !root.offline && !root.busy
          bordered: true
          text: root.checking ? tr.t("busy") : tr.t("check")
          tooltipText: tr.t(root.scope === "core" ? "coreHint" : "checkHint")
          onClicked: root.refresh()
        }
        Button {
          Layout.fillWidth: true
          enabled: !root.offline && !root.busy && root.plan.length > 0
          active: enabled
          bordered: true
          text: task.running ? tr.t("working") : tr.t("update")
          tooltipText: tr.t("confirm")
          onClicked: root.launch()
        }
      }
      RowLayout {
        Layout.fillWidth: true
        Button {
          Layout.alignment: Qt.AlignLeft
          iconText: ""
          iconSize: Style.font.body
          text: tr.t("github") + "  "
          fontSize: Style.font.caption
          horizontalPadding: Style.space(2)
          verticalPadding: Style.space(1)
          foreground: Util.alpha(Commons.Color.popups.text, hot || activeFocus ? 1 : 0.7)
          tooltipText: "https://github.com/blockdyor/upd8"
          focusable: true
          onClicked: {
            root.close()
            Qt.openUrlExternally(tooltipText)
          }
        }
        Item { Layout.fillWidth: true }
        LabelText {
          text: "v" + root.widgetVersion
          font.pixelSize: Style.font.caption
          opacity: 0.7
        }
      }
    }
  }
}
