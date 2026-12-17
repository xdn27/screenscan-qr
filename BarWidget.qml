import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "QrModel.js" as Model

// ScreenScan QR: decode a QR code (or barcode) from a screen region, the whole
// screen, or the clipboard; simulate a phone scanning a sample code end to
// end; generate a QR code from text; and keep a short history.
//
// Left click opens the panel, right click scans a region straight away,
// middle click scans the clipboard. IPC target "io.github.xdn27.screenscan-qr" exposes the
// same for keybindings.
BarWidget {
  id: root
  moduleName: "io.github.xdn27.screenscan-qr"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string script: decodeURIComponent(Qt.resolvedUrl("bin/qr.sh").toString().replace(/^file:\/\//, ""))
  // Same place bin/qr.sh writes to.
  readonly property string statePath: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state"))
    + "/omarchy/settings/screenscan-qr.json"
  // The history is read only once bin/qr.sh has made the file private: an
  // older version left it world-readable.
  property bool stateSecured: false
  property bool persistBlocked: false

  property bool popupOpen: false
  property string tab: "scan"            // scan | simulate | generate | history
  property bool busy: false
  property string busySource: ""         // area | screen | clipboard | simulate | generate
  property string statusKey: ""          // i18n key of the line under the viewer
  property string statusArg: ""
  property bool statusBad: false

  // What each tab's viewer shows.
  property string scanImage: ""
  property string scanGeom: ""           // "x,y wxh" of the last region, for a rescan
  property bool scanScanning: false
  // Where a screen scan is: 0 select area, 1 capture, 2 look for a code,
  // 3 read it, 4 done. -1 when no scan has run.
  property int scanStep: -1
  property string simImage: ""
  property string genImage: ""
  property bool simScanning: false
  property string genText: ""

  // The decoded result on show: { text, symbol, source, at, info } or null.
  property var result: null
  property var simResult: null

  property var history: []
  property bool autoCopy: true
  property bool notifyOn: true
  property bool stateLoaded: false

  property string sampleId: "url"
  property bool tamperSim: false

  readonly property var samples: Model.samples()

  function close() { popupOpen = false }
  function open() { popupOpen = true }

  // ---- actions --------------------------------------------------------------

  function setStatus(key, arg, bad) {
    statusKey = key
    statusArg = arg || ""
    statusBad = !!bad
  }

  // A scan is staged like a phone camera: the region is captured first and
  // shown in the viewfinder while the sweep runs, and only then decoded.
  function scan(source, geom) {
    if (busy) return
    busy = true
    busySource = source
    tab = "scan"
    result = null
    scanImage = ""
    scanStep = source === "area" ? 0 : 1
    setStatus(source === "area" ? "status.selectArea" : "status.capturing", "", false)
    captureProc.command = source === "rescan"
      ? ["bash", root.script, "capture", "geom", geom || root.scanGeom]
      : source === "area"
        ? ["bash", root.script, "capture", "area", String(Commons.Color.accent).slice(0, 7)]
        : ["bash", root.script, "capture", source]
    // A screen grab must not catch the panel itself, nor fight slurp for
    // the pointer: close first, capture once it has faded.
    if (source !== "clipboard") {
      popupOpen = false
      grabDelay.restart()
    } else {
      captureProc.running = true
    }
  }

  function handleCaptured(reply) {
    var r = Model.parseReply(reply)
    if (r.status === "cancel") {
      busy = false
      scanStep = -1
      setStatus("status.cancelled", "", false)
      return
    }
    if (r.status !== "img") {
      busy = false
      scanStep = -1
      if (r.status === "noimage") setStatus("status.noImage", "", true)
      else setStatus("status.error", r.message || "", true)
      popupOpen = true
      return
    }
    scanImage = r.image
    if (busySource !== "clipboard") scanGeom = r.geometry
    scanStep = 2
    scanScanning = true
    setStatus("status.simScanning", "", false)
    popupOpen = true
    scanTimer.restart()
  }

  function runSimulation() {
    if (busy) return
    var payload = ""
    if (sampleId === "custom") payload = simField.text
    else for (var i = 0; i < samples.length; i++) if (samples[i].id === sampleId) payload = samples[i].payload
    if (payload === "") { setStatus("status.emptyText", "", true); return }
    if (tamperSim) payload = Model.tamper(payload)
    simResult = null
    simImage = ""
    generate(payload, "simulate")
  }

  function generate(text, purpose) {
    if (busy) return
    text = String(text || "")
    if (text === "") { setStatus("status.emptyText", "", true); return }
    busy = true
    busySource = purpose || "generate"
    if (busySource === "generate") genText = text
    // The text goes over stdin, not argv, so it stays out of process listings.
    genProc.payload = text
    genProc.command = ["bash", root.script, "generate"]
    genProc.running = true
  }

  function handleGenerated(reply) {
    var r = Model.parseReply(reply)
    var purpose = busySource
    busy = false
    if (r.status !== "img") {
      setStatus("status.error", r.message || "", true)
      return
    }
    if (purpose === "simulate") {
      simImage = r.image
      simScanning = true
      busy = true
      busySource = "simulate"
      setStatus("status.simScanning", "", false)
      simTimer.restart()
    } else {
      genImage = r.image
      setStatus("status.generated", "", false)
    }
  }

  function handleScan(reply) {
    var r = Model.parseReply(reply)
    var source = busySource
    busy = false
    simScanning = false
    scanScanning = false
    if (source !== "simulate") scanStep = r.status === "ok" ? 4 : 3

    if (r.status === "ok") {
      var entry = { text: r.text, symbol: r.symbol, source: source, at: Date.now() }
      entry.info = Model.classify(r.text)
      if (source === "simulate") {
        simResult = entry
        setStatus(entry.info.valid ? "status.simOk" : "status.simInvalid", "", !entry.info.valid)
      } else {
        result = entry
        var copied = autoCopy
        if (copied) copyText(r.text)
        setStatus(copied ? "status.foundCopied" : "status.found", r.symbol, false)
        if (notifyOn && !popupOpen) notifyResult(entry, copied)
      }
      history = Model.addHistory(history, entry)
      saveState()
      return
    }

    if (r.status === "cancel") { setStatus("", "", false); return }
    if (source === "simulate") simResult = null
    if (r.status === "none") setStatus(source === "simulate" ? "status.simNone" : "status.none", "", true)
    else if (r.status === "noimage") setStatus("status.noImage", "", true)
    else setStatus("status.error", r.message || "", true)
    if (notifyOn && !popupOpen) notify(strings.t("title"), strings.t(root.statusKey))
  }

  function notifyResult(entry, copied) {
    var head = strings.t("kind." + entry.info.kind)
    // Only the non-secret summary (host, network name, merchant), never the
    // payload: notification arguments show up in process listings.
    var summary = Model.notifySummary(entry.info)
    var body = summary === "" ? (copied ? strings.t("notify.copiedPlain") : "")
      : copied ? strings.t("notify.copied").arg(summary) : summary
    notify(head, body)
  }

  function notify(head, body) {
    notifyProc.command = ["omarchy-notification-send", "-g", "\u{F0432}", Model.notifySafe(head), Model.notifySafe(body)]
    notifyProc.running = true
  }

  function copyText(text) {
    if (!text) return
    // Over stdin, not argv: a Wi-Fi password must not show up in `ps`.
    if (copyProc.running) { Qt.callLater(root.copyText, text); return }
    copyProc.payload = String(text)
    copyProc.command = ["wl-copy"]
    copyProc.running = true
  }

  function openTarget(target) {
    if (!Model.isWebUrl(target)) return
    openProc.command = ["xdg-open", target]
    openProc.running = true
    popupOpen = false
  }

  function imageAction(verb, path) {
    if (!path || fileProc.running) return
    fileProc.command = ["bash", root.script, verb, path]
    fileProc.running = true
  }

  function showHistory(entry) {
    result = { text: entry.text, symbol: entry.symbol, source: entry.source, at: entry.at, info: Model.classify(entry.text) }
    scanImage = ""
    scanStep = -1
    setStatus("status.fromHistory", "", false)
    tab = "scan"
  }

  function toGenerator(text) {
    tab = "generate"
    genField.text = text
    generate(text, "generate")
  }

  // ---- state ----------------------------------------------------------------

  function loadState(text) {
    var s = Model.parseState(text)
    history = s.history
    autoCopy = s.autoCopy
    notifyOn = s.notify
    stateLoaded = true
  }

  function saveState() {
    if (!stateLoaded || persistBlocked) return
    // Written by the helper with mode 0600 and fed over stdin: the history
    // can hold Wi-Fi passwords, and FileView would leave it world-readable.
    if (stateProc.running) { stateProc.queued = true; return }
    stateProc.payload = JSON.stringify({ version: 1, autoCopy: autoCopy, notify: notifyOn, history: history })
    stateProc.running = true
  }

  function timeLabel(ms) {
    if (!ms) return ""
    return new Date(ms).toLocaleString(Qt.locale(Commons.I18n.formatLocale), "d MMM HH:mm")
  }

  function fieldValue(f) {
    return f.isEnum ? strings.t("value." + f.value) : f.value
  }

  FileView {
    id: stateFile
    path: root.stateSecured ? root.statePath : ""
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: root.loadState(text())
    onLoadFailed: root.loadState("")
  }

  Timer { id: grabDelay; interval: 260; onTriggered: captureProc.running = true }

  Timer {
    id: scanTimer
    interval: Math.max(150, Style.duration(1300))
    onTriggered: {
      root.scanStep = 3
      decodeProc.command = ["bash", root.script, "decode", root.scanImage]
      decodeProc.running = true
    }
  }

  // The pause a camera takes to find and focus a code; only the simulator
  // waits on it.
  Timer {
    id: simTimer
    interval: Math.max(150, Style.duration(1300))
    onTriggered: {
      decodeProc.command = ["bash", root.script, "decode", root.simImage]
      decodeProc.running = true
    }
  }

  Process {
    id: captureProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.handleCaptured(text) }
  }
  Process {
    id: decodeProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.handleScan(text) }
  }
  Process {
    id: genProc
    property string payload: ""
    stdinEnabled: true
    onStarted: { write(payload); payload = ""; stdinEnabled = false }
    onExited: stdinEnabled = true
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.handleGenerated(text) }
  }
  Process {
    id: fileProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var line = text.split("\n")[0]
        if (line === "DONE") root.setStatus("status.imageCopied", "", false)
        else if (line.indexOf("SAVED\t") === 0) root.setStatus("status.saved", Model.oneLine(line.slice(6), 120), false)
        else root.setStatus("status.error", Model.oneLine(line.replace(/^ERR\t/, ""), 120), true)
      }
    }
  }
  Process {
    id: copyProc
    property string payload: ""
    stdinEnabled: true
    onStarted: { write(payload); payload = ""; stdinEnabled = false }
    onExited: stdinEnabled = true
  }
  Process {
    id: stateProc
    property string payload: ""
    property bool queued: false
    command: ["bash", root.script, "state"]
    stdinEnabled: true
    onStarted: { write(payload); payload = ""; stdinEnabled = false }
    onExited: {
      stdinEnabled = true
      if (queued) { queued = false; Qt.callLater(root.saveState) }
    }
  }
  Process { id: openProc }
  Process {
    id: secureProc
    command: ["bash", root.script, "state-secure"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (text.split("\n")[0] === "DONE") {
          root.stateSecured = true
        } else {
          // A history we cannot make private is neither read nor written:
          // the widget runs on with an empty, unsaved history.
          console.warn("screenscan-qr: history disabled: " + text.trim())
          root.persistBlocked = true
          root.loadState("")
        }
      }
    }
  }
  Component.onCompleted: secureProc.running = true
  Process { id: notifyProc }

  ShellIpc {
    target: "io.github.xdn27.screenscan-qr"
    function scanArea(): void { root.scan("area") }
    function scanScreen(): void { root.scan("screen") }
    function scanClipboard(): void { root.scan("clipboard") }
    function scanRegion(geometry: string): void { root.scan("rescan", geometry) }
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.popupOpen = !root.popupOpen }
    function simulate(sample: string, damaged: string): void {
      root.sampleId = sample === "" ? root.sampleId : sample
      root.tamperSim = damaged === "true" || damaged === "1"
      root.tab = "simulate"
      root.popupOpen = true
      root.runSimulation()
    }
    function generate(text: string): void {
      root.tab = "generate"
      root.popupOpen = true
      genField.text = text
      root.generate(text, "generate")
    }
  }

  // ---- bar ------------------------------------------------------------------

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.busy && root.busySource !== "generate" ? "\u{F0433}" : "\u{F0432}"
    active: root.busy && root.busySource !== "generate" && root.busySource !== "simulate"
    tooltipText: strings.t("tooltip")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.scan("area")
      else if (mouseButton === Qt.MiddleButton) root.scan("clipboard")
      else root.popupOpen = !root.popupOpen
    }
  }

  // ---- panel ----------------------------------------------------------------

  component Label: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    wrapMode: Text.Wrap
  }

  component Dim: Label {
    opacity: 0.65
    font.pixelSize: Style.font.caption
  }

  // A square viewfinder: the code, four corner brackets, and while
  // `scanning` a line sweeping down it the way a phone camera shows.
  component Viewfinder: Item {
    id: vf
    property string source: ""
    property bool scanning: false
    property color tint: Commons.Color.accent
    property bool paper: true
    width: Style.space(180)
    height: width

    Rectangle {
      anchors.fill: parent
      anchors.margins: Style.space(8)
      color: vf.source !== "" && vf.paper ? "white" : "transparent"
      radius: Style.cornerRadius
      Image {
        anchors.fill: parent
        anchors.margins: Style.space(4)
        source: vf.source !== "" ? "file://" + vf.source : ""
        fillMode: Image.PreserveAspectFit
        smooth: !vf.paper
        cache: false
        // Decode no larger than the viewfinder needs.
        sourceSize.width: Math.round(vf.width * 2)
        sourceSize.height: Math.round(vf.height * 2)
        asynchronous: true
      }
      Text {
        anchors.centerIn: parent
        visible: vf.source === ""
        textFormat: Text.PlainText
        text: "\u{F0432}"
        color: Commons.Color.popups.text
        opacity: 0.25
        font.family: Style.font.family
        font.pixelSize: Style.space(64)
      }
    }

    Repeater {
      model: 4
      Item {
        id: corner
        readonly property bool atRight: index % 2 === 1
        readonly property bool atBottom: index >= 2
        readonly property real arm: Style.space(22)
        readonly property real thick: Math.max(2, Style.space(3))
        x: atRight ? vf.width - arm : 0
        y: atBottom ? vf.height - arm : 0
        width: arm
        height: arm
        Rectangle { width: corner.arm; height: corner.thick; color: vf.tint; y: corner.atBottom ? corner.arm - height : 0 }
        Rectangle { width: corner.thick; height: corner.arm; color: vf.tint; x: corner.atRight ? corner.arm - width : 0 }
      }
    }

    Rectangle {
      id: sweep
      visible: vf.scanning
      x: Style.space(6)
      width: vf.width - Style.space(12)
      height: Math.max(2, Style.space(3))
      radius: height / 2
      color: vf.tint
      opacity: 0.85
      // Constant motion, so linear.
      SequentialAnimation on y {
        running: vf.scanning
        loops: Animation.Infinite
        NumberAnimation { from: Style.space(10); to: vf.height - Style.space(12); duration: 900; easing.type: Easing.Linear }
        NumberAnimation { from: vf.height - Style.space(12); to: Style.space(10); duration: 900; easing.type: Easing.Linear }
      }
    }
  }

  // The decoded payload: what kind it is, its parsed fields, the raw text,
  // and what can be done with it.
  component ResultView: Column {
    id: rv
    property var entry: null
    readonly property var info: entry ? entry.info : null
    spacing: Style.space(6)
    visible: entry !== null

    Row {
      spacing: Style.space(8)
      width: parent.width
      Label {
        text: rv.info ? strings.t("kind." + rv.info.kind) : ""
        font.bold: true
        font.pixelSize: Style.font.subtitle
        wrapMode: Text.NoWrap
      }
      Label {
        anchors.baseline: parent.children[0].baseline
        text: rv.entry ? rv.entry.symbol + (rv.info && !rv.info.valid ? " · " + strings.t("value.invalid") : "") : ""
        color: rv.info && !rv.info.valid ? Commons.Color.urgent : Commons.Color.popups.text
        opacity: 0.7
        font.pixelSize: Style.font.caption
        wrapMode: Text.NoWrap
      }
    }

    Repeater {
      model: rv.info ? rv.info.fields : []
      Row {
        width: rv.width
        spacing: Style.space(8)
        Dim {
          width: Style.space(92)
          text: strings.t(modelData.label)
          wrapMode: Text.NoWrap
          elide: Text.ElideRight
        }
        Label {
          width: parent.width - Style.space(100)
          text: root.fieldValue(modelData)
          font.pixelSize: Style.font.bodySmall
          color: modelData.isEnum && (modelData.value === "invalid" || modelData.value === "no")
            ? Commons.Color.urgent : Commons.Color.popups.text
          maximumLineCount: 3
          elide: Text.ElideRight
        }
      }
    }

    Rectangle {
      width: parent.width
      height: raw.implicitHeight + Style.space(12)
      radius: Style.cornerRadius
      color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.06)
      Label {
        id: raw
        anchors.fill: parent
        anchors.margins: Style.space(6)
        text: rv.entry ? rv.entry.text : ""
        font.pixelSize: Style.font.caption
        wrapMode: Text.WrapAnywhere
        maximumLineCount: 5
        elide: Text.ElideRight
      }
    }

    Flow {
      width: parent.width
      spacing: Style.space(6)
      Button {
        bordered: true
        iconText: "\u{F018F}"
        text: strings.t("action.copy")
        fontSize: Style.font.bodySmall
        onClicked: { root.copyText(rv.entry.text); root.setStatus("status.copied", "", false) }
      }
      Button {
        visible: !!(rv.info && rv.info.action && rv.info.action.type === "open")
        bordered: true
        iconText: "\u{F03CC}"
        text: rv.info && rv.info.action && rv.info.action.label ? strings.t(rv.info.action.label) : strings.t("action.open")
        fontSize: Style.font.bodySmall
        onClicked: root.openTarget(rv.info.action.target)
      }
      Button {
        visible: !!(rv.info && rv.info.action && rv.info.action.type === "copy")
        bordered: true
        iconText: "\u{F0306}"
        text: rv.info && rv.info.action && rv.info.action.label ? strings.t(rv.info.action.label) : ""
        fontSize: Style.font.bodySmall
        onClicked: { root.copyText(rv.info.action.target); root.setStatus("status.copied", "", false) }
      }
      Button {
        bordered: true
        iconText: "\u{F0432}"
        text: strings.t("action.makeQr")
        fontSize: Style.font.bodySmall
        onClicked: root.toGenerator(rv.entry.text)
      }
    }
  }

  KeyboardPanel {
    id: popup
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.popupOpen
    focusTarget: keyCatcher
    contentWidth: popup.fittedContentWidth(Style.space(360))
    contentHeight: popup.fittedContentHeight(col.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: genField.activeFocus || simField.activeFocus
      onCloseRequested: root.close()
      onTextKey: function(t) {
        var tabs = ["scan", "simulate", "generate", "history"]
        if (t >= "1" && t <= "4") root.tab = tabs[Number(t) - 1]
        else if (t === "s") root.scan("area")
        else if (t === "f") root.scan("screen")
        else if (t === "c") root.scan("clipboard")
      }

      Column {
        id: col
        width: parent.width
        spacing: Style.space(10)

        Row {
          spacing: Style.space(8)
          Label {
            text: "\u{F0432}"
            font.pixelSize: Style.font.title
            wrapMode: Text.NoWrap
          }
          Column {
            Label { text: strings.t("title"); font.bold: true; font.pixelSize: Style.font.subtitle; wrapMode: Text.NoWrap }
            Dim { text: strings.t("subtitle"); wrapMode: Text.NoWrap }
          }
        }

        ButtonGroup {
          id: tabs
          focusable: false
          fontSize: Style.font.bodySmall
          value: root.tab
          options: [
            { value: "scan", label: strings.t("tab.scan") },
            { value: "simulate", label: strings.t("tab.simulate") },
            { value: "generate", label: strings.t("tab.generate") },
            { value: "history", label: strings.tn("tab.history", root.history.length).arg(Commons.I18n.formatNumber(root.history.length)) }
          ]
          onChanged: function(v) { root.tab = v; root.setStatus("", "", false) }
        }

        // ---- Scan ----
        Column {
          visible: root.tab === "scan"
          width: parent.width
          spacing: Style.space(10)

          Flow {
            width: parent.width
            spacing: Style.space(6)
            Button {
              bordered: true; iconText: "\u{F0624}"; text: strings.t("scan.area")
              tooltipText: strings.t("scan.areaHint")
              onClicked: root.scan("area")
            }
            Button {
              bordered: true; iconText: "\u{F0379}"; text: strings.t("scan.screen")
              tooltipText: strings.t("scan.screenHint")
              onClicked: root.scan("screen")
            }
            Button {
              bordered: true; iconText: "\u{F014C}"; text: strings.t("scan.clipboard")
              tooltipText: strings.t("scan.clipboardHint")
              onClicked: root.scan("clipboard")
            }
          }

          // The stages of the simulated camera, lit as the scan passes them.
          Flow {
            width: parent.width
            visible: root.scanStep >= 0
            spacing: Style.space(10)
            Repeater {
              model: ["step.select", "step.capture", "step.detect", "step.read"]
              Label {
                readonly property bool done: root.scanStep > index
                readonly property bool current: root.scanStep === index
                text: (done ? "\u{F012C} " : current ? "\u{F0765} " : "\u{F0766} ") + strings.t(modelData)
                wrapMode: Text.NoWrap
                font.pixelSize: Style.font.caption
                font.bold: current
                color: done || current ? Commons.Color.accent : Commons.Color.popups.text
                opacity: done || current ? 1 : 0.5
              }
            }
          }

          Viewfinder {
            anchors.horizontalCenter: parent.horizontalCenter
            visible: root.scanImage !== ""
            width: Style.space(240)
            paper: false
            source: root.scanImage
            scanning: root.scanScanning
            tint: root.scanScanning || root.result ? Commons.Color.accent : Commons.Color.urgent
          }

          Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Style.space(6)
            visible: root.scanGeom !== "" && !root.busy && root.scanImage !== ""
            Dim {
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("scan.region").arg(root.scanGeom)
              wrapMode: Text.NoWrap
            }
            Button {
              bordered: true; iconText: "\u{F0450}"; text: strings.t("scan.rescan"); fontSize: Style.font.bodySmall
              tooltipText: strings.t("scan.rescanHint")
              onClicked: root.scan("rescan")
            }
          }

          ResultView { width: parent.width; entry: root.result }

          Dim {
            width: parent.width
            visible: !root.result && root.scanImage === "" && !root.busy
            text: strings.t("scan.empty")
          }
        }

        // ---- Simulate ----
        Column {
          visible: root.tab === "simulate"
          width: parent.width
          spacing: Style.space(10)

          Dim { width: parent.width; text: strings.t("sim.intro") }

          Flow {
            width: parent.width
            spacing: Style.space(6)
            Repeater {
              model: root.samples.concat([{ id: "custom", payload: "" }])
              Button {
                selected: root.sampleId === modelData.id
                bordered: true
                text: strings.t("sample." + modelData.id)
                fontSize: Style.font.bodySmall
                onClicked: root.sampleId = modelData.id
              }
            }
          }

          TextField {
            id: simField
            visible: root.sampleId === "custom"
            width: parent.width
            placeholderText: strings.t("sim.customPlaceholder")
            onAccepted: root.runSimulation()
            Keys.onEscapePressed: keyCatcher.forceActiveFocus()
          }

          Toggle {
            width: parent.width
            label: strings.t("sim.tamper")
            description: strings.t("sim.tamperHint")
            checked: root.tamperSim
            titleSize: Style.font.bodySmall
            onClicked: root.tamperSim = !root.tamperSim
          }

          Button {
            anchors.horizontalCenter: parent.horizontalCenter
            bordered: true
            iconText: "\u{F0433}"
            text: root.simScanning ? strings.t("sim.running") : strings.t("sim.run")
            onClicked: root.runSimulation()
          }

          Viewfinder {
            anchors.horizontalCenter: parent.horizontalCenter
            visible: root.simImage !== ""
            source: root.simImage
            scanning: root.simScanning
            tint: root.simScanning || (root.simResult && root.simResult.info.valid) ? Commons.Color.accent : Commons.Color.urgent
          }

          ResultView { width: parent.width; entry: root.simResult }
        }

        // ---- Generate ----
        Column {
          visible: root.tab === "generate"
          width: parent.width
          spacing: Style.space(10)

          Row {
            width: parent.width
            spacing: Style.space(6)
            TextField {
              id: genField
              width: parent.width - genButton.width - parent.spacing
              placeholderText: strings.t("gen.placeholder")
              onAccepted: root.generate(text, "generate")
              Keys.onEscapePressed: keyCatcher.forceActiveFocus()
            }
            Button {
              id: genButton
              bordered: true
              iconText: "\u{F0432}"
              text: strings.t("gen.run")
              onClicked: root.generate(genField.text, "generate")
            }
          }

          Viewfinder {
            anchors.horizontalCenter: parent.horizontalCenter
            source: root.genImage
            width: Style.space(200)
          }

          Dim {
            width: parent.width
            visible: root.genImage !== ""
            text: Model.oneLine(root.genText, 120)
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            maximumLineCount: 2
          }

          Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Style.space(6)
            visible: root.genImage !== ""
            Button {
              bordered: true; iconText: "\u{F018F}"; text: strings.t("gen.copyImage"); fontSize: Style.font.bodySmall
              onClicked: root.imageAction("copyimg", root.genImage)
            }
            Button {
              bordered: true; iconText: "\u{F0193}"; text: strings.t("gen.save"); fontSize: Style.font.bodySmall
              onClicked: root.imageAction("save", root.genImage)
            }
            Button {
              bordered: true; iconText: "\u{F0433}"; text: strings.t("gen.verify"); fontSize: Style.font.bodySmall
              tooltipText: strings.t("gen.verifyHint")
              onClicked: {
                root.tab = "simulate"
                root.sampleId = "custom"
                simField.text = root.genText
                root.runSimulation()
              }
            }
          }
        }

        // ---- History ----
        Column {
          visible: root.tab === "history"
          width: parent.width
          spacing: Style.space(6)

          Dim {
            width: parent.width
            visible: root.history.length === 0
            text: strings.t("history.empty")
          }

          Flickable {
            width: parent.width
            height: Math.min(contentHeight, Style.space(260))
            contentHeight: histCol.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            Column {
              id: histCol
              width: parent.width
              spacing: Style.space(2)
              Repeater {
                model: root.history
                Button {
                  width: histCol.width
                  leftAlign: true
                  fontSize: Style.font.bodySmall
                  iconText: modelData.source === "simulate" ? "\u{F0433}" : modelData.source === "clipboard" ? "\u{F014C}" : "\u{F0432}"
                  text: Model.oneLine(modelData.text, 44)
                  tooltipText: root.timeLabel(modelData.at) + " · " + modelData.symbol
                  onClicked: root.showHistory(modelData)
                }
              }
            }
          }

          Toggle {
            width: parent.width
            label: strings.t("settings.autoCopy")
            description: strings.t("settings.autoCopyHint")
            checked: root.autoCopy
            titleSize: Style.font.bodySmall
            onClicked: { root.autoCopy = !root.autoCopy; root.saveState() }
          }
          Toggle {
            width: parent.width
            label: strings.t("settings.notify")
            description: strings.t("settings.notifyHint")
            checked: root.notifyOn
            titleSize: Style.font.bodySmall
            onClicked: { root.notifyOn = !root.notifyOn; root.saveState() }
          }
          Button {
            visible: root.history.length > 0
            bordered: true
            iconText: "\u{F0A7A}"
            text: strings.t("history.clear")
            fontSize: Style.font.bodySmall
            onClicked: { root.history = []; root.saveState() }
          }
        }

        Label {
          width: parent.width
          visible: root.statusKey !== ""
          text: root.statusKey === "" ? "" : root.statusArg !== "" ? strings.t(root.statusKey).arg(root.statusArg) : strings.t(root.statusKey).replace("%1", "").trim()
          color: root.statusBad ? Commons.Color.urgent : Commons.Color.popups.text
          font.pixelSize: Style.font.caption
          opacity: root.statusBad ? 1 : 0.75
        }

        Dim { width: parent.width; text: strings.t("keys") }
      }
    }
  }
}
