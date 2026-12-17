// Run with: bash test/test.sh
const assert = require("assert")
const M = require("../QrModel.js")
let n = 0
function t(name, fn) { try { fn(); n++ } catch (e) { console.error("✗ " + name + "\n   " + e.message); process.exitCode = 1 } }

t("crc16 CCITT-FALSE check value", () => assert.strictEqual(M.crc16("123456789"), "29B1"))

t("every sample classifies as its own kind and is valid", () => {
  const want = { url: "url", wifi: "wifi", qris: "qris", contact: "contact", geo: "geo", text: "text" }
  M.samples().forEach(s => {
    const c = M.classify(s.payload)
    assert.strictEqual(c.kind, want[s.id], s.id)
    assert.ok(c.valid, s.id + " valid")
  })
})

t("tampered QRIS fails its checksum", () => {
  const c = M.classify(M.tamper(M.demoQris(25000)))
  assert.strictEqual(c.kind, "qris")
  assert.strictEqual(c.valid, false)
  assert.ok(c.fields.some(f => f.label === "field.checksum" && f.value === "invalid" && f.isEnum))
})

t("static QRIS without amount", () => {
  const c = M.classify(M.demoQris(0))
  assert.ok(c.valid)
  assert.ok(c.fields.some(f => f.label === "field.qrType" && f.value === "static"))
})

t("wifi with escaped separators", () => {
  const c = M.classify("WIFI:S:My\\;Net;T:WPA;P:pa\\:ss\\\\;H:true;;")
  const get = l => c.fields.find(f => f.label === l).value
  assert.strictEqual(get("field.ssid"), "My;Net")
  assert.strictEqual(get("field.password"), "pa:ss\\")
  assert.strictEqual(c.action.target, "pa:ss\\")
})

t("only http(s) links get an open action", () => {
  assert.strictEqual(M.classify("https://example.com/a?b=1").action.type, "open")
  assert.strictEqual(M.classify("javascript:alert(1)").action, null)
  assert.strictEqual(M.classify("file:///etc/passwd").action, null)
  assert.strictEqual(M.isWebUrl("https://x.y/<img>"), false)
})

t("geo opens a map, out-of-range does not", () => {
  assert.strictEqual(M.classify("geo:-6.2,106.8").action.type, "open")
  assert.strictEqual(M.classify("geo:123,500").valid, false)
})

t("other kinds", () => {
  assert.strictEqual(M.classify("mailto:a@b.c?subject=Hi%20there").fields[1].value, "Hi there")
  assert.strictEqual(M.classify("tel:+62811").kind, "phone")
  assert.strictEqual(M.classify("SMSTO:+62811:halo").fields[1].value, "halo")
  assert.strictEqual(M.classify("MECARD:N:Contoh,Budi;TEL:123;;").summary, "Budi Contoh")
  assert.strictEqual(M.classify("otpauth://totp/Acme:me?secret=X&issuer=Acme").kind, "otp")
})

t("parseReply protocol", () => {
  const r = M.parseReply("OK\tQR-Code\t/run/x.png\nline1\nline2\n")
  assert.deepStrictEqual([r.status, r.symbol, r.image, r.text], ["ok", "QR-Code", "/run/x.png", "line1\nline2"])
  assert.strictEqual(M.parseReply("OK\tEAN-13\t-\n123\n").image, "")
  assert.strictEqual(M.parseReply("NONE\n").status, "none")
  assert.strictEqual(M.parseReply("CANCEL").status, "cancel")
  assert.strictEqual(M.parseReply("ERR\tboom\n").message, "boom")
  assert.strictEqual(M.parseReply("garbage").status, "error")
  assert.strictEqual(M.parseReply("OK\tQR\t-\n" + "a".repeat(9000)).text.length, 4096)
})

t("notification text is markup-safe and never an option", () => {
  const s = M.notifySafe('<img src="https://example.invalid/t">&')
  assert.ok(!/[<>]/.test(s) && s.includes("&lt;img") && s.endsWith("&amp;"))
  assert.ok(!M.notifySafe("--exec rm -rf ~").startsWith("-"))
  assert.ok(!/\n/.test(M.notifySafe("a\nb")))
})

t("field values are capped", () => {
  const c = M.classify("WIFI:S:" + "x".repeat(5000) + ";;")
  assert.ok(c.fields[0].value.length <= 513)
})

t("state file: garbage and hostile shapes", () => {
  assert.deepStrictEqual(M.parseState("not json"), { history: [], autoCopy: true, notify: true })
  const s = M.parseState(JSON.stringify({ autoCopy: "yes", notify: false,
    history: [null, 5, { text: "" }, { text: "ok", symbol: { x: 1 }, at: "nan" }].concat(Array(100).fill({ text: "z" })) }))
  assert.strictEqual(s.autoCopy, true)
  assert.strictEqual(s.notify, false)
  assert.strictEqual(s.history[0].text, "ok")
  assert.strictEqual(s.history[0].symbol, "QR-Code")
  assert.ok(s.history.length <= M.MAX_HISTORY)
})

t("history dedupes and caps", () => {
  let h = []
  for (let i = 0; i < 40; i++) h = M.addHistory(h, { text: "t" + (i % 30), at: i })
  assert.strictEqual(h.length, M.MAX_HISTORY)
  assert.strictEqual(h[0].text, "t9")
  assert.strictEqual(new Set(h.map(e => e.text)).size, h.length)
})

t("notifications never carry the payload", () => {
  assert.strictEqual(M.notifySummary(M.classify("secret text 123")), "")
  assert.strictEqual(M.notifySummary(M.classify("otpauth://totp/A:me?secret=ABC&issuer=A")), "")
  const wifi = M.notifySummary(M.classify("WIFI:T:WPA;S:Home;P:hunter2;;"))
  assert.strictEqual(wifi, "Home")
  assert.ok(!M.notifySummary(M.classify("https://x.example/reset?token=abc")).includes("token"))
  assert.strictEqual(M.notifySummary(M.classify("WIFI:S:<b>x</b>;;")), "&lt;b&gt;x&lt;/b&gt;")
})

console.log((process.exitCode ? "model: FAILED, " : "model: ") + n + " passed")
