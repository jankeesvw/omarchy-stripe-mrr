import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Stripe MRR: the number in the bar, the story in the panel.
//
// The bar shows the MRR in short form. The panel opens on a click (or
// `omarchy-shell shell toggle jankeesvw.stripe-mrr`) with the full figure,
// ARR, subscriber counts and the ten latest payments,
// each of which opens its Stripe dashboard page. A toggle turns on a chime
// for new payments, which rings even with the panel closed: that is the
// point of it.
//
// All Stripe talking and all arithmetic happens in `bin/stripe-mrr`; this
// file only displays what the script hands over. The API key never passes
// through here except on its way from the settings field to the script's
// stdin.
//
// Everything is reachable without a mouse: Tab walks the controls and the
// payment rows, Enter opens whatever is focused, Escape closes. External
// strings (customer names, plan names) render as PlainText only.
Panel {
  id: root

  moduleName: "jankeesvw.stripe-mrr"
  ipcTarget: "jankeesvw.stripe-mrr"

  readonly property string script:
    Qt.resolvedUrl("bin/stripe-mrr").toString().replace(/^file:\/\//, "")
  readonly property string chimeFile:
    Qt.resolvedUrl("chime.wav").toString().replace(/^file:\/\//, "")

  readonly property string iconSettings: "\uF013"
  // nf-md-crown, above U+FFFF so written as its surrogate pair, and a plain
  // four-pointed star; both verified present in the bar font.
  readonly property string iconCrown: "\uDB80\uDDA5"
  readonly property string iconSpark: "\u2726"

  // Gold plating, the over-the-top edition: while the switch is on the panel
  // stops being a panel and becomes a gold ingot. Solid metallic gradient
  // with a shine band, bevelled edges, a crown, sparkles, and the figures
  // engraved into the metal in dark bronze. Every colour routes through
  // foreground/accent, so one boolean regilds everything at once. This is
  // deliberately too much; that is the point of the switch.
  readonly property bool goldEnabled: settings && settings.gold === true
  readonly property color goldBright: "#FFD700"   // the bar label
  readonly property color goldInk: "#4A3608"      // engraved text on the metal
  readonly property color goldAccent: "#7A5C00"
  readonly property color goldShadow: "#8A6408"

  readonly property color foreground:
    goldEnabled ? goldInk : (bar ? bar.foreground : Commons.Color.foreground)
  readonly property color accent: goldEnabled ? goldAccent : Commons.Color.accent
  readonly property color urgent:
    goldEnabled ? "#7E1B1B" : (bar ? bar.urgent : Commons.Color.urgent)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // What the script's summary hands over, kept as plain properties so the
  // panel redraws by itself when a refresh lands.
  property bool configured: false
  property bool demo: false
  property string mode: ""
  property string mrrText: ""
  property string mrrCompact: ""
  property string arrText: ""
  property string deltaText: ""
  property int activeCount: 0
  property int pastDueCount: 0
  property int trialingCount: 0
  property int skippedCount: 0
  property var payments: []
  property var otherCurrencies: []
  // "subscriptions" or "payments": what the headline figure is based on. An
  // account without live subscriptions shows the revenue of the period.
  property string basis: "subscriptions"
  // The period the figures on screen were computed with, which for a moment
  // after a click is not yet the period that was asked for.
  property int shownPeriod: 30
  property int periodCount: 0
  property bool periodPartial: false
  property string errorText: ""
  property bool loaded: false
  property bool refreshing: false

  property bool settingsOpen: false
  property string authError: ""

  // Bumped to make every digit reel re-roll; the delegates listen for it.
  property int spinSerial: 0
  function spinDigits() { spinSerial++ }

  readonly property bool chimeEnabled: settings && settings.chime === true

  // How many days the panel looks back. The settings offer the three common
  // ones; anything else from 1 to 365 can be set in the bar's configuration.
  readonly property var periodChoices: [7, 30, 365]
  readonly property int period: {
    var days = Math.floor(Number(settings ? settings.period : 0))
    return days >= 1 && days <= 365 ? days : 30
  }
  onPeriodChanged: if (!showPeriod(period)) refresh()

  // The figures per period, as the last fetch worked them out. The first fetch
  // and every one with the panel open ask for all the choices at once, so
  // picking another one shows it on the click instead of after a round trip to
  // Stripe. In between only the period in the bar is kept fresh.
  property var periods: ({})

  function showPeriod(days) {
    var figures = periods[String(days)]
    if (!figures) return false
    var text = String(figures.mrrText || "")
    var valueChanged = text !== mrrText
    mrrText = text
    mrrCompact = String(figures.mrrCompact || "")
    arrText = String(figures.arrText || "")
    deltaText = figures.deltaText === null || figures.deltaText === undefined
      ? "" : String(figures.deltaText)
    otherCurrencies = figures.otherCurrencies || []
    periodCount = Number(figures.periodCount) || 0
    periodPartial = figures.periodPartial === true
    shownPeriod = days
    // A value that just changed rolls in on its reels; Qt.callLater so the
    // rebuilt delegates exist before they are told to spin.
    if (opened && valueChanged) Qt.callLater(spinDigits)
    return true
  }

  // A refresh asked for while one is under way runs right after it, or a
  // period picked during a fetch would wait for the next five minute tick.
  property bool refreshQueued: false

  function daysText(days) {
    return days === 1 ? "day" : days + " days"
  }

  function plain(value) {
    return String(value || "").replace(/[<>]/g, "")
  }

  readonly property string barText:
    !loaded ? "…"
    : !configured ? "MRR"
    : errorText !== "" && mrrCompact === "" ? "MRR"
    : mrrCompact

  // The label is measured here rather than read off the button, because the
  // button fills this item: deriving the size from a child that fills you is
  // the zero-size loop.
  TextMetrics {
    id: barMetrics
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    text: root.barText
  }
  implicitWidth: bar && bar.vertical
    ? (bar ? bar.barSize : Style.bar.sizeHorizontal)
    : Math.max(Style.space(26), Math.ceil(barMetrics.advanceWidth) + Style.space(17))
  implicitHeight: bar && bar.vertical
    ? Math.max(Style.space(26), Math.ceil(barMetrics.advanceWidth) + Style.space(17))
    : (bar ? bar.barSize : Style.bar.sizeHorizontal)

  function refresh() {
    if (summaryProc.running) {
      refreshQueued = true
      return
    }
    // Put together here and not in a binding: this runs from the handlers of
    // the very properties it reads, before a binding on them has caught up.
    summaryProc.command = [script, "summary", String(period)].concat(
      opened || !loaded ? periodChoices.map(String) : [])
    summaryProc.running = true
  }

  function applySummary(payload) {
    loaded = true
    refreshing = false
    if (!payload || payload.ok !== true) {
      errorText = String((payload && payload.error) || "Something went wrong")
      return
    }
    errorText = ""
    configured = payload.configured === true
    if (!configured) return
    // Figures of another account, or of the demo, are not figures to keep.
    var sameSource = demo === (payload.demo === true) && mode === String(payload.mode || "")
      && basis === String(payload.basis || "subscriptions")
    var merged = {}
    for (var known in (sameSource ? periods : {})) merged[known] = periods[known]
    for (var days in (payload.periods || {})) merged[days] = payload.periods[days]
    periods = merged
    demo = payload.demo === true
    mode = String(payload.mode || "")
    activeCount = Number(payload.active) || 0
    pastDueCount = Number(payload.pastDue) || 0
    trialingCount = Number(payload.trialing) || 0
    skippedCount = Number(payload.skipped) || 0
    payments = payload.payments || []
    basis = String(payload.basis || "subscriptions")
    if (!showPeriod(period)) showPeriod(Number(payload.period) || 30)

    // The chime rings on new money whether or not anyone is looking; the
    // script counts nothing as new on its very first look, so installing the
    // plugin is silent.
    var fresh = Number(payload.newPayments) || 0
    if (fresh > 0 && root.chimeEnabled && !chimeProc.running) {
      chimeProc.running = true
    }
  }

  // The settings live in this widget's entry in shell.json, written the way
  // the stock clock writes its own. Applied locally first so the switch flips
  // on the click, not on the write coming back. And written once the panel is
  // closed: a write makes the whole bar go over its configuration, twice, and
  // on a full bar that freezes whatever is moving in the panel.
  property var unsavedEntry: null
  function persistSettings(values) {
    var current = root.unsavedEntry || root.settings
    var entry = { id: root.moduleName }
    for (var existing in current) {
      if (existing !== "id") entry[existing] = current[existing]
    }
    for (var key in values) entry[key] = values[key]
    root.unsavedEntry = entry
    root.settings = entry
  }

  // The bar hands its own copy of the settings back on all sorts of occasions,
  // and until the write that copy is the old one.
  onSettingsChanged: {
    if (unsavedEntry && settings !== unsavedEntry) settings = unsavedEntry
  }

  function writeSettings() {
    var entry = root.unsavedEntry
    root.unsavedEntry = null
    if (!entry) return
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, entry)
    }
  }

  // A two letter country code as its flag: the two regional indicator symbols
  // that emoji fonts draw as one.
  function flagOf(code) {
    var value = String(code || "")
    if (!/^[A-Z]{2}$/.test(value)) return ""
    return String.fromCodePoint(value.charCodeAt(0) + 127397, value.charCodeAt(1) + 127397)
  }
  readonly property bool anyFlag: payments.some(function(p) { return flagOf(p.country) !== "" })

  // A payment row opens its page in the Stripe dashboard. The script built
  // the URL from a literal prefix and a shape-checked id; this check repeats
  // the promise so a payload from an older or odd script version opens
  // nothing rather than anything.
  function openPayment(url) {
    var value = String(url || "")
    if (!/^https:\/\/dashboard\.stripe\.com\/[A-Za-z0-9_\/]+$/.test(value)) return
    openProc.command = ["xdg-open", value]
    openProc.running = true
  }

  function openSettings() {
    authError = ""
    keyField.text = ""
    settingsOpen = true
    Qt.callLater(function() { keyField.forceActiveFocus() })
  }

  function closeSettings() {
    settingsOpen = false
    // Focus does not move itself when a view disappears; point it back at
    // something that exists in the main view.
    Qt.callLater(function() { keys.forceActiveFocus() })
  }

  function saveKey() {
    var key = keyField.text.trim()
    // Nothing to store: the period is already saved, so Save just goes back.
    if (key === "") {
      closeSettings()
      return
    }
    authProc.request = JSON.stringify({ key: key })
    authProc.stdinEnabled = true
    authProc.running = true
  }

  // Forget key: the script deletes it, the panel drops back to the
  // unconfigured view.
  function forgetKey() {
    if (!logoutProc.running) logoutProc.running = true
  }

  function close() {
    settingsOpen = false
    authError = ""
    controller.hide()
  }

  Timer {
    interval: 400
    running: root.unsavedEntry !== null && !root.opened
    onTriggered: root.writeSettings()
  }
  Component.onDestruction: writeSettings()

  Process {
    id: summaryProc
    onExited: {
      if (!root.refreshQueued) return
      root.refreshQueued = false
      Qt.callLater(root.refresh)
    }
    stdout: StdioCollector {
      onStreamFinished: {
        var payload
        try { payload = JSON.parse(text) } catch (e) { payload = null }
        root.applySummary(payload)
      }
    }
  }

  Process {
    id: authProc
    property string request: ""
    command: [root.script, "auth"]
    stdinEnabled: true
    onStarted: {
      write(request)
      request = ""
      stdinEnabled = false
    }
    stdout: StdioCollector {
      onStreamFinished: {
        var payload
        try { payload = JSON.parse(text) } catch (e) { payload = null }
        if (payload && payload.ok === true) {
          root.authError = ""
          keyField.text = ""
          root.periods = ({})
          root.closeSettings()
          root.refreshing = true
          root.refresh()
        } else {
          root.authError = String((payload && payload.error) || "Could not store the key")
        }
      }
    }
  }

  Process {
    id: logoutProc
    command: [root.script, "logout"]
    stdout: StdioCollector {
      onStreamFinished: {
        root.configured = false
        root.mrrText = ""
        root.mrrCompact = ""
        root.periods = ({})
        root.closeSettings()
        root.refresh()
      }
    }
  }

  Process { id: chimeProc; command: ["pw-play", root.chimeFile] }
  Process { id: openProc }

  // Money does not wait for the panel to be open.
  Timer {
    interval: 300000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  onOpenedChanged: {
    if (opened) {
      refreshing = true
      refresh()
      Qt.callLater(spinDigits)
      if (goldEnabled) shineOnOpen.restart()
    }
  }

  // On gold, the sheen also sweeps once on its own, right after the card
  // lands and while the digits are still rolling: opening the panel usually
  // happens with the pointer already on it, and this is the moment being
  // advertised.
  Timer {
    id: shineOnOpen
    interval: 900
    onTriggered: if (root.goldEnabled && root.opened) shineAnim.restart()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barText
    foreground: root.goldEnabled ? root.goldBright
      : (bar ? bar.barForeground : Commons.Color.foreground)
    dimmed: !root.configured || root.errorText !== ""
    tooltipText: root.errorText !== ""
      ? root.plain(root.errorText)
      : (root.configured ? "Stripe MRR " + root.plain(root.mrrText) : "Stripe MRR: add an API key")
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keys

    readonly property int desiredWidth: Style.space(340)
    contentWidth: Math.min(desiredWidth,
                           panel.availableCardWidth > 0 ? panel.availableCardWidth : desiredWidth)
    contentHeight: panel.fittedContentHeight(content.implicitHeight)

    // A plain Item as the key catcher, not PanelKeyCatcher: this card holds a
    // text field, a toggle and focusable rows, and an ancestor Item sees only
    // the keys the focused control did not want, so Tab keeps walking.
    Item {
      id: keys
      anchors.fill: parent
      focus: true

      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          if (root.settingsOpen) root.closeSettings()
          else root.close()
          event.accepted = true
        }
      }

      // The ingot: solid metal from top to bottom, with a bright shine band
      // near the top the way bullion catches the light, and a bevel faked by
      // a light edge on top and a dark one below. Declared before the content
      // so it paints under it, bleeding into the card's padding.
      Rectangle {
        visible: root.goldEnabled
        anchors.fill: parent
        anchors.margins: -Style.space(8)
        radius: Style.space(4)
        gradient: Gradient {
          GradientStop { position: 0.0; color: "#F5DC7E" }
          GradientStop { position: 0.12; color: "#FFF3B0" }
          GradientStop { position: 0.22; color: "#EDC94F" }
          GradientStop { position: 0.55; color: "#D9A928" }
          GradientStop { position: 0.85; color: "#BE8E14" }
          GradientStop { position: 1.0; color: "#D4AF37" }
        }
        border.color: "#9C7710"
        border.width: 2
        clip: true

        // The showroom sheen: a tilted band of light that sweeps across the
        // slab once every time the pointer arrives, like bullion under a
        // ceiling spot. Hover only triggers it; the band itself takes no
        // input.
        HoverHandler {
          onHoveredChanged: if (hovered) shineAnim.restart()
        }

        Rectangle {
          id: shine
          width: Math.round(parent.width * 0.45)
          height: parent.height * 2
          y: -parent.height / 2
          x: -width * 2
          rotation: 18
          gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 0.5; color: "#9EFFFCE8" }
            GradientStop { position: 1.0; color: "transparent" }
          }
        }

        NumberAnimation {
          id: shineAnim
          target: shine
          property: "x"
          from: -shine.width * 1.5
          to: shine.parent.width + shine.width * 0.5
          duration: 750
          easing.type: Easing.InOutQuad
        }

        // Bevel highlight along the top edge.
        Rectangle {
          anchors.top: parent.top
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.margins: 2
          height: 2
          radius: 2
          color: "#FFF9D6"
          opacity: 0.9
        }

        // And the shadow along the bottom.
        Rectangle {
          anchors.bottom: parent.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.margins: 2
          height: 3
          radius: 2
          color: "#7A5A10"
          opacity: 0.8
        }
      }

      ColumnLayout {
        id: content
        width: parent.width
        spacing: Style.space(8)

        // ------------------------------------------------------------ header
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(6)

          Text {
            text: "Stripe MRR"
            textFormat: Text.PlainText
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          Text {
            visible: root.goldEnabled
            text: root.iconCrown
            textFormat: Text.PlainText
            color: root.goldInk
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
          }

          Rectangle {
            visible: root.configured && root.mode === "test" && !root.demo
            color: "transparent"
            border.color: root.accent
            border.width: 1
            radius: Style.space(3)
            implicitWidth: modeText.implicitWidth + Style.space(8)
            implicitHeight: modeText.implicitHeight + Style.space(3)
            Text {
              id: modeText
              anchors.centerIn: parent
              text: "TEST"
              textFormat: Text.PlainText
              color: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          Item { Layout.fillWidth: true }

          FocusableGlyph {
            id: gearButton
            glyph: root.iconSettings
            visible: !root.settingsOpen
            onActivated: root.openSettings()
          }
        }

        // ------------------------------------------------------- error strip
        Text {
          visible: root.errorText !== "" && !root.settingsOpen
          Layout.fillWidth: true
          text: root.plain(root.errorText)
          textFormat: Text.PlainText
          color: root.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        // ------------------------------------------------- unconfigured view
        ColumnLayout {
          visible: root.loaded && !root.configured && !root.settingsOpen
          Layout.fillWidth: true
          spacing: Style.space(8)

          Text {
            Layout.fillWidth: true
            text: "No Stripe key yet. Make a restricted key with read access to "
                  + "Subscriptions and Charges, and paste it here. "
                  + "It never leaves this machine."
            textFormat: Text.PlainText
            color: root.foreground
            opacity: 0.8
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          FocusableRow {
            Layout.fillWidth: true
            centered: true
            label: "Add API key"
            emphasized: true
            onActivated: root.openSettings()
          }
        }

        // --------------------------------------------------------- main view
        ColumnLayout {
          visible: root.configured && !root.settingsOpen
          Layout.fillWidth: true
          spacing: Style.space(8)

          // The figure: every digit sits on its own reel and rolls upward
          // into place when the panel opens, odometer style, each reel a
          // shade slower than the one before it so they settle left to
          // right like a slot machine. The currency symbol, commas and
          // sparkles hold still; only the digits ride the wheels. Sunken
          // with a light edge reads as engraved when the gold is on.
          Row {
            id: mrrDisplay
            Layout.alignment: Qt.AlignHCenter
            Layout.topMargin: Style.space(6)
            spacing: 0

            // A click on the figure rolls the reels again, because it is
            // fun. A handler rather than a MouseArea: a Row lays out its
            // children, and a handler is not a child.
            TapHandler {
              onTapped: root.spinDigits()
            }

            // Invisible reference glyph, so every reel shares one exact
            // digit width and line height whatever font the theme carries.
            Text {
              id: mrrRef
              visible: false
              text: "0"
              textFormat: Text.PlainText
              font.family: root.fontFamily
              font.pixelSize: Math.round(Style.font.body * 2.6)
              font.bold: true
            }

            Repeater {
              model: {
                var shown = root.goldEnabled
                  ? root.iconSpark + " " + root.plain(root.mrrText) + " " + root.iconSpark
                  : root.plain(root.mrrText)
                return shown.split("")
              }
              delegate: Item {
                id: slot
                required property string modelData
                required property int index
                readonly property bool isDigit: modelData >= "0" && modelData <= "9"
                readonly property int digit: isDigit ? parseInt(modelData, 10) : 0
                // A full turn before settling, plus a few steps per position
                // for the left-to-right stop.
                readonly property int steps: 10 + index * 3

                width: isDigit ? mrrRef.implicitWidth : staticChar.implicitWidth
                height: mrrRef.implicitHeight
                clip: isDigit

                Text {
                  id: staticChar
                  visible: !slot.isDigit
                  anchors.verticalCenter: parent.verticalCenter
                  text: slot.modelData
                  textFormat: Text.PlainText
                  color: root.foreground
                  style: root.goldEnabled ? Text.Sunken : Text.Normal
                  styleColor: "#FFEFA8"
                  font.family: root.fontFamily
                  font.pixelSize: Math.round(Style.font.body * 2.6)
                  font.bold: true
                }

                // The reel: a strip of consecutive digits ending on the real
                // one. At rest the strip sits at its end; the animation
                // yanks it to the top and lets it roll back down into place,
                // which on screen reads as digits spinning upward.
                Column {
                  id: reel
                  visible: slot.isDigit
                  y: -slot.steps * mrrRef.implicitHeight
                  Repeater {
                    model: slot.isDigit ? slot.steps + 1 : 0
                    delegate: Text {
                      required property int index
                      text: String(((slot.digit - (slot.steps - index)) % 10 + 10) % 10)
                      textFormat: Text.PlainText
                      color: root.foreground
                      style: root.goldEnabled ? Text.Sunken : Text.Normal
                      styleColor: "#FFEFA8"
                      font.family: root.fontFamily
                      font.pixelSize: Math.round(Style.font.body * 2.6)
                      font.bold: true
                    }
                  }
                }

                NumberAnimation {
                  id: reelAnim
                  target: reel
                  property: "y"
                  from: 0
                  to: -slot.steps * mrrRef.implicitHeight
                  duration: 650 + slot.index * 140
                  easing.type: Easing.OutCubic
                }

                Connections {
                  target: root
                  function onSpinSerialChanged() { if (slot.isDigit) reelAnim.restart() }
                }
              }
            }
          }

          Text {
            Layout.alignment: Qt.AlignHCenter
            visible: root.basis === "payments"
            text: "REVENUE · LAST " + root.daysText(root.shownPeriod).toUpperCase()
              + " · " + root.periodCount + (root.periodPartial ? "+" : "")
              + (root.periodCount === 1 ? " PAYMENT" : " PAYMENTS")
            textFormat: Text.PlainText
            color: root.foreground
            opacity: 0.5
            font.family: root.fontFamily
            font.pixelSize: Math.max(9, Math.round(Style.font.caption * 0.85))
            font.letterSpacing: 1.5
          }

          Text {
            Layout.alignment: Qt.AlignHCenter
            visible: root.deltaText !== ""
            text: root.plain(root.deltaText)
              + (root.basis === "payments"
                 ? " vs previous " + root.daysText(root.shownPeriod)
                 : " vs " + (root.shownPeriod === 1 ? "1 day" : root.daysText(root.shownPeriod)) + " ago")
            textFormat: Text.PlainText
            color: root.deltaText.charAt(0) === "-" ? root.urgent : root.accent
            opacity: 0.85
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          // Equal thirds: plain Items as cells, content centred by anchors,
          // preferredWidth 0 so the split ignores what is in each cell.
          RowLayout {
            visible: root.basis === "subscriptions"
            Layout.fillWidth: true
            Layout.topMargin: Style.space(10)
            spacing: 0

            Repeater {
              model: [
                { label: "ARR", value: root.arrText },
                { label: "ACTIVE", value: String(root.activeCount) },
                { label: "IN TRIAL", value: String(root.trialingCount) }
              ]
              delegate: Item {
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredWidth: 0
                Layout.preferredHeight: cell.implicitHeight

                ColumnLayout {
                  id: cell
                  anchors.centerIn: parent
                  spacing: Style.space(1)
                  Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: root.plain(modelData.value)
                    textFormat: Text.PlainText
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.subtitle
                    font.bold: true
                  }
                  Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: modelData.label
                    textFormat: Text.PlainText
                    color: root.foreground
                    opacity: 0.5
                    font.family: root.fontFamily
                    font.pixelSize: Math.max(9, Math.round(Style.font.caption * 0.85))
                    font.letterSpacing: 1.5
                  }
                }
              }
            }
          }

          Text {
            visible: root.skippedCount > 0
            Layout.fillWidth: true
            text: root.skippedCount + " metered or tiered items not counted"
            textFormat: Text.PlainText
            color: root.foreground
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          Repeater {
            model: root.otherCurrencies
            delegate: Text {
              required property var modelData
              Layout.fillWidth: true
              text: "plus " + root.plain(modelData.mrrText) + " MRR in "
                    + root.plain(String(modelData.currency).toUpperCase())
                    + " (" + (Number(modelData.count) || 0) + ")"
              textFormat: Text.PlainText
              color: root.foreground
              opacity: 0.6
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          // ------------------------------------------------------- payments
          PanelSeparator {
            Layout.fillWidth: true
            Layout.topMargin: Style.space(12)
            visible: root.payments.length > 0
          }

          Text {
            visible: root.payments.length > 0
            text: "LATEST PAYMENTS"
            textFormat: Text.PlainText
            color: root.foreground
            opacity: 0.45
            font.family: root.fontFamily
            font.pixelSize: Math.max(9, Math.round(Style.font.caption * 0.85))
            font.letterSpacing: 2
          }

          Repeater {
            model: root.payments
            delegate: PaymentRow {
              required property var modelData
              Layout.fillWidth: true
              who: root.plain(modelData.who)
              flag: root.flagOf(modelData.country)
              countryName: root.plain(modelData.countryName)
              age: root.plain(modelData.age)
              amount: root.plain(modelData.amountText)
              onActivated: root.openPayment(modelData.url)
            }
          }

          // ---------------------------------------------------------- chime
          PanelSeparator {
            Layout.fillWidth: true
            Layout.topMargin: Style.space(12)
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: Style.space(8)

            Text {
              Layout.fillWidth: true
              text: "Chime when money comes in"
              textFormat: Text.PlainText
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            PanelSwitch {
              checked: root.chimeEnabled
              onToggled: {
                root.persistSettings({ chime: !root.chimeEnabled })
                if (root.chimeEnabled && !chimeProc.running) chimeProc.running = true
              }
            }
          }

          RowLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: Style.space(8)
            spacing: Style.space(8)

            Text {
              Layout.fillWidth: true
              text: "Oligarchy"
              textFormat: Text.PlainText
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            PanelSwitch {
              checked: root.goldEnabled
              onToggled: root.persistSettings({ gold: !root.goldEnabled })
            }
          }
        }

        // ----------------------------------------------------- settings view
        ColumnLayout {
          visible: root.settingsOpen
          Layout.fillWidth: true
          spacing: Style.space(8)

          // The period, above the key because it is what somebody with a key
          // in place comes here for. A click applies at once: Save and Cancel
          // below are about the key.
          RowLayout {
            visible: root.configured
            Layout.fillWidth: true
            spacing: Style.space(6)

            Text {
              Layout.fillWidth: true
              text: root.basis === "payments" ? "Show the last" : "Compare over the last"
              textFormat: Text.PlainText
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Repeater {
              model: root.periodChoices
              delegate: FocusableRow {
                required property int modelData
                label: modelData + "d"
                emphasized: root.period === modelData
                onActivated: root.persistSettings({ period: modelData })
              }
            }
          }

          PanelSeparator {
            visible: root.configured
            Layout.fillWidth: true
            Layout.topMargin: Style.space(4)
          }

          Text {
            text: "Connect your Stripe account"
            textFormat: Text.PlainText
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          // The three steps, numbered, instead of one dense sentence. The
          // button below lands the reader on the exact dashboard page.
          // StyledText, as the exception to the PlainText rule: these are
          // string literals owned by this file, nothing external ever lands
          // in them, and the permission names deserve their bold.
          Repeater {
            model: [
              "1.  Open the Stripe API keys page",
              "2.  Create restricted key, with <b>Read</b> access<br>     to <b>Subscriptions</b> and <b>Charges</b> only",
              "3.  Paste the key (rk_live_...) below"
            ]
            delegate: Text {
              required property string modelData
              Layout.fillWidth: true
              text: modelData
              textFormat: Text.StyledText
              color: root.foreground
              opacity: 0.75
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          FocusableRow {
            label: "Open the Stripe API keys page"
            onActivated: {
              openProc.command = ["xdg-open", "https://dashboard.stripe.com/apikeys"]
              openProc.running = true
            }
          }

          Text {
            visible: root.configured
            Layout.fillWidth: true
            text: "A " + (root.mode === "test" ? "test" : "live") + " key is "
                  + "already in place. Pasting a new one replaces it."
            textFormat: Text.PlainText
            color: root.foreground
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          TextField {
            id: keyField
            Layout.fillWidth: true
            password: true
            activeFocusOnTab: true
            placeholderText: "rk_live_..."
            foreground: root.foreground
            accent: root.accent

            // The shared field paints itself with theme tokens that sink
            // into the gold slab, so it gets an explicit background: a light
            // recess with a bronze border on gold, the usual quiet fill on
            // any theme.
            background: Rectangle {
              radius: Style.cornerRadius
              color: root.goldEnabled ? "#FFF3C4" : Qt.alpha(root.foreground, 0.07)
              border.width: 1
              border.color: keyField.activeFocus
                ? root.accent
                : Qt.alpha(root.foreground, root.goldEnabled ? 0.6 : 0.4)
            }
            onAccepted: root.saveKey()
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) {
                root.closeSettings()
                event.accepted = true
              }
            }
          }

          Text {
            visible: root.authError !== ""
            Layout.fillWidth: true
            text: root.plain(root.authError)
            textFormat: Text.PlainText
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          Text {
            Layout.fillWidth: true
            text: "The key is stored only on this machine and is never shown again."
            textFormat: Text.PlainText
            color: root.foreground
            opacity: 0.5
            font.family: root.fontFamily
            font.pixelSize: Math.max(9, Math.round(Style.font.caption * 0.9))
            wrapMode: Text.WordWrap
          }

          RowLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: Style.space(4)
            spacing: Style.space(6)
            FocusableRow {
              visible: root.configured
              label: "Forget key"
              onActivated: root.forgetKey()
            }
            Item { Layout.fillWidth: true }
            FocusableRow {
              label: "Cancel"
              onActivated: root.closeSettings()
            }
            FocusableRow {
              label: "Save"
              emphasized: true
              onActivated: root.saveKey()
            }
          }
        }
      }
    }
  }

  // The shell's ToggleSwitch colours itself through theme tokens that turn
  // invisible on the gold slab, so the panel carries its own switch: same
  // keyboard contract, colours that follow the panel's palette in both looks.
  component PanelSwitch: Rectangle {
    id: sw
    property bool checked: false
    signal toggled()

    implicitWidth: Style.space(34)
    implicitHeight: Style.space(18)
    radius: height / 2
    color: sw.checked
      ? (root.goldEnabled ? root.goldInk : Qt.alpha(root.accent, 0.55))
      : (root.goldEnabled ? Qt.alpha(root.goldInk, 0.22) : Qt.alpha(root.foreground, 0.15))
    border.color: sw.activeFocus ? root.accent : Qt.alpha(root.foreground, 0.4)
    border.width: 1
    activeFocusOnTab: true

    Rectangle {
      width: parent.height - 4
      height: width
      radius: width / 2
      x: sw.checked ? sw.width - width - 2 : 2
      anchors.verticalCenter: parent.verticalCenter
      color: root.goldEnabled
        ? (sw.checked ? "#FFE9A0" : root.goldInk)
        : (sw.checked ? root.foreground : Qt.alpha(root.foreground, 0.7))
      Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
      Behavior on color { ColorAnimation { duration: 120 } }
    }

    MouseArea {
      anchors.fill: parent
      onClicked: sw.toggled()
    }
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
          || event.key === Qt.Key_Space) {
        sw.toggled()
        event.accepted = true
      }
    }
  }

  // A small focusable icon button: tab stop, enter/space presses, ring shows
  // where the keyboard is.
  component FocusableGlyph: Rectangle {
    id: glyphButton
    property string glyph: ""
    signal activated()

    implicitWidth: Style.space(24)
    implicitHeight: Style.space(24)
    radius: Style.space(4)
    color: glyphMouse.containsMouse || activeFocus
      ? Qt.alpha(root.accent, 0.18) : "transparent"
    activeFocusOnTab: true

    Text {
      anchors.centerIn: parent
      text: glyphButton.glyph
      textFormat: Text.PlainText
      color: glyphButton.activeFocus ? root.accent : root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.icon
    }
    MouseArea {
      id: glyphMouse
      anchors.fill: parent
      hoverEnabled: true
      onClicked: glyphButton.activated()
    }
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
          || event.key === Qt.Key_Space) {
        glyphButton.activated()
        event.accepted = true
      }
    }
  }

  // A text button with the same keyboard contract.
  component FocusableRow: Rectangle {
    id: rowButton
    property string label: ""
    property bool emphasized: false
    property bool centered: false
    signal activated()

    implicitWidth: rowLabel.implicitWidth + Style.space(20)
    implicitHeight: rowLabel.implicitHeight + Style.space(10)
    radius: Style.space(4)
    color: rowMouse.containsMouse || activeFocus
      ? Qt.alpha(root.accent, 0.22)
      : (emphasized ? Qt.alpha(root.accent, 0.12) : Qt.alpha(root.foreground, 0.06))
    activeFocusOnTab: true

    Text {
      id: rowLabel
      anchors.centerIn: rowButton.centered ? parent : undefined
      anchors.verticalCenter: rowButton.centered ? undefined : parent.verticalCenter
      anchors.horizontalCenter: parent.horizontalCenter
      text: rowButton.label
      textFormat: Text.PlainText
      color: rowButton.emphasized || rowButton.activeFocus ? root.accent : root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      onClicked: rowButton.activated()
    }
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
          || event.key === Qt.Key_Space) {
        rowButton.activated()
        event.accepted = true
      }
    }
  }

  // One payment: flag, name, age, amount. The whole row is the click target and
  // a tab stop; Enter opens the payment in the dashboard. The flag says which
  // country it is under the pointer, or when the keyboard is on the row.
  component PaymentRow: Rectangle {
    id: payRow
    property string flag: ""
    property string countryName: ""
    property string who: ""
    property string age: ""
    property string amount: ""
    signal activated()

    // Read off the row's own mouse area, which lies over the flag and would
    // keep the hover from it.
    readonly property bool flagHovered: payMouse.containsMouse && root.anyFlag
      && payMouse.mouseX < payLayout.x + flagText.x + flagText.width + Style.space(2)

    implicitHeight: payLayout.implicitHeight + Style.space(6)
    radius: Style.space(4)
    color: payMouse.containsMouse || activeFocus
      ? Qt.alpha(root.accent, 0.14) : "transparent"
    activeFocusOnTab: true

    // Receipt style: the name, a dotted leader filling the gap, then the
    // age and the amount on the right, everything sharing one baseline.
    RowLayout {
      id: payLayout
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width - Style.space(8)
      anchors.horizontalCenter: parent.horizontalCenter
      spacing: Style.space(6)

      // Kept as a column when this payment has no country, so the names line
      // up; gone altogether when none of them has one.
      Text {
        id: flagText
        visible: root.anyFlag
        Layout.alignment: Qt.AlignVCenter
        Layout.preferredWidth: Math.round(Style.font.body * 1.4)
        text: payRow.flag
        textFormat: Text.PlainText
        font.family: root.fontFamily
        font.pixelSize: Style.font.body

        // From the flag to the right: centred on it, a long name would stick
        // out of the card.
        PanelToolTip {
          x: 0
          visible: payRow.flag !== "" && payRow.countryName !== ""
            && (payRow.flagHovered || payRow.activeFocus)
          text: payRow.countryName
        }
      }
      Text {
        Layout.alignment: Qt.AlignBaseline
        Layout.maximumWidth: Math.round(payLayout.width * 0.5)
        text: payRow.who
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
      }
      Text {
        Layout.alignment: Qt.AlignBaseline
        Layout.fillWidth: true
        text: Array(80).join("\u00B7 ")
        textFormat: Text.PlainText
        clip: true
        color: root.foreground
        opacity: 0.25
        font.family: root.fontFamily
        font.pixelSize: Math.max(9, Math.round(Style.font.caption * 0.9))
      }
      Text {
        Layout.alignment: Qt.AlignBaseline
        text: payRow.age
        textFormat: Text.PlainText
        color: root.foreground
        opacity: 0.45
        font.family: root.fontFamily
        font.pixelSize: Math.max(9, Math.round(Style.font.caption * 0.9))
      }
      Text {
        Layout.alignment: Qt.AlignBaseline
        text: payRow.amount
        textFormat: Text.PlainText
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
      }
    }
    MouseArea {
      id: payMouse
      anchors.fill: parent
      hoverEnabled: true
      onClicked: payRow.activated()
    }
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
          || event.key === Qt.Key_Space) {
        payRow.activated()
        event.accepted = true
      }
    }
  }
}
