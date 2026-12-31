#!/bin/sh
# Compila Nebula Cleaner.app e la mette in /Applications (o in ~/Applications se non è scrivibile).
set -eu
cd "$(dirname "$0")"

if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
  echo "Mancano gli strumenti di Apple per compilare. Li installo: segui la finestra, poi rilancia questo script."
  /usr/bin/xcode-select --install || true
  exit 1
fi

DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
OUT="$DEST/Nebula Cleaner.app"

# Non sovrascrive mai un'app diversa che si chiami allo stesso modo
if [ -e "$OUT" ]; then
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$OUT/Contents/Info.plist" 2>/dev/null || true)"
  [ "$id" = "it.redsolo78.nebula-cleaner" ] || { echo "Errore: $OUT esiste già ed è un'altra app."; exit 1; }
fi

TMP="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/nebula.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
APP="$TMP/Nebula Cleaner.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Lo script deve essere valido per la shell di questo Mac, altrimenti mi fermo prima di sostituire l'app
/bin/sh -n ../uninstall.sh || { echo "Errore: uninstall.sh non è valido su questo Mac. L'app non è stata cambiata."; exit 1; }

echo "Compilo..."
/usr/bin/xcrun swiftc -O -swift-version 5 -framework Cocoa -framework WebKit \
  Sources/Helpers.swift Sources/Archive.swift Sources/main.swift -o "$APP/Contents/MacOS/NebulaCleaner"

cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/ui "$APP/Contents/Resources/ui"
cp Resources/Nebula.icns Resources/askpass.sh ../uninstall.sh ../residui.tsv ../LICENSE-homebrew-cask.txt ../LICENSE-Saira.txt "$APP/Contents/Resources/"
chmod 755 "$APP/Contents/Resources/askpass.sh" "$APP/Contents/Resources/uninstall.sh"

/usr/bin/codesign --force --sign - "$APP"

/usr/bin/pkill -x NebulaCleaner 2>/dev/null || true
# Per macOS ogni compilazione è un'app diversa: il vecchio permesso resta in elenco, acceso, ma non vale.
# Lo tolgo, così si riparte puliti.
/usr/bin/tccutil reset SystemPolicyAllFiles it.redsolo78.nebula-cleaner >/dev/null 2>&1 || true
rm -rf "$OUT"
mv "$APP" "$OUT"

# Prima si chiamava Estirpa: tolgo la versione vecchia e il suo permesso. Lo storico passa a quella nuova da solo.
for old in "/Applications/Estirpa.app" "$HOME/Applications/Estirpa.app"; do
  [ -d "$old" ] || continue
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$old/Contents/Info.plist" 2>/dev/null || true)"
  [ "$id" = "it.redsolo78.estirpa" ] || continue
  /usr/bin/pkill -x Estirpa 2>/dev/null || true
  /usr/bin/tccutil reset SystemPolicyAllFiles it.redsolo78.estirpa >/dev/null 2>&1 || true
  if rm -rf "$old"; then echo "Tolta la versione vecchia: $old"; fi
done

echo "Fatto: $OUT"
echo "Ora aggiungi Nebula Cleaner con + in Impostazioni > Privacy e sicurezza > Accesso completo al disco."
/usr/bin/open "$OUT"
