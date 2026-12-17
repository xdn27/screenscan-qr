#!/usr/bin/env bash
# Helper for the ScreenScan QR bar widget. Every argument arrives as argv from
# QML, never through a shell string, and the answer is one header line
# (see QrModel.parseReply) optionally followed by the payload.
#
#   qr.sh area                 select a region with slurp, then decode it
#   qr.sh screen               decode the whole screen
#   qr.sh clipboard            decode an image (or a copied image file) on the clipboard
#   qr.sh capture area [#rgb]  select a region like a screenshot; print IMG<TAB>path<TAB>geometry
#   qr.sh capture screen       capture the focused monitor
#   qr.sh capture geom <g>     capture the same region again ("x,y wxh")
#   qr.sh capture clipboard    copy the clipboard image into the runtime dir
#   qr.sh decode <image>       decode an image this script captured or generated
#   qr.sh generate <text>      encode text into a PNG and print IMG<TAB>path
#   qr.sh copyimg <png>        put a generated PNG on the clipboard
#   qr.sh save <png>           copy a generated PNG to ~/Pictures

set -u
umask 077

dir="${XDG_RUNTIME_DIR:-$HOME/.cache}/screenscan-qr"
mkdir -p "$dir"

err() { printf 'ERR\t%s\n' "$*"; exit 0; }

need() { command -v "$1" >/dev/null 2>&1 || err "missing $1"; }

# Nothing here reads stdin. slurp in particular reads predefined boxes from a
# stdin that is not a terminal before it shows anything, and the shell hands
# its children a pipe that never closes: it would wait forever.
exec </dev/null

# Keep only the newest few images so the runtime dir never grows.
prune() {
  ls -1t "$dir"/$1-*.png 2>/dev/null | tail -n +"$2" | xargs -r rm -f --
}

decode() {
  need zbarimg
  local img=$1 keep=${2:--} out rc
  out=$(zbarimg -q -1 --nodbus -- "$img" 2>/dev/null)
  rc=$?
  if [ $rc -eq 0 ] && [ -n "$out" ]; then
    # zbarimg prints "<Symbology>:<data>"
    printf 'OK\t%s\t%s\n%s\n' "${out%%:*}" "$keep" "${out#*:}"
  elif [ $rc -eq 4 ] || [ -z "$out" ]; then
    echo NONE
  else
    err "zbarimg failed ($rc)"
  fi
}

# Only images this script wrote (or captured) may be handed back in.
inside() {
  local real
  real=$(realpath -e -- "$1" 2>/dev/null) || err "no such image"
  case "$real" in "$dir"/*) printf '%s' "$real" ;; *) err "image outside $dir" ;; esac
}

stamp() { date +%Y%m%d-%H%M%S-%N; }

case "${1:-}" in
  area)
    need slurp; need grim
    geom=$(slurp 2>/dev/null) || { echo CANCEL; exit 0; }
    [ -n "$geom" ] || { echo CANCEL; exit 0; }
    shot="$dir/shot-$(stamp).png"
    grim -g "$geom" "$shot" 2>/dev/null || err "grim failed"
    prune shot 6
    decode "$shot" "$shot"
    ;;
  screen)
    need grim
    shot="$dir/shot-$(stamp).png"
    grim "$shot" 2>/dev/null || err "grim failed"
    prune shot 6
    decode "$shot" "$shot"
    ;;
  clipboard)
    need wl-paste
    types=$(wl-paste --list-types 2>/dev/null) || { echo NOIMAGE; exit 0; }
    img_type=$(printf '%s\n' "$types" | grep -m1 '^image/')
    if [ -n "$img_type" ]; then
      shot="$dir/clip-$(stamp).png"
      wl-paste --no-newline --type "$img_type" > "$shot" 2>/dev/null || err "wl-paste failed"
      prune clip 4
      decode "$shot" "$shot"
    elif printf '%s\n' "$types" | grep -qx 'text/uri-list'; then
      # A file copied in a file manager: decode the first image it names.
      uri=$(wl-paste --no-newline --type text/uri-list 2>/dev/null | tr -d '\r' | grep -m1 '^file://')
      path=$(printf '%s' "${uri#file://}" | sed 's/%\([0-9A-Fa-f][0-9A-Fa-f]\)/\\x\1/g')
      path=$(printf '%b' "$path")
      [ -f "$path" ] || { echo NOIMAGE; exit 0; }
      case "${path,,}" in *.png|*.jpg|*.jpeg|*.gif|*.bmp|*.webp|*.tif|*.tiff|*.pnm|*.ppm) ;; *) echo NOIMAGE; exit 0 ;; esac
      decode "$path" -
    else
      echo NOIMAGE
    fi
    ;;
  capture)
    shot="$dir/shot-$(stamp).png"
    case "${2:-}" in
      area|geom)
        need slurp; need grim
        if [ "$2" = area ]; then
          # slurp's default background is fully transparent here, which
          # leaves no sign that a selection is waiting: dim the screen and
          # draw the selection in the theme's accent instead.
          accent=${3:-}
          [[ "$accent" =~ ^#[0-9a-fA-F]{6}$ ]] || accent="#89b4fa"
          geom=$(timeout 60 slurp -d -b '#00000088' -c "${accent}ff" -s "${accent}22" -B '#00000044' -w 2 </dev/null 2>/dev/null) \
            || { echo CANCEL; exit 0; }
        else
          geom=${3:-}
          [[ "$geom" =~ ^-?[0-9]+,-?[0-9]+\ [0-9]+x[0-9]+$ ]] || err "bad geometry"
        fi
        [ -n "$geom" ] || { echo CANCEL; exit 0; }
        grim -g "$geom" "$shot" 2>/dev/null || err "grim failed"
        ;;
      screen)
        need grim
        mon=$(hyprctl activeworkspace -j 2>/dev/null | sed -n 's/.*"monitor": *"\([^"]*\)".*/\1/p' | head -1)
        if [ -n "$mon" ]; then grim -o "$mon" "$shot" 2>/dev/null || err "grim failed"
        else grim "$shot" 2>/dev/null || err "grim failed"; fi
        geom=""
        ;;
      clipboard)
        need wl-paste
        types=$(wl-paste --list-types 2>/dev/null) || { echo NOIMAGE; exit 0; }
        img_type=$(printf '%s\n' "$types" | grep -m1 '^image/')
        shot="$dir/shot-$(stamp).img"
        if [ -n "$img_type" ]; then
          wl-paste --no-newline --type "$img_type" > "$shot" 2>/dev/null || err "wl-paste failed"
        elif printf '%s\n' "$types" | grep -qx 'text/uri-list'; then
          uri=$(wl-paste --no-newline --type text/uri-list 2>/dev/null | tr -d '\r' | grep -m1 '^file://')
          path=$(printf '%b' "$(printf '%s' "${uri#file://}" | sed 's/%\([0-9A-Fa-f][0-9A-Fa-f]\)/\\x\1/g')")
          [ -f "$path" ] || { echo NOIMAGE; exit 0; }
          case "${path,,}" in *.png|*.jpg|*.jpeg|*.gif|*.bmp|*.webp|*.tif|*.tiff|*.pnm|*.ppm) ;; *) echo NOIMAGE; exit 0 ;; esac
          [ "$(stat -c %s -- "$path")" -le 52428800 ] || err "image too large"
          cp -- "$path" "$shot" || err "copy failed"
        else
          echo NOIMAGE; exit 0
        fi
        geom=""
        ;;
      *) err "usage" ;;
    esac
    prune shot 8
    ls -1t "$dir"/shot-*.img 2>/dev/null | tail -n +4 | xargs -r rm -f --
    printf 'IMG\t%s\t%s\n' "$shot" "$geom"
    ;;
  decode)
    [ $# -ge 2 ] || err "usage"
    img=$(inside "$2"); [ "${img:0:3}" = "ERR" ] && { echo "$img"; exit 0; }
    decode "$img" "$img"
    ;;
  generate)
    need qrencode
    [ $# -ge 2 ] || err "usage"
    [ -n "$2" ] || err "empty text"
    out="$dir/gen-$(stamp).png"
    printf '%s' "$2" | qrencode -t PNG -s 8 -m 2 -l M -o "$out" 2>/dev/null || err "text too long for a QR code"
    prune gen 6
    printf 'IMG\t%s\n' "$out"
    ;;
  copyimg)
    need wl-copy
    img=$(inside "${2:-}"); [ "${img:0:3}" = "ERR" ] && { echo "$img"; exit 0; }
    wl-copy --type image/png < "$img" || err "wl-copy failed"
    echo DONE
    ;;
  save)
    img=$(inside "${2:-}"); [ "${img:0:3}" = "ERR" ] && { echo "$img"; exit 0; }
    dest="$(xdg-user-dir PICTURES 2>/dev/null || echo "$HOME/Pictures")"
    mkdir -p "$dest"
    target="$dest/qr-$(date +%Y%m%d-%H%M%S).png"
    cp -- "$img" "$target" && chmod 644 "$target" || err "save failed"
    printf 'SAVED\t%s\n' "$target"
    ;;
  *)
    err "unknown command"
    ;;
esac
