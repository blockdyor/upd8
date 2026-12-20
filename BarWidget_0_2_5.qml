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
  readonly property string widgetVersion: "0.2.5"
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
    npm: [tr.t("globalNpm"), "n", "npm outdated --global"],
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
    for (const key of scope === "core" ? [] : Object.keys(providers)) {
      if (extra[key] === undefined) continue
      const [name, action, check] = providers[key]
      const value = extra[key]
      // A completed firmware check can have no offers and no covered devices.
      // Keep coverage in the tooltip and info view alongside the commands.
      const noCoverage = value === "unsupported"
      list.push({ name, shortName: key === "npm" ? "npm" : name, action,
        check: noCoverage ? check + "\n" + tr.t("unsupported") : check,
        failed: value === null, unchecked: value === "unchecked", rows: Array.isArray(value) ? value : [],
        note: typeof value === "string" && !noCoverage ? tr.t(value) : "" })
    }
    // Keep pending rows above the fold without changing the order of actions.
    return list.filter(s => s.rows.length > 0).concat(list.filter(s => !s.rows.length))
  }
  readonly property int total: sources.reduce((sum, source) => sum + source.rows.length, 0)
  readonly property bool partial: sources.some(source => source.failed || source.unchecked)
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
    if (checking) return tr.t("busy")
    if (!counts.length) return tr.t("unchecked")
    if (source.note) return source.note
    const n = source.rows.length
    if (!n) return tr.t(source.failed ? "unknown" : "current")
    return updateCount(n) + (source.failed ? " · " + tr.t("partial") : "")
  }
  function notifyUpdates() {
    if (offline || settings?.notifications === "Off" || total === 0) return
    // Desktop history and lock screens should not expose the machine inventory.
    Quickshell.execDetached(["omarchy-notification-send", "--app-name", "upd8", "-g", symbol,
      "-u", "normal", "--transient", "upd8", resultSummary])
  }

  // Resolve only the rows ListView needs, even for thousands of packages.
  function rowAt(index) {
    for (const source of sources) {
      if (index >= 0 && index < source.rows.length) {
        const row = source.rows[index]
        const prefix = (source.shortName ?? source.name) + "/"
        if (typeof row === "string") {
          if (source.action === "f") {
            const ref = row.match(/^(\S+)\/[^/ ]+\/[^/ ]+ ([a-f0-9]{12,64})(?: (.*))?$/)
            if (ref) return { name: prefix + ref[1], version: ref[3] || ref[2] }
          }
          const split = row.indexOf(" ")
          return { name: prefix + (split < 0 ? row : row.slice(0, split)),
                   version: split < 0 ? "" : row.slice(split + 1) }
        }
        return { name: prefix + row[0],
                 version: (row[1] ? row[1] + " → " : "") + row[2]
                   + (source.action === "p" && row[0] === moduleName ? "\n" + tr.t("self") : "") }
      }
      index -= source.rows.length
    }
    return { name: "", version: "" }
  }
  function showSource(index) {
    const first = sources.slice(0, index).reduce((sum, s) => sum + s.rows.length, 0)
    verifying = false
    // Wait for the details view to become visible and finish layout.
    Qt.callLater(() => details.positionViewAtIndex(first, ListView.Beginning))
  }
  function validText(value, limit) {
    return typeof value === "string" && value.length <= limit
      && !/[\u0000-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]/.test(value)
  }
  function validPlugin(p) {
    return Array.isArray(p) && p.length === 3 && p.every(s => validText(s, 255))
      && /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(p[0])
      && ((p[1] === "?" && p[2] === "?") || [p[1],p[2]].every(s => /^[0-9a-f]{12}$/.test(s)))
  }
  function validExtras(value) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return false
    return Object.keys(value).every(key => {
      if (!Object.keys(providers).includes(key)) return false
      const rows = value[key]
      return rows === null || rows === "unchecked" || (key === "firmware" && ["missing", "unsupported"].includes(rows))
        || (Array.isArray(rows) && rows.length <= 1000 && rows.every(row =>
          Array.isArray(row) && row.length === 3 && row[0] !== "" && row[2] !== "" && row.every(s => validText(s, 120))))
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
  // Setup is optional. It never counts as a pending firmware release.
  readonly property bool offerFwupd: scope === "all" && extra.firmware === "missing"
  readonly property string plan: "sfpmunbaw".split("").filter(code =>
    sources.some(s => s.action === code && s.rows.length > 0)).join("") + (offerFwupd ? "i" : "")
  // Local reconciliation never contacts an update source or resets the schedule.
  function reconcile() {
    if (!loaded || busy) return
    scan.command = ["bash", root.script, "cached", root.scope]
    scan.running = true
  }
  onPopupOpenChanged: {
    if (popupOpen) {
      sourceView.contentY = 0
      if (total) reconcile()
    }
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
          if (scan.command[2] === "cached" && data.detected && root.validExtras(data.detected)
              && Object.keys(data.detected).every(k => data.detected[k] === "unchecked")) {
            root.packages = [[], [], []]
            root.inventory = []
            root.counts = []
            root.lastCheck = 0
            root.extra = data.detected
            return
          }
          if (!root.validExtras(data.extra ?? {}) || !Number.isInteger(data.time) || data.time <= 0 || data.time * 1000 > Date.now()
              || !Array.isArray(data.counts) || data.counts.length !== 4
              || !data.counts.every(n => Number.isInteger(n) && n >= -1 && n <= 100000)
              || !Array.isArray(data.packages) || data.packages.length !== 3
              || !data.packages.every((a, i) => Array.isArray(a) && a.length <= 5000
                   && a.length === Math.max(0, data.counts[i]) && a.every(s => s !== "" && root.validText(s, 240)))
              || !Array.isArray(data.plugins) || data.plugins.length > 1000
              || !data.plugins.every(p => root.validPlugin(p))
              || data.counts[3] !== (data.plugins.some(p => p[2] === "?") ? -1
                   : data.plugins.filter(p => p[1] !== p[2]).length))
            throw new Error("Invalid snapshot")
          root.extra = data.extra ?? {}
          root.packages = data.packages
          root.inventory = data.plugins
          root.counts = data.counts
          root.lastCheck = data.time * 1000
          if (data.fresh === true) {
            sourceView.contentY = 0
            details.positionViewAtBeginning()
          }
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
    // Omarchy takes a copy on hover. Refresh it after a right-click scan.
    onTooltipTextChanged: if (bar && tooltipHovered && !root.popupOpen) bar.showTooltip(trigger, tooltipText)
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
      readonly property bool compact: width < Style.space(240)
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
        implicitHeight: Math.max(Style.space(34), Math.max(title.implicitHeight, totalLabel.implicitHeight) + Style.space(12))
        readonly property color ink: trigger.active && trigger.useActiveColor ? trigger.activeColor : trigger.foreground
        radius: Style.cornerRadius
        clip: true
        color: Util.alpha(Commons.Color.popups.text, 0.12)

        // One-pixel points stay at fixed coordinates. Only brightness changes.
        Timer {
          id: twinkle
          property int frame: 0
          interval: Style.duration(150)
          repeat: true
          running: root.popupOpen && !Style.reduceMotion
          onTriggered: frame = (frame + 1) % 40
        }
        Repeater {
          id: stars
          model: 18
          delegate: Rectangle {
            required property int index
            readonly property real phase: (index * 13 + twinkle.frame * (1 + index % 2)) * Math.PI / 20
            readonly property bool nearText: x < title.x + title.width + Style.space(6)
              || x > totalLabel.x - Style.space(6)
            width: Math.max(1, Style.space(1))
            height: width
            x: Math.round(banner.width * ((index * 37 + 11) % 101) / 101)
            y: Math.round((banner.height - height) * (nearText ? (index % 2 ? 0.88 : 0.12)
              : 0.08 + ((index * index * 3 + 7 * index) % 31) / 36))
            color: banner.ink
            opacity: (nearText ? 0.6 : 1) * (0.36 + 0.21 * Math.cos(phase))
          }
        }
        LabelText {
          id: prompt
          anchors.left: parent.left
          anchors.leftMargin: Style.space(9)
          anchors.verticalCenter: parent.verticalCenter
          color: Commons.Color.accent
          text: "❯"
        }
        LabelText {
          id: title
          anchors.left: prompt.right
          anchors.leftMargin: Style.space(6)
          anchors.verticalCenter: parent.verticalCenter
          text: "upd8"
          font.bold: true
        }
        LabelText {
          id: totalLabel
          anchors.right: parent.right
          anchors.rightMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          width: Math.min(implicitWidth, Math.max(0, banner.width - title.x - title.width - Style.space(16)))
          text: root.checking || task.running ? root.summary
            : !root.total && root.counts.length && !root.partial ? tr.t("nonePending") : root.summary
          font.bold: true
          horizontalAlignment: Text.AlignRight
          wrapMode: Text.Wrap
          elide: Text.ElideNone
        }
      }
      Flickable {
        id: sourceView
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(overview.implicitHeight, Style.space(root.verifying ? 310 : 210))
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
                font.pixelSize: Style.font.bodySmall
                text: "$ " + sourceRow.modelData.check
                wrapMode: Text.Wrap
                elide: Text.ElideNone
              }
              readonly property bool pending: modelData.rows.length > 0
              LabelText {
                id: marker
                text: sourceRow.modelData.failed ? "!" : sourceRow.pending ? "↑" : "·"
                color: sourceRow.pending ? Commons.Color.accent : Commons.Color.popups.text
                opacity: sourceRow.pending || sourceRow.modelData.failed ? 1 : 0.55
              }
              LabelText {
                id: sourceName
                anchors.left: marker.right
                anchors.leftMargin: Style.space(7)
                text: panel.compact ? (sourceRow.modelData.shortName ?? sourceRow.modelData.name) : sourceRow.modelData.name
                wrapMode: Text.Wrap
                elide: Text.ElideNone
                width: Math.max(0, parent.width - marker.width - status.width - Style.space(12))
              }
              LabelText {
                id: status
                anchors.right: parent.right
                text: root.sourceStatus(sourceRow.modelData)
                width: Math.min(implicitWidth, parent.width * (panel.compact ? 0.53 : 0.58))
                horizontalAlignment: Text.AlignRight
                wrapMode: Text.Wrap
                elide: Text.ElideNone
                font.bold: sourceRow.pending
                color: sourceRow.pending ? Commons.Color.accent : Commons.Color.popups.text
                opacity: sourceRow.pending ? 1 : 0.78
              }
              HoverHandler {
                id: hover
                cursorShape: sourceRow.pending ? Qt.PointingHandCursor : Qt.ArrowCursor
              }
              PanelToolTip { visible: !root.verifying && hover.hovered; text: sourceRow.modelData.check }
              TapHandler {
                enabled: sourceRow.pending
                onTapped: root.showSource(sourceRow.index)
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
        spacing: Style.space(5)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: root.total
        Controls.ScrollBar.vertical: Controls.ScrollBar {
          id: scroll
          policy: details.contentHeight > details.height ? Controls.ScrollBar.AlwaysOn : Controls.ScrollBar.AlwaysOff
          minimumSize: 0.08
        }
        delegate: Column {
          id: entry
          required property int index
          readonly property var row: root.rowAt(index)
          width: details.width - scroll.width - Style.space(4)
          LabelText {
            width: entry.width
            text: entry.row.name
            wrapMode: Text.Wrap
            elide: Text.ElideNone
          }
          LabelText {
            width: entry.width
            visible: text.length > 0
            text: entry.row.version
            leftPadding: Style.space(14)
            font.pixelSize: Style.font.bodySmall
            opacity: 0.8
            wrapMode: Text.Wrap
            elide: Text.ElideNone
          }
        }
      }
      RowLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        visible: root.verifying
        Button {
          text: tr.t("files")
          focusable: true
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          horizontalPadding: Style.space(3)
          onClicked: {
            root.close()
            Qt.openUrlExternally(Qt.resolvedUrl("."))
          }
        }
        Item { Layout.fillWidth: true }
        Button {
          text: tr.t("back")
          focusable: true
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          horizontalPadding: Style.space(3)
          onClicked: root.verifying = false
        }
      }
      LabelText {
        Layout.fillWidth: true
        visible: root.taskFailure !== ""
        text: visible ? tr.t(root.taskFailure) : ""
        wrapMode: Text.Wrap
      }
      RowLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        spacing: Style.space(4)
        opacity: 0.8
        LabelText {
          Layout.minimumWidth: 0
          Layout.fillWidth: true
          Layout.maximumWidth: implicitWidth
          fontSizeMode: Text.HorizontalFit
          minimumPixelSize: Style.font.caption
          font.pixelSize: Style.font.bodySmall
          text: tr.t(root.offline ? "offline" : root.mode === "Manual" ? "manual" : panel.compact ? "autoShort" : "auto")
        }
        Button {
          focusable: true
          horizontalPadding: Style.space(3)
          verticalPadding: 0
          iconText: "󰋽"
          tooltipText: tr.t(root.verifying ? "back" : "verifyHint")
          onClicked: root.verifying = !root.verifying
        }
        Item { Layout.fillWidth: true }
        LabelText {
          Layout.minimumWidth: 0
          Layout.fillWidth: true
          Layout.maximumWidth: implicitWidth
          horizontalAlignment: Text.AlignRight
          wrapMode: Text.Wrap
          elide: Text.ElideNone
          font.pixelSize: Style.font.bodySmall
          text: root.checked
        }
      }
      RowLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        spacing: Style.space(6)
        Button {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          opacity: enabled || root.busy ? 1 : 0.55
          enabled: root.loaded && !root.offline && !root.busy
          focusable: true
          background: Util.alpha(Commons.Color.popups.text, 0.06)
          text: root.checking ? tr.t("busy") : "[ " + tr.t("check") + " ]"
          tooltipText: tr.t(root.scope === "core" ? "coreHint" : "checkHint")
          onClicked: root.refresh()
        }
        Button {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          opacity: enabled || root.busy ? 1 : 0.55
          enabled: !root.offline && !root.busy && root.plan.length > 0
          active: enabled
          focusable: true
          background: Util.alpha(Commons.Color.popups.text, 0.06)
          text: task.running ? tr.t("working") : "[ " + tr.t("update") + " ]"
          tooltipText: tr.t(root.offerFwupd ? "setupHint" : "confirm")
          onClicked: root.launch()
        }
      }
      RowLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Button {
          Layout.alignment: Qt.AlignLeft
          Layout.minimumWidth: 0
          Layout.fillWidth: true
          Layout.maximumWidth: implicitWidth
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
