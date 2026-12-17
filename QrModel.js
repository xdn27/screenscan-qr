// QR payload logic: classifying what a code holds, building demo payloads for
// the simulator, and keeping the scan history. Qt-free so test/model-test.js
// can run it under plain node.
//
// Every string here comes from a scanned image, the clipboard, or a state
// file, so all of it is untrusted: lengths are capped, and nothing is ever
// passed to a shell. Field labels are i18n keys; the QML translates them.

var MAX_PAYLOAD = 4096
var MAX_FIELD = 512
var MAX_HISTORY = 25

function clip(s, n) {
  s = String(s === undefined || s === null ? "" : s)
  return s.length > n ? s.slice(0, n) + "…" : s
}

// bin/qr.sh answers in a small line protocol:
//   OK\t<symbology>\t<image path or ->\n<payload...>
//   IMG\t<path>[\t<geometry>]  (a captured or generated image)
//   NONE | CANCEL | NOIMAGE | ERR\t<message>
function parseReply(text) {
  text = String(text || "")
  var nl = text.indexOf("\n")
  var head = nl < 0 ? text : text.slice(0, nl)
  var body = nl < 0 ? "" : text.slice(nl + 1)
  var parts = head.split("\t")
  var status = parts[0].trim()
  if (status === "OK") {
    var payload = body.replace(/\r?\n$/, "")
    return {
      status: "ok",
      symbol: clip(parts[1] || "QR-Code", 32),
      image: parts[2] && parts[2] !== "-" ? clip(parts[2], 1024) : "",
      text: payload.length > MAX_PAYLOAD ? payload.slice(0, MAX_PAYLOAD) : payload,
      truncated: payload.length > MAX_PAYLOAD
    }
  }
  if (status === "IMG") {
    var geom = /^-?\d+,-?\d+ \d+x\d+$/.test(parts[2] || "") ? parts[2] : ""
    return { status: "img", image: clip(parts[1] || "", 1024), geometry: geom }
  }
  if (status === "NONE") return { status: "none" }
  if (status === "CANCEL") return { status: "cancel" }
  if (status === "NOIMAGE") return { status: "noimage" }
  if (status === "ERR") return { status: "error", message: clip(parts.slice(1).join(" "), 200) }
  return { status: "error", message: clip(head, 200) }
}

// ---- Classification --------------------------------------------------------

// isEnum: the value is one of a fixed set ("ok", "static", ...) that the QML
// translates as "value.<value>" instead of showing as-is.
function field(label, value, isEnum) {
  return { label: label, value: clip(value, MAX_FIELD), isEnum: !!isEnum }
}

// MECARD / WIFI style "K:v;K:v;;" with backslash escapes for ; , : \ "
function splitEscaped(body) {
  var out = []
  var cur = ""
  for (var i = 0; i < body.length; i++) {
    var c = body[i]
    if (c === "\\" && i + 1 < body.length) { cur += body[++i]; continue }
    if (c === ";") { out.push(cur); cur = ""; continue }
    cur += c
  }
  if (cur !== "") out.push(cur)
  return out
}

function keyValues(body) {
  var map = {}
  splitEscaped(body).forEach(function(part) {
    var i = part.indexOf(":")
    if (i <= 0) return
    var k = part.slice(0, i).toUpperCase()
    if (!(k in map)) map[k] = part.slice(i + 1)
  })
  return map
}

function isWebUrl(s) {
  return /^https?:\/\/[^\s<>"'`]+$/i.test(String(s || "")) && String(s).length <= 2048
}

function hostOf(url) {
  var m = /^https?:\/\/(?:[^@\/?#]*@)?([^\/?#:]+)/i.exec(url)
  return m ? m[1].toLowerCase() : ""
}

// CRC-16/CCITT-FALSE, the checksum EMVCo merchant QR (and so QRIS) uses.
function crc16(str) {
  var crc = 0xFFFF
  for (var i = 0; i < str.length; i++) {
    crc ^= (str.charCodeAt(i) & 0xFF) << 8
    for (var b = 0; b < 8; b++) crc = (crc & 0x8000) ? ((crc << 1) ^ 0x1021) & 0xFFFF : (crc << 1) & 0xFFFF
  }
  return ("0000" + crc.toString(16).toUpperCase()).slice(-4)
}

function parseTlv(s) {
  var out = []
  var i = 0
  while (i < s.length) {
    if (i + 4 > s.length) return null
    var tag = s.substr(i, 2)
    var len = parseInt(s.substr(i + 2, 2), 10)
    if (!/^\d\d$/.test(tag) || !/^\d\d$/.test(s.substr(i + 2, 2)) || i + 4 + len > s.length) return null
    out.push({ tag: tag, value: s.substr(i + 4, len) })
    i += 4 + len
  }
  return out
}

function tlv(tag, value) {
  value = String(value)
  return tag + ("0" + value.length).slice(-2) + value
}

var CURRENCIES = { "360": "IDR", "840": "USD", "702": "SGD", "458": "MYR", "764": "THB", "978": "EUR" }

function classifyEmv(text) {
  var items = parseTlv(text)
  if (!items || items.length < 3 || items[0].tag !== "00") return null
  var get = function(t) { for (var i = 0; i < items.length; i++) if (items[i].tag === t) return items[i].value; return "" }
  var isQris = false
  var merchantIds = []
  items.forEach(function(it) {
    var n = parseInt(it.tag, 10)
    if (n < 26 || n > 51) return
    var sub = parseTlv(it.value) || []
    sub.forEach(function(s) {
      if (s.tag === "00" && /QRIS/i.test(s.value)) isQris = true
      if (s.tag === "02" || s.tag === "01") merchantIds.push(s.value)
    })
    if (/QRIS/i.test(it.value)) isQris = true
  })

  var crcTag = text.lastIndexOf("6304")
  var crcOk = crcTag >= 0 && crcTag + 8 === text.length
    && crc16(text.slice(0, crcTag + 4)) === text.slice(crcTag + 4).toUpperCase()

  var fields = []
  var name = get("59")
  if (name) fields.push(field("field.merchant", name))
  var city = get("60")
  if (city) fields.push(field("field.city", city))
  var cur = CURRENCIES[get("53")] || get("53")
  var amount = get("54")
  fields.push(field("field.amount", amount ? (cur ? cur + " " : "") + amount : "—"))
  fields.push(field("field.qrType", get("01") === "12" ? "dynamic" : "static", true))
  if (merchantIds.length) fields.push(field("field.merchantId", merchantIds[0]))
  if (get("52")) fields.push(field("field.mcc", get("52")))
  if (get("58")) fields.push(field("field.country", get("58")))
  fields.push(field("field.checksum", crcOk ? "ok" : "invalid", true))

  return {
    kind: isQris ? "qris" : "payment",
    summary: clip(name || "EMV", 80),
    fields: fields,
    valid: crcOk,
    action: null
  }
}

function classify(text) {
  text = String(text || "")
  var t = text.trim()
  var lower = t.toLowerCase()

  if (isWebUrl(t)) {
    return { kind: "url", summary: hostOf(t), fields: [field("field.host", hostOf(t)),
      field("field.secure", /^https:/i.test(t) ? "yes" : "no", true)], valid: true, action: { type: "open", target: t } }
  }

  if (lower.indexOf("wifi:") === 0) {
    var w = keyValues(t.slice(5))
    var auth = (w.T || "nopass").toUpperCase()
    var fields = [field("field.ssid", w.S || ""), (auth === "NOPASS" ? field("field.security", "open", true) : field("field.security", auth))]
    if (w.P) fields.push(field("field.password", w.P))
    if (/^true$/i.test(w.H || "")) fields.push(field("field.hidden", "yes", true))
    return { kind: "wifi", summary: clip(w.S || "Wi-Fi", 80), fields: fields, valid: !!w.S,
      action: w.P ? { type: "copy", target: w.P, label: "action.copyPassword" } : null }
  }

  if (lower.indexOf("mailto:") === 0) {
    var addr = t.slice(7).split("?")[0]
    var sub = /[?&]subject=([^&]*)/i.exec(t)
    var mf = [field("field.email", decodeSafe(addr))]
    if (sub) mf.push(field("field.subject", decodeSafe(sub[1])))
    return { kind: "email", summary: clip(decodeSafe(addr), 80), fields: mf, valid: true, action: null }
  }
  if (lower.indexOf("matmsg:") === 0) {
    var mm = keyValues(t.slice(7))
    return { kind: "email", summary: clip(mm.TO || "", 80),
      fields: [field("field.email", mm.TO || ""), field("field.subject", mm.SUB || ""), field("field.message", mm.BODY || "")],
      valid: !!mm.TO, action: null }
  }

  if (lower.indexOf("tel:") === 0) {
    var num = t.slice(4)
    return { kind: "phone", summary: clip(num, 40), fields: [field("field.phone", num)], valid: true,
      action: { type: "copy", target: num, label: "action.copyNumber" } }
  }

  if (lower.indexOf("smsto:") === 0 || lower.indexOf("sms:") === 0) {
    var rest = t.slice(t.indexOf(":") + 1)
    var i = rest.indexOf(":")
    var to = i < 0 ? rest.split("?")[0] : rest.slice(0, i)
    var msg = i < 0 ? ((/[?&]body=([^&]*)/i.exec(rest) || [])[1] || "") : rest.slice(i + 1)
    return { kind: "sms", summary: clip(to, 40), fields: [field("field.phone", to), field("field.message", decodeSafe(msg))],
      valid: !!to, action: { type: "copy", target: to, label: "action.copyNumber" } }
  }

  var geo = /^geo:(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)/i.exec(t)
  if (geo) {
    var lat = parseFloat(geo[1]), lng = parseFloat(geo[2])
    var ok = Math.abs(lat) <= 90 && Math.abs(lng) <= 180
    return { kind: "geo", summary: geo[1] + ", " + geo[2],
      fields: [field("field.latitude", geo[1]), field("field.longitude", geo[2])], valid: ok,
      action: ok ? { type: "open", target: "https://www.openstreetmap.org/?mlat=" + lat + "&mlon=" + lng + "#map=16/" + lat + "/" + lng,
        label: "action.openMap" } : null }
  }

  if (/^begin:vcard/i.test(t)) {
    var vf = []
    var name = ""
    t.split(/\r?\n/).forEach(function(line) {
      var m = /^([A-Za-z]+)(?:;[^:]*)?:(.*)$/.exec(line)
      if (!m) return
      var k = m[1].toUpperCase(), v = m[2].replace(/\\([,;\\])/g, "$1").replace(/\\n/gi, " ")
      if (k === "FN") { name = v; vf.push(field("field.name", v)) }
      else if (k === "N" && !name) { name = v.split(";").reverse().join(" ").trim(); }
      else if (k === "TEL") vf.push(field("field.phone", v))
      else if (k === "EMAIL") vf.push(field("field.email", v))
      else if (k === "ORG") vf.push(field("field.org", v.replace(/;/g, " ")))
      else if (k === "TITLE") vf.push(field("field.title", v))
      else if (k === "URL") vf.push(field("field.url", v))
      else if (k === "ADR") vf.push(field("field.address", v.split(";").filter(function(x) { return x }).join(", ")))
    })
    if (!vf.length && name) vf.push(field("field.name", name))
    return { kind: "contact", summary: clip(name || "vCard", 80), fields: vf, valid: !!name, action: null }
  }

  if (lower.indexOf("mecard:") === 0) {
    var mc = keyValues(t.slice(7))
    var nm = (mc.N || "").split(",").reverse().join(" ").trim()
    var cf = [field("field.name", nm)]
    if (mc.TEL) cf.push(field("field.phone", mc.TEL))
    if (mc.EMAIL) cf.push(field("field.email", mc.EMAIL))
    if (mc.URL) cf.push(field("field.url", mc.URL))
    return { kind: "contact", summary: clip(nm || "MECARD", 80), fields: cf, valid: !!nm, action: null }
  }

  if (/^000201/.test(t)) {
    var emv = classifyEmv(t)
    if (emv) return emv
  }

  if (/^otpauth:\/\//i.test(t)) {
    var label = decodeSafe((/^otpauth:\/\/[a-z]+\/([^?]*)/i.exec(t) || [])[1] || "")
    var issuer = decodeSafe((/[?&]issuer=([^&]*)/i.exec(t) || [])[1] || "")
    var of = [field("field.account", label)]
    if (issuer) of.push(field("field.issuer", issuer))
    return { kind: "otp", summary: clip(issuer || label, 80), fields: of, valid: true, action: null }
  }

  var lines = t.split(/\n/).length
  return { kind: t === "" ? "empty" : "text", summary: clip(t.split(/\n/)[0], 80),
    fields: [field("field.length", String(t.length)), field("field.lines", String(lines))], valid: t !== "", action: null }
}

function decodeSafe(s) {
  try { return decodeURIComponent(String(s).replace(/\+/g, " ")) } catch (e) { return String(s) }
}

// ---- Simulator samples -----------------------------------------------------
// Fictional data only: the merchant, its id, and the Wi-Fi network are made
// up, so a phone that scans the generated code learns nothing real.

function demoQris(amount) {
  var account = tlv("00", "ID.CO.QRIS.WWW") + tlv("02", "ID0000000000DEMO") + tlv("03", "UMI")
  var body = tlv("00", "01") + tlv("01", amount ? "12" : "11") + tlv("51", account)
    + tlv("52", "5812") + tlv("53", "360") + (amount ? tlv("54", String(amount)) : "")
    + tlv("58", "ID") + tlv("59", "TOKO CONTOH SIMULASI") + tlv("60", "JAKARTA") + tlv("61", "10110")
    + "6304"
  return body + crc16(body)
}

function samples() {
  return [
    { id: "url", payload: "https://omarchy.org" },
    { id: "wifi", payload: "WIFI:T:WPA;S:Kopi Demo;P:simulasi123;;" },
    { id: "qris", payload: demoQris(25000) },
    { id: "contact", payload: "BEGIN:VCARD\nVERSION:3.0\nFN:Budi Contoh\nORG:PT Simulasi\nTEL:+62 812 0000 0000\nEMAIL:budi@example.com\nEND:VCARD" },
    { id: "geo", payload: "geo:-6.175392,106.827153" },
    { id: "text", payload: "Halo! Ini hanya simulasi scan QR." }
  ]
}

// Flip one character of a payload, to show what a damaged or forged code does
// to a checksum (meaningful for QRIS) without touching the original.
function tamper(payload) {
  payload = String(payload || "")
  if (payload.length < 2) return payload + "?"
  var i = /^000201/.test(payload) ? payload.indexOf("TOKO") : Math.floor(payload.length / 2)
  if (i < 0) i = Math.floor(payload.length / 2)
  var c = payload[i]
  var r = c === "X" ? "Y" : "X"
  return payload.slice(0, i) + r + payload.slice(i + 1)
}

// ---- History ---------------------------------------------------------------

function addHistory(list, entry) {
  var out = [{ text: clip(entry.text, MAX_PAYLOAD), symbol: clip(entry.symbol || "QR-Code", 32),
    source: clip(entry.source || "", 16), at: Number(entry.at) || 0 }]
  ;(list || []).forEach(function(e) { if (e.text !== entry.text && out.length < MAX_HISTORY) out.push(e) })
  return out
}

function parseState(text) {
  var state = { history: [], autoCopy: true, notify: true }
  try {
    var j = JSON.parse(String(text || ""))
    if (j && typeof j === "object") {
      if (typeof j.autoCopy === "boolean") state.autoCopy = j.autoCopy
      if (typeof j.notify === "boolean") state.notify = j.notify
      if (Array.isArray(j.history)) {
        j.history.slice(0, MAX_HISTORY).forEach(function(e) {
          if (e && typeof e.text === "string" && e.text !== "")
            state.history.push({ text: clip(e.text, MAX_PAYLOAD), symbol: clip(typeof e.symbol === "string" ? e.symbol : "QR-Code", 32),
              source: clip(typeof e.source === "string" ? e.source : "", 16), at: Number(e.at) || 0 })
        })
      }
    }
  } catch (e) {}
  return state
}

// ---- Safe sinks ------------------------------------------------------------

// Notification bodies can be read as markup, and omarchy-notification-send
// parses its arguments, so a body must never start with "-" either.
function notifySafe(s) {
  s = clip(String(s || "").replace(/[\r\n\t]+/g, " "), 160)
    .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  return /^-/.test(s) ? "\u2192 " + s : s
}

// What a notification may say about a result: the non-secret summary only.
// Free text and OTP keys can be anything, so they get nothing.
function notifySummary(info) {
  if (!info || info.kind === "text" || info.kind === "empty" || info.kind === "otp") return ""
  return notifySafe(oneLine(info.summary, 80))
}

function oneLine(s, n) {
  return clip(String(s || "").replace(/\s+/g, " ").trim(), n || 80)
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    parseReply: parseReply, classify: classify, crc16: crc16, parseTlv: parseTlv, demoQris: demoQris,
    samples: samples, tamper: tamper, addHistory: addHistory, parseState: parseState,
    notifySafe: notifySafe, notifySummary: notifySummary, oneLine: oneLine, isWebUrl: isWebUrl, MAX_HISTORY: MAX_HISTORY
  }
}
