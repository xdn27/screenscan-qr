# ScreenScan QR

An [Omarchy](https://omarchy.org) bar widget that scans QR codes straight off your screen. Select an area like you would for a screenshot, and the capture is shown in a simulated camera viewfinder while it is scanned. The decoded content is then broken down into something readable.

![ScreenScan QR](preview.png)

## Features

- **Scan a screen area**: drag over any QR code on screen (a web page, a video call, a PDF). The panel shows the capture in a viewfinder with a sweeping scan line and four steps: *Select area → Capture → Find code → Read content*. **Scan again** re-captures the same area.
- **Scan the whole monitor** or **the clipboard** (an image, or an image file copied from a file manager).
- **Understands the payload**:
  - links (open in browser, http/https only)
  - Wi-Fi (network, security, password; copy password)
  - email, phone, SMS, geo location (open map)
  - vCard / MECARD contacts
  - one-time-password (2FA) keys
  - **QRIS / EMVCo payment codes** (merchant, city, amount, static/dynamic, MCC, and CRC-16 checksum verification)
  - plain text
- **Samples**: no QR code at hand? Pick a sample (link, Wi-Fi, QRIS, contact, location, text, or your own text). It is encoded into a real QR image and run through the same simulated camera. *Damage the code* flips one character first, to show a checksum failing. All sample data is fictional.
- **Generate** a QR code from text: copy the image, save it to `~/Pictures`, or test-scan it.
- **History** of the last 25 results, with optional auto-copy to clipboard and notifications.
- English and Indonesian, following Omarchy's language setting.

## Requirements

`zbar` (zbarimg), `qrencode`, `grim`, `slurp`, `wl-clipboard`

```bash
sudo pacman -S --needed zbar qrencode grim slurp wl-clipboard
```

## Install

```bash
omarchy plugin add https://github.com/xdn27/screenscan-qr --enable
```

Or manually:

```bash
git clone https://github.com/xdn27/screenscan-qr ~/.config/omarchy/plugins/io.github.xdn27.screenscan-qr
omarchy bar put io.github.xdn27.screenscan-qr --section right
```

## Remove

```bash
omarchy plugin remove io.github.xdn27.screenscan-qr
```

For a manual install, delete `~/.config/omarchy/plugins/io.github.xdn27.screenscan-qr`. The history lives in `~/.local/state/omarchy/settings/screenscan-qr.json`; delete that file too if you want it gone.

## Usage

| Action | Result |
|---|---|
| Left click | open the panel |
| Right click | scan a screen area right away |
| Middle click | scan the clipboard |
| `1`–`4` in the panel | switch tabs |
| `s` / `f` / `c` | scan area / full screen / clipboard |
| `Esc` | close (or cancel an area selection) |

### Keybinding / IPC

```bash
omarchy-shell io.github.xdn27.screenscan-qr scanArea
omarchy-shell io.github.xdn27.screenscan-qr scanScreen
omarchy-shell io.github.xdn27.screenscan-qr scanClipboard
omarchy-shell io.github.xdn27.screenscan-qr scanRegion "100,100 400x400"   # fixed area, slurp format
omarchy-shell io.github.xdn27.screenscan-qr simulate qris false            # url|wifi|qris|contact|geo|text|custom, damaged
omarchy-shell io.github.xdn27.screenscan-qr generate "some text"
omarchy-shell io.github.xdn27.screenscan-qr toggle
```

For example, in `~/.config/hypr/bindings.conf`:

```
bindd = SUPER SHIFT, Q, Scan QR on screen, exec, omarchy-shell io.github.xdn27.screenscan-qr scanArea
```

## Privacy and safety

- Everything runs locally. Nothing is uploaded, and the plugin makes no network requests.
- Captures and generated images live in `$XDG_RUNTIME_DIR/screenscan-qr` (RAM, cleared on logout). Only the newest few are kept.
- Decoded text is treated as untrusted:
  - shown as plain text only
  - passed to commands as arguments, never through a shell
  - only `http(s)` links can be opened
  - notification text is escaped

## Development

```bash
bash test/test.sh                 # payload parsing + real qrencode/zbarimg round trips
omarchy plugin validate .
omarchy agent look plugin .
```

## License

MIT
