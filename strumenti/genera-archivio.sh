#!/bin/sh
# Genera l'archivio e lo accetta solo se sembra sano.
#   genera-archivio.sh CARTELLA_HOMEBREW_CASK ARCHIVIO_ATTUALE ARCHIVIO_NUOVO
set -eu
[ $# -eq 3 ] || { echo "uso: genera-archivio.sh CARTELLA_HOMEBREW_CASK ARCHIVIO_ATTUALE ARCHIVIO_NUOVO" >&2; exit 1; }
mkdir -p "$(dirname "$3")"
ruby "$(dirname "$0")/estrai-residui.rb" "$1" > "$3.tmp"
old="$(grep -vc '^#' "$2")"; new="$(grep -vc '^#' "$3.tmp" || true)"
echo "righe: $old prima, $new adesso"
if [ $((new * 10)) -lt $((old * 8)) ]; then
  echo "Errore: il nuovo archivio ha perso troppe righe, tengo quello di prima." >&2
  exit 1
fi
for app in "Google Chrome" Firefox Spotify VLC; do
  grep -q "^$app	" "$3.tmp" || { echo "Errore: manca $app, qualcosa è andato storto." >&2; exit 1; }
done
mv "$3.tmp" "$3"
