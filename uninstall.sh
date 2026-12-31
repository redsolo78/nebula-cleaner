#!/bin/sh
# macOS App Uninstaller - POSIX /bin/sh  (v3.1)
#
# Accesso completo al disco (FDA):
#   con --delete lo script richiede che il terminale abbia l'Accesso completo al disco;
#   se manca mostra un popup e apre le Impostazioni. Tu attivi l'interruttore ed esci dal
#   terminale: lo script lo riapre e rilancia lo stesso comando (Terminale e iTerm2).
#   A fine --delete (anche su errore o Ctrl+C) il permesso viene revocato con tccutil,
#   salvo --keep-fda. Il dry-run non tocca il permesso.
#
# Uso:
#   ./uninstall.sh "NomeApp"                      # dry-run (default, non cancella nulla)
#   ./uninstall.sh "NomeApp.app" --delete         # rimuove chiedendo conferma per ogni elemento
#   ./uninstall.sh "NomeApp" --delete --force     # rimuove senza conferma i match per bundle ID
#   ./uninstall.sh --bundle-id com.vendor.App --delete
#
# Opzioni:
#   --delete        rimuove davvero (senza: dry-run)
#   --force         niente conferma per i match "sicuri" (app + bundle ID);
#                   i match per NOME e le altre copie dell'app chiedono SEMPRE conferma
#   --kill          chiude l'app se in esecuzione prima di rimuoverla
#   --forget-pkg    esegue pkgutil --forget sulle ricevute trovate
#   --leftovers     l'app non c'è più: cerca solo i resti (NomeApp senza percorso)
#   --orphans       trova da solo i resti di app che non ci sono più (senza NomeApp)
#   --ignore PATH   questo file non è un resto: --orphans non lo propone più (ripetibile)
#   --unignore PATH toglie un file da quell'elenco (ripetibile)
#   --ignored       mostra l'elenco
#   --trash         sposta i dati nel Cestino invece di cancellarli (cache e log no)
#   --history       elenca le eliminazioni che si possono annullare
#   --restore ID    rimette al loro posto i file di quell'eliminazione, se sono ancora nel Cestino
#   --bundle-id ID  usa questo bundle ID invece di ricavarlo dall'app
#   --verbose, -v   output dettagliato
#   --keep-fda      non revocare a fine script l'Accesso completo al disco del terminale
#   --porcelain     output per programmi (TSV su stdout), usato dall'app Nebula Cleaner
#   --only FILE     tocca solo i percorsi elencati nel file, uno per riga, senza altre conferme
#   --trace         set -x
#   --help, -h      questo aiuto

# Niente "set -e": un singolo rm fallito (es. ~/Library/Containers protetto)
# non deve interrompere la rimozione a metà. Gli errori sono gestiti uno per uno.
set -u

DELETE=0; FORCE=0; KILL=0; FORGET=0; VERBOSE=0; KEEP_FDA=0; PORCELAIN=0; ONLY=""; SUDO_DENIED=0; LEFTOVERS=0; TRASH=0; HISTORY=0; RESTORE=""; ORPHANS=0; OWN=""; IGN_ADD=""; IGN_DEL=""; IGN_LIST=0
FDA_REVOKE=0
CAND=""; UNIQ=""; MATCHES=""; PKG_TMP=""; INST=""; CASK=""; EXTRA=""; DONE=""
APP_ARG=""; BUNDLE_ID=""
MIN_NAME_LEN=4          # sotto questa lunghezza niente ricerca per nome (troppo generica)
TAB="$(printf '\t')"
NL='
'

log(){ printf '%s\n' "$*" >&2; }
vlog(){ [ "$VERBOSE" -eq 1 ] || return 0; log "$*"; }
die(){ log "Errore: $*"; exit 1; }
usage(){ /usr/bin/sed -n '2,37p' "$0" | /usr/bin/sed 's/^# \{0,1\}//'; }

# Argomenti originali, già tra apici: servono per rilanciare lo stesso comando
quote(){ printf "'%s'" "$(printf '%s' "$1" | /usr/bin/sed "s/'/'\\\\''/g")"; }
ORIG_ARGS=""
for a in "$@"; do ORIG_ARGS="$ORIG_ARGS $(quote "$a")"; done

# --- Argomenti ---
while [ $# -gt 0 ]; do
  case "$1" in
    --delete) DELETE=1 ;;
    --force) FORCE=1 ;;
    --kill) KILL=1 ;;
    --forget-pkg) FORGET=1 ;;
    --leftovers) LEFTOVERS=1 ;;
    --trash) TRASH=1 ;;
    --history) HISTORY=1 ;;
    --orphans) ORPHANS=1 ;;
    --ignored) IGN_LIST=1 ;;
    --ignore|--unignore)
      [ $# -ge 2 ] || die "manca il valore per $1"
      case "$2" in
        *"$NL"*|*"$TAB"*) die "percorso non valido" ;;
        "$HOME"/?*|/Library/?*|/Users/Shared/?*) ;;
        *) die "serve un percorso completo dentro la tua cartella o /Library: $2" ;;
      esac
      if [ "$1" = "--ignore" ]; then IGN_ADD="$IGN_ADD${2%/}$NL"; else IGN_DEL="$IGN_DEL${2%/}$NL"; fi
      IGN_LIST=1; shift ;;
    --restore)
      [ $# -ge 2 ] || die "manca il valore per --restore (vedi --history)"
      shift; RESTORE="$1"
      case "$RESTORE" in ""|*[!0-9-]*) die "codice non valido: $RESTORE (vedi --history)" ;; esac ;;
    --keep-fda) KEEP_FDA=1 ;;
    --verbose|-v) VERBOSE=1 ;;
    --porcelain) PORCELAIN=1 ;;
    --only)
      [ $# -ge 2 ] || die "manca il valore per --only"
      shift; ONLY="$1"
      [ -f "$ONLY" ] || die "file non trovato: $ONLY" ;;
    --trace) set -x ;;
    --help|-h) usage; exit 0 ;;
    --bundle-id)
      [ $# -ge 2 ] || die "manca il valore per --bundle-id"
      shift; BUNDLE_ID="$1" ;;
    -*) die "opzione sconosciuta: $1 (vedi --help)" ;;
    *)
      [ -z "$APP_ARG" ] || die "specifica una sola app (trovati '$APP_ARG' e '$1')"
      APP_ARG="$1" ;;
  esac
  shift
done

# --porcelain: i dati vanno sul vecchio stdout (fd 4), i messaggi per persone su stderr
if [ "$PORCELAIN" -eq 1 ]; then exec 4>&1 1>&2; fi
emit(){  # campi separati da TAB
  [ "$PORCELAIN" -eq 1 ] || return 0
  # nomi riservati: in sh le variabili sono globali e sovrascriverebbero quelle di chi chiama
  _emit="$1"; shift
  for _field in "$@"; do _emit="$_emit$TAB$_field"; done
  printf '%s\n' "$_emit" >&4
}
size_of(){ kb="$(/usr/bin/du -sk "$1" 2>/dev/null | /usr/bin/awk 'NR==1{print $1}')"; printf '%s' "$(( ${kb:-0} * 1024 ))"; }

# Avanzamento: percentuale del lavoro fatto, non del tempo
LAST_PCT=-1
progress(){  # $1 percentuale, $2 cosa sta facendo
  [ "$1" -ne "$LAST_PCT" ] || return 0
  LAST_PCT="$1"; emit PROGRESS "$1" "$2"
}

# sudo: dall'app (senza terminale) la password si chiede con SUDO_ASKPASS, una volta sola
asroot(){
  [ -n "${SUDO_ASKPASS:-}" ] || { /usr/bin/sudo "$@"; return; }
  [ "$SUDO_DENIED" -eq 0 ] || return 1
  /usr/bin/sudo -A -v || { SUDO_DENIED=1; return 1; }
  /usr/bin/sudo -A "$@"
}

# --- Storico delle eliminazioni ---
# Un file per eliminazione. Prima riga: "#", nome, bundle ID, data, cartella nel Cestino. Poi:
#   F, percorso originale, percorso nel Cestino, proprietario, byte     (file o cartella)
#   L, percorso originale, destinazione                                 (collegamento)
STORE="$HOME/Library/Application Support/Nebula Cleaner/storico"
# Fino alla 2.8 l'app si chiamava Estirpa: lo storico passa alla cartella nuova, senza sovrascrivere niente
OLD="$HOME/Library/Application Support/Estirpa"
if [ -d "$OLD/storico" ] && [ ! -L "$OLD" ] && [ ! -L "$OLD/storico" ]; then
  if mkdir -p "$STORE" 2>/dev/null; then
    for f in "$OLD/storico"/*.tsv; do
      [ -f "$f" ] && [ ! -e "$STORE/$(basename "$f")" ] || continue
      mv "$f" "$STORE/" 2>/dev/null || true
    done
    rm -f "$OLD/residui.tsv" 2>/dev/null || true
    rmdir "$OLD/storico" "$OLD" 2>/dev/null || true
  fi
fi
if [ "$HISTORY" -eq 1 ]; then
  for f in "$STORE"/*.tsv; do
    [ -f "$f" ] || continue
    row="$(/usr/bin/awk -F "$TAB" 'NR==1 && $1=="#" {n=$2; d=$4} $1=="F" {c++; b+=$5} $1=="L" {c++} END {if (d) printf "%s\t%s\t%d\t%.0f", n, d, c, b}' "$f")"
    [ -n "$row" ] || continue
    if [ "$PORCELAIN" -eq 1 ]; then emit HIST "$(basename "$f" .tsv)" "$row"
    else printf '%s\t%s\n' "$(basename "$f" .tsv)" "$(printf '%s' "$row" | /usr/bin/awk -F "$TAB" '{printf "%s (%d elementi, %.0f MB)", $1, $3, $4/1000000}')"; fi
  done
  emit END
  exit 0
fi

[ "$ORPHANS" -eq 1 ] || [ "$IGN_LIST" -eq 1 ] || [ -n "$RESTORE" ] || [ -n "$APP_ARG" ] || [ -n "$BUNDLE_ID" ] || die "specifica un .app o --bundle-id <id> (vedi --help)"
[ "$(/usr/bin/uname -s)" = "Darwin" ] || die "questo script funziona solo su macOS"

# Niente sudo: con sudo $HOME diventa /var/root e i residui in ~/Library non si trovano.
# Lo script usa sudo da solo, e solo per i file in /Library.
if [ "$(/usr/bin/id -u)" -eq 0 ]; then
  die "non lanciarlo con sudo (\$HOME sarebbe ${HOME:-?}, non la tua home). Usa: ./$(basename "$0") ... — chiederà la password solo se serve."
fi

# --- File che la persona ha detto di tenere: --orphans non li propone ---
IGNORE="$HOME/Library/Application Support/Nebula Cleaner/esclusi.txt"
if [ "$IGN_LIST" -eq 1 ]; then
  if [ -n "$IGN_ADD$IGN_DEL" ]; then
    mkdir -p "$(dirname "$IGNORE")" || die "non riesco a creare la cartella di $IGNORE"
    [ -f "$IGNORE" ] || : > "$IGNORE" || die "non riesco a scrivere $IGNORE"
    # prima si scrive a parte, poi si sostituisce: un errore a metà non rovina l'elenco
    A="$IGN_ADD" D="$IGN_DEL" /usr/bin/awk '
      function put(p){ if (p!="" && !(tolower(p) in del) && !seen[tolower(p)]++) print p }
      BEGIN { n=split(ENVIRON["D"],d,"\n"); for (i=1;i<=n;i++) if (d[i]!="") del[tolower(d[i])]=1 }
      { put($0) }
      END { n=split(ENVIRON["A"],a,"\n"); for (i=1;i<=n;i++) put(a[i]) }' "$IGNORE" > "$IGNORE.$$" && mv -f "$IGNORE.$$" "$IGNORE" \
      || { rm -f "$IGNORE.$$"; die "non riesco a scrivere $IGNORE"; }
  fi
  if [ -f "$IGNORE" ]; then
    while IFS= read -r p || [ -n "$p" ]; do
      [ -n "$p" ] || continue
      if [ "$PORCELAIN" -eq 1 ]; then emit IGNORED "$p"; else printf '%s\n' "$p"; fi
    done < "$IGNORE"
  fi
  emit END
  exit 0
fi

# Bundle ID: solo caratteri ammessi, così è sicuro usarlo in glob e query
valid_bundle_id(){
  case "$1" in
    ""|*[!A-Za-z0-9.-]*|.*|*.) return 1 ;;
    *.*) return 0 ;;
    *) return 1 ;;
  esac
}
[ -z "$BUNDLE_ID" ] || valid_bundle_id "$BUNDLE_ID" || die "bundle ID non valido: $BUNDLE_ID"

# --- Accesso completo al disco (FDA) del terminale ---
# Il permesso appartiene all'app terminale che lancia lo script (Terminale, iTerm2...).
term_bundle_id(){
  tb="${__CFBundleIdentifier:-}"
  if [ -z "$tb" ]; then
    case "${TERM_PROGRAM:-}" in
      Apple_Terminal) tb="com.apple.Terminal" ;;
      iTerm.app)      tb="com.googlecode.iterm2" ;;
      ghostty)        tb="com.mitchellh.ghostty" ;;
      WarpTerminal)   tb="dev.warp.Warp-Stable" ;;
      vscode)         tb="com.microsoft.VSCode" ;;
    esac
  fi
  valid_bundle_id "$tb" || return 1
  printf '%s' "$tb"
}

term_app_name(){
  case "$(term_bundle_id 2>/dev/null)" in
    com.apple.Terminal)     echo "Terminale" ;;
    com.googlecode.iterm2)  echo "iTerm2" ;;
    com.mitchellh.ghostty)  echo "Ghostty" ;;
    dev.warp.Warp-Stable)   echo "Warp" ;;
    it.redsolo78.nebula-cleaner) echo "Nebula Cleaner" ;;
    com.microsoft.VSCode)   echo "Visual Studio Code" ;;
    *)                      echo "il tuo terminale" ;;
  esac
}

# Si legge solo con l'Accesso completo al disco
has_fda(){
  /usr/bin/head -c 1 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" >/dev/null 2>&1 && return 0
  /bin/ls "$HOME/Library/Safari" >/dev/null 2>&1 && return 0
  return 1
}

FDA_PANE="x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

# PID dell'app terminale: risale i processi padre fino a Terminale/iTerm2
term_pid(){
  case "$(term_bundle_id 2>/dev/null)" in
    com.apple.Terminal)    want="Terminal" ;;
    com.googlecode.iterm2) want="iTerm2" ;;
    *) return 1 ;;
  esac
  tp=$$
  while [ -n "$tp" ] && [ "$tp" -gt 1 ]; do
    tc="$(/bin/ps -o comm= -p "$tp" 2>/dev/null)"
    if [ "${tc##*/}" = "$want" ]; then printf '%s' "$tp"; return 0; fi
    tp="$(/bin/ps -o ppid= -p "$tp" 2>/dev/null | /usr/bin/tr -d ' ')"
  done
  return 1
}

RESUME_WAIT=600         # secondi di attesa della chiusura del terminale
PENDING="${TMPDIR:-/tmp}/uninstall_resume.$(/usr/bin/id -u)"

# Prepara il rilancio: un processo staccato aspetta che il terminale si chiuda,
# poi lo riapre con lo stesso comando. Vale solo l'ultima richiesta.
schedule_resume(){  # $1 = PID del terminale, $2 = bundle ID
  [ -x /usr/bin/perl ] || return 1
  sd="$(cd "$(dirname "$0")" 2>/dev/null && pwd)" || return 1
  [ -f "$sd/$(basename "$0")" ] || return 1
  rd="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/uninstall_resume.XXXXXX")" || return 1

  {
    printf '#!/bin/sh\n'
    printf 'cd %s || exit 1\n' "$(quote "$(pwd)")"
    printf '/bin/rm -rf %s\n' "$(quote "$rd")"
    printf 'exec /bin/sh %s%s\n' "$(quote "$sd/$(basename "$0")")" "$ORIG_ARGS"
  } > "$rd/riprendi.command" || return 1

  /bin/cat > "$rd/attendi.sh" <<'WAITER' || return 1
#!/bin/sh
# $1 PID terminale, $2 bundle ID, $3 cartella temporanea, $4 file "pending", $5 secondi
n=0
while kill -0 "$1" 2>/dev/null; do
  if [ "$n" -ge "$5" ] || [ "$(/bin/cat "$4" 2>/dev/null)" != "$3" ]; then
    /bin/rm -rf "$3"; exit 0
  fi
  sleep 1; n=$((n+1))
done
[ "$(/bin/cat "$4" 2>/dev/null)" = "$3" ] || { /bin/rm -rf "$3"; exit 0; }
/bin/rm -f "$4"
sleep 2
/usr/bin/open -b "$2" "$3/riprendi.command"
WAITER

  /bin/chmod 700 "$rd/riprendi.command" "$rd/attendi.sh" || return 1
  printf '%s' "$rd" > "$PENDING" || return 1
  # setsid: così il processo sopravvive alla chiusura del terminale
  /usr/bin/perl -e 'use POSIX (); my $k = fork; exit 1 unless defined $k; exit 0 if $k; POSIX::setsid(); exec @ARGV' \
    /bin/sh "$rd/attendi.sh" "$1" "$2" "$rd" "$PENDING" "$RESUME_WAIT" </dev/null >/dev/null 2>&1
}

require_fda(){
  has_fda && return 0
  if [ "$PORCELAIN" -eq 1 ]; then emit NOFDA; exit 3; fi
  tn="$(term_app_name)"
  tpid="$(term_pid)" || tpid=""
  if [ -n "$tpid" ]; then
    step3="3. Esci da $tn (Cmd+Q) entro 10 minuti: lo riapro io e rilancio lo stesso comando."
  else
    step3="3. Esci da $tn (Cmd+Q), riaprilo e rilancia lo script."
  fi
  msg="Per cancellare i dati delle app, $tn ha bisogno dell'Accesso completo al disco.

1. Impostazioni > Privacy e sicurezza > Accesso completo al disco
2. Attiva $tn (se non c'è, aggiungilo con +)
$step3

Alla fine lo script toglierà il permesso da solo."
  log ""
  log "STOP: $tn non ha l'Accesso completo al disco."
  log "$msg"
  btn="$(/usr/bin/osascript \
          -e 'on run argv' \
          -e 'display dialog (item 1 of argv) with title "macOS App Uninstaller" buttons {"Annulla", "Apri Impostazioni"} default button 2 cancel button 1 with icon caution' \
          -e 'return button returned of result' \
          -e 'end run' "$msg" 2>/dev/null)" || btn=""
  if [ "$btn" = "Apri Impostazioni" ]; then
    if [ -n "$tpid" ]; then
      if schedule_resume "$tpid" "$(term_bundle_id)"; then
        log ""
        log "In attesa: attiva $tn nelle Impostazioni, poi esci da $tn con Cmd+Q."
      else
        log "Rilancio automatico non riuscito: dopo aver riaperto $tn rilancia tu il comando."
      fi
    fi
    /usr/bin/open "$FDA_PANE" >/dev/null 2>&1 || true
  fi
  if [ "$btn" != "Apri Impostazioni" ]; then /bin/rm -f "$PENDING"; fi
  exit 3
}

# shellcheck disable=SC2329  # chiamata dal trap EXIT
revoke_fda(){
  [ "$FDA_REVOKE" -eq 1 ] || return 0
  FDA_REVOKE=0
  if [ "$KEEP_FDA" -eq 1 ]; then
    log ""
    log "Nota: --keep-fda, l'Accesso completo al disco resta attivo per $(term_app_name)."
    return 0
  fi
  if ! tb="$(term_bundle_id)"; then
    log ""
    log "Attenzione: non riconosco il terminale, non posso revocare l'Accesso completo al disco."
    log "  Toglilo a mano: Impostazioni > Privacy e sicurezza > Accesso completo al disco."
    return 0
  fi
  if /usr/bin/tccutil reset SystemPolicyAllFiles "$tb" >/dev/null 2>&1; then
    log ""
    log "Accesso completo al disco revocato per $(term_app_name) ($tb)."
  else
    log ""
    log "Attenzione: tccutil non è riuscito a revocare l'accesso per $tb."
    log "  Toglilo a mano: Impostazioni > Privacy e sicurezza > Accesso completo al disco."
    /usr/bin/open "$FDA_PANE" >/dev/null 2>&1 || true
  fi
}

# shellcheck disable=SC2329  # chiamata dal trap EXIT
cleanup(){
  rm -f "$CAND" "$UNIQ" "$MATCHES" "$PKG_TMP" "$INST" "$CASK" "$EXTRA" "$DONE" "$OWN" 2>/dev/null
  revoke_fda
}
trap cleanup EXIT
trap 'exit 130' INT TERM

if [ "$DELETE" -eq 1 ] || [ -n "$RESTORE" ]; then
  require_fda
  # Da qui in poi il permesso viene revocato a fine script, qualunque cosa succeda
  FDA_REVOKE=1
elif ! has_fda; then
  log "Nota: senza Accesso completo al disco il dry-run può non vedere tutto (es. l'app nel Cestino)."
fi

# C'è un terminale per chiedere conferma? (lo stdin del ciclo è il file dei candidati)
HAS_TTY=0
if (: </dev/tty) 2>/dev/null; then HAS_TTY=1; fi

ask(){
  printf '  -> %s [y/N] ' "$1" >/dev/tty
  read -r ans </dev/tty || ans=""
  case "$ans" in y|Y|s|S) return 0 ;; esac
  return 1
}

plist_get(){  # $1 = .app, $2 = chiave
  /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null
}

CAND="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_cand.XXXXXX")" || die "mktemp fallito"
UNIQ="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_uniq.XXXXXX")" || die "mktemp fallito"
MATCHES="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_match.XXXXXX")" || die "mktemp fallito"
PKG_TMP="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_pkgs.XXXXXX")" || die "mktemp fallito"
INST="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_inst.XXXXXX")" || die "mktemp fallito"
CASK="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_cask.XXXXXX")" || die "mktemp fallito"
EXTRA="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_extra.XXXXXX")" || die "mktemp fallito"
DONE="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_done.XXXXXX")" || die "mktemp fallito"
OWN="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/uninstall_own.XXXXXX")" || die "mktemp fallito"

APP_PATH=""; APP_NAME=""; APP_EXEC=""

# --- Ripristino ---
owner_of(){ /usr/bin/stat -f '%u:%g' "$1" 2>/dev/null; }
here(){ [ -e "$1" ] || [ -L "$1" ]; }
# Dove è lecito rimettere un file: gli stessi posti da cui lo script può toglierlo
may_restore(){
  case "$1" in */../*|*/..|*/./*|*//*) return 1 ;; esac
  case "$1" in
    "$HOME"/Library/Keychains/*|/Library/Keychains/*|"$HOME"/.ssh*|"$HOME"/.zsh*|"$HOME"/.bash*|"$HOME"/.profile|"$HOME"/.zprofile) return 1 ;;
    "$HOME"/?*|/Library/?*|/Applications/?*|/var/folders/?*|/Users/Shared/?*|/opt/homebrew/Caskroom/?*|/usr/local/Caskroom/?*) return 0 ;;
  esac
  return 1
}
restore_one(){  # $1 originale, $2 nel Cestino, $3 proprietario
  case "$2" in "$HOME"/.Trash/?*) ;; *) return 1 ;; esac
  case "$2" in */../*|*/..) return 1 ;; esac
  may_restore "$1" || return 1
  # Un file che era di root deve esserlo ancora: altrimenti qualcuno l'ha sostituito nel Cestino
  case "$3" in 0:*) case "$(owner_of "$2")" in 0:*) ;; *) log "Proprietario cambiato, non lo ripristino: $2"; return 1 ;; esac ;; esac
  up="$(dirname "$1")"
  if [ ! -d "$up" ]; then /bin/mkdir -p "$up" 2>/dev/null || asroot /bin/mkdir -p "$up" || return 1; fi
  /bin/mv "$2" "$1" 2>/dev/null || asroot /bin/mv "$2" "$1" || return 1
  here "$1"
}
if [ -n "$RESTORE" ]; then
  LOGF="$STORE/$RESTORE.tsv"
  [ -f "$LOGF" ] || die "eliminazione non trovata: $RESTORE"
  APP_NAME="$(/usr/bin/awk -F "$TAB" 'NR==1{print $2}' "$LOGF")"
  BIN="$(/usr/bin/awk -F "$TAB" 'NR==1{print $5}' "$LOGF")"
  printf 'Ripristino %s\n' "$APP_NAME"
  /usr/bin/head -n 1 "$LOGF" > "$MATCHES"       # righe che restano da ripristinare
  BAD=0
  exec 3< "$LOGF"
  while IFS="$TAB" read -r kind orig dest own size <&3; do
    case "$kind" in
      F)
        if ! here "$dest"; then emit MISSING "$orig"; printf '[NON PIÙ NEL CESTINO] %s\n' "$orig"; continue; fi
        if here "$orig"; then
          emit EXISTS "$orig"; printf '[GIÀ PRESENTE] %s\n' "$orig"
        elif restore_one "$orig" "$dest" "$own"; then
          emit RESTORED "$orig"; printf '[RIPRISTINATO] %s\n' "$orig"
          case "$orig" in
            "$HOME"/Library/LaunchAgents/*.plist|/Library/LaunchAgents/*.plist) /bin/launchctl bootstrap "gui/$(/usr/bin/id -u)" "$orig" >/dev/null 2>&1 || true ;;
            /Library/LaunchDaemons/*.plist) asroot /bin/launchctl bootstrap system "$orig" >/dev/null 2>&1 || true ;;
          esac
          continue
        else
          emit FAILED "$orig"; printf '[ERRORE] %s\n' "$orig"; BAD=1
        fi
        printf '%s\t%s\t%s\t%s\t%s\n' "$kind" "$orig" "$dest" "$own" "$size" >> "$MATCHES" ;;
      L)
        case "$orig" in
          /usr/local/bin/*/*|/opt/homebrew/bin/*/*|*/../*) continue ;;
          /usr/local/bin/?*|/opt/homebrew/bin/?*|"$HOME"/bin/?*|"$HOME"/.local/bin/?*) ;;
          *) continue ;;
        esac
        if here "$orig"; then emit EXISTS "$orig"
        elif /bin/ln -s "$dest" "$orig" 2>/dev/null || asroot /bin/ln -s "$dest" "$orig"; then emit RESTORED "$orig"; printf '[RIPRISTINATO] %s\n' "$orig"
        else emit FAILED "$orig"; BAD=1; printf '%s\t%s\t%s\n' "$kind" "$orig" "$dest" >> "$MATCHES"; fi ;;
    esac
  done
  exec 3<&-
  # Le preferenze sono in memoria: senza questo l'app vedrebbe quelle vuote
  /usr/bin/killall -u "$(/usr/bin/id -un)" cfprefsd >/dev/null 2>&1 || true
  if [ "$(/usr/bin/wc -l < "$MATCHES" | /usr/bin/tr -d ' ')" -gt 1 ]; then /bin/cat "$MATCHES" > "$LOGF"; else /bin/rm -f "$LOGF"; fi
  case "$BIN" in
    */../*) ;;
    "$HOME/.Trash/Dati di "?*) [ -d "$BIN" ] && /usr/bin/find "$BIN" -depth -type d -exec /bin/rmdir {} \; >/dev/null 2>&1 ;;
  esac
  emit END
  [ "$BAD" -eq 0 ] || exit 2
  exit 0
fi

# --- Trova .app (se ci sono più corrispondenze NON sceglie a caso) ---
pick_single(){  # legge $MATCHES; 0 = un solo risultato in APP_PATH
  n="$(/usr/bin/awk 'NF' "$MATCHES" | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
  [ "$n" -eq 0 ] && return 1
  if [ "$n" -gt 1 ]; then
    log "Più app corrispondono a '$APP_ARG':"
    /usr/bin/awk 'NF{print "  " $0}' "$MATCHES" >&2
    die "indica il percorso esatto del .app o usa --bundle-id"
  fi
  APP_PATH="$(/usr/bin/awk 'NF' "$MATCHES")"
  return 0
}

find_app_path(){
  NAME_NO_EXT="${APP_ARG%.app}"
  NAME_NO_EXT="${NAME_NO_EXT%/}"

  # Percorso esplicito
  case "$APP_ARG" in
    */*|*.app)
      if [ -d "$APP_ARG" ]; then
        APP_PATH="$(cd "$(dirname "$APP_ARG")" && pwd)/$(basename "$APP_ARG")"
        return 0
      fi ;;
  esac

  # Nome esatto
  for base in "/Applications" "/Applications/Utilities" "$HOME/Applications"; do
    [ -d "$base/${NAME_NO_EXT}.app" ] && { APP_PATH="$base/${NAME_NO_EXT}.app"; return 0; }
  done

  # Varianti (es. "CodeRunner 4.app"), senza entrare dentro altri bundle
  : > "$MATCHES"
  for base in "/Applications" "$HOME/Applications"; do
    [ -d "$base" ] || continue
    /usr/bin/find "$base" -maxdepth 2 -type d -iname "${NAME_NO_EXT}*.app" -prune -print 2>/dev/null >> "$MATCHES"
  done
  pick_single && return 0

  # Spotlight: il nome del bundle deve iniziare con il nome cercato
  /usr/bin/mdfind 'kMDItemContentTypeTree == "com.apple.application-bundle"' 2>/dev/null \
    | /usr/bin/awk -v n="$NAME_NO_EXT" '
        { p=$0; b=p; sub(/.*\//, "", b) }
        tolower(substr(b, 1, length(n))) == tolower(n) && b ~ /\.app$/ && p !~ /\.app\// { print p }
      ' > "$MATCHES"
  pick_single && return 0

  # Cestino: l'app potrebbe esserci già finita (anche rinominata, es. "App 10.23.45.app").
  # Senza "Accesso completo al disco" il Terminale non può leggere ~/.Trash: errori ignorati.
  : > "$MATCHES"
  if [ -d "$HOME/.Trash" ]; then
    /usr/bin/find "$HOME/.Trash" -mindepth 1 -maxdepth 1 -type d -iname "${NAME_NO_EXT}*.app" -print 2>/dev/null >> "$MATCHES"
  fi
  pick_single && return 0

  return 1
}

IN_TRASH=0
if [ "$ORPHANS" -eq 1 ]; then
  APP_ARG=""; BUNDLE_ID=""; APP_NAME="Resti di app eliminate"
elif [ "$LEFTOVERS" -eq 1 ]; then
  APP_ARG="$(basename "$APP_ARG")"
elif [ -n "$APP_ARG" ]; then
  find_app_path || log "Attenzione: nessun .app trovato per '$APP_ARG' (cerco comunque i residui)."
fi
case "$APP_PATH" in
  "$HOME"/.Trash/*) IN_TRASH=1 ;;
esac

if [ -n "$APP_PATH" ]; then
  case "$APP_PATH" in
    *.app) ;;
    *) die "non è un bundle .app: $APP_PATH" ;;
  esac
  case "$APP_PATH" in
    /System/*) die "app di sistema: $APP_PATH — non la tocco." ;;
  esac
  APP_NAME="$(basename "$APP_PATH" .app)"
  if [ "$IN_TRASH" -eq 1 ]; then
    # Nel Cestino il nome può avere un suffisso: usa quello del bundle o quello passato
    APP_NAME="$(plist_get "$APP_PATH" CFBundleName || true)"
    [ -n "$APP_NAME" ] || APP_NAME="$(basename "${APP_ARG%.app}")"
    log "L'app è già nel Cestino ($APP_PATH): la uso solo per ricavare il bundle ID."
  fi
  APP_EXEC="$(plist_get "$APP_PATH" CFBundleExecutable || true)"
elif [ -n "$APP_ARG" ]; then
  APP_NAME="$(basename "${APP_ARG%.app}")"
fi

low(){ printf '%s' "$1" | /usr/bin/tr '[:upper:]' '[:lower:]'; }
USER_LIB="$HOME/Library"; SYS_LIB="/Library"
# Cartelle che macOS usa per sé: mai toccate intere, qualunque cosa dica l'archivio
std_library(){
  case "$1" in
    "Application Scripts"|"Application Support"|Accessibility|Accounts|Assistants|Audio|Autosave*|Biome|Caches|Calendars|CallServices|CloudStorage|ColorPickers|ColorSync|Colors|\
    Components|Compositions|Contacts|ContainerManager|Containers|Contextual*|Cookies|CoreData|CoreFollowUp|CoreMediaIO|"Daemon Containers"|DES|Developer|Documentation|DoNotDisturb|DriverExtensions|DuetExpertCenter|\
    Extensions|Family|Favorites|Filesystems|FileProvider|Finance|FontCollections|Fonts|Frameworks|FrontBoard|GameKit|Graphics|"Group Containers"|HomeKit|HTTPStorages|IdentityServices|Image*|"Input Methods"|IntelligencePlatform|\
    Intents|"Internet Plug-Ins"|Keyboard*|Keychains|LanguageModeling|LaunchAgents|LaunchDaemons|LockdownMode|Logs|Mail|Messages|Metadata|"Mobile Documents"|"Modem Scripts"|News|OSAnalytics|Passes|Perl|PersonalizationPortrait|\
    Photos|PPM|PreferencePanes|Preferences|Printers|PrivilegedHelperTools|Python|QuickLook|QuickTime|Reminders|ResponseKit|Ruby|Safari|SafariSafeBrowsing|SafariSandboxBroker|"Saved Application State"|"Screen Savers"|ScreenRecordings|\
    ScriptingAdditions|Scripts|Security|Services|Sharing|Shortcuts|Sounds|Speech|Spelling|Spotlight|StagedExtensions|StartupItems|StatusKit|Stickers|Stocks|Suggestions|SyncedPreferences|SystemExtensions|SystemMigration|SystemProfiler|Translation|Trial|\
    UnifiedAssetFramework|"User Pictures"|"User Template"|Updates|Video|Weather|WebKit|WebServer|Widgets|Apple|com.apple.*) return 0 ;;
  esac
  return 1
}
add_path(){ { [ -e "$2" ] || [ -L "$2" ]; } || return 0; printf '%s\t%s\n' "$1" "$2" >> "$CAND"; }
DB="$(dirname "$0")/residui.tsv"
# Nebula Cleaner può averne scaricato uno più recente: vale quello con la data maggiore
db_date(){ /usr/bin/head -n 3 "$1" 2>/dev/null | /usr/bin/sed -n 's/^# Aggiornato: \([0-9][0-9-]*\)$/\1/p'; }
DB_NEW="$HOME/Library/Application Support/Nebula Cleaner/residui.tsv"
if [ -f "$DB_NEW" ]; then
  D1="$(db_date "$DB")"; D2="$(db_date "$DB_NEW")"
  if [ -n "$D2" ] && [ "$D1" != "$D2" ] && [ "$(printf '%s\n%s\n' "$D1" "$D2" | /usr/bin/sort | /usr/bin/tail -n 1)" = "$D2" ]; then DB="$DB_NEW"; fi
fi
PROC=""; PKG_OWN=""; NAME_LEN=${#APP_NAME}

# --- Resti orfani: dati di app che non ci sono più ---
program_of(){  # programma avviato da un plist di launchd
  /usr/libexec/PlistBuddy -c 'Print :Program' "$1" 2>/dev/null || /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$1" 2>/dev/null
}
# Legge in un colpo solo i dati di tutte le app. Stampa "OK<TAB>n" con il numero di file esaminati.
read_plists(){
  /usr/bin/osascript -l JavaScript -e '
    ObjC.import("Foundation");
    function run(argv) {
      var text = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(argv[0], 4, null));
      var out = [], n = 0;
      text.split("\n").forEach(function (line) {
        if (!line) return;
        n++;
        var main = line.charAt(0) === "A", d = $.NSDictionary.dictionaryWithContentsOfFile(line.slice(2));
        if (d.isNil()) return;
        function get(k) { var v = d.objectForKey(k); return v.isNil() ? "" : String(ObjC.unwrap(v)).replace(/[\t\r\n]/g, " "); }
        var id = get("CFBundleIdentifier"); if (id) out.push("I\t" + id);
        if (!main) return;
        ["CFBundleName", "CFBundleDisplayName"].forEach(function (k) { var v = get(k); if (v) out.push("N\t" + v); });
        var t = d.objectForKey("SMPrivilegedExecutables");
        if (!t.isNil()) ObjC.deepUnwrap(t.allKeys).forEach(function (k) { out.push("I\t" + k); });
      });
      out.push("OK\t" + n);
      return out.join("\n");
    }' "$1" 2>/dev/null
}

find_orphans(){
  [ -f "$DB" ] || die "manca residui.tsv accanto allo script: senza archivio non cerco i resti orfani"
  progress 1 "Cerco le app che hai"
  # 1) Tutte le app presenti sul Mac, ovunque siano, con i loro componenti.
  #    Scrivania e Download solo con il permesso: altrimenti macOS ferma tutto per chiederlo.
  set -- /Applications "$HOME/Applications" /Library "$HOME/Library/Application Support" /opt/homebrew/Caskroom /usr/local/Caskroom
  if has_fda; then set -- "$@" "$HOME/Downloads" "$HOME/Desktop"; fi
  {
    /usr/bin/mdfind 'kMDItemContentTypeTree == "com.apple.application-bundle"' 2>/dev/null
    /usr/bin/find "$@" -maxdepth 5 -type d -name '*.app' -prune -print 2>/dev/null
  } | /usr/bin/awk -v t="$HOME/.Trash/" 'index($0,t)!=1 && !/\/\.Trashes\// && !/^\/System\// && !/\.app\// && !s[$0]++' > "$MATCHES"
  [ -s "$MATCHES" ] || die "non riesco a leggere l'elenco delle app installate: meglio non indovinare"
  total="$(/usr/bin/wc -l < "$MATCHES" | /usr/bin/tr -d ' ')"; n=0
  : > "$CASK"
  while IFS= read -r a; do
    n=$((n+1)); progress $((2 + 18 * n / total)) "Leggo le app che hai"
    printf 'N\t%s\n' "$(basename "$a" .app)" >> "$INST"
    printf 'A\t%s\n' "$a/Contents/Info.plist" >> "$CASK"
    /usr/bin/find "$a/Contents" -maxdepth 6 -type d \( -name '*.app' -o -name '*.appex' -o -name '*.xpc' -o -name '*.systemextension' -o -name '*.bundle' \) 2>/dev/null \
      | /usr/bin/head -n 80 | /usr/bin/awk '{print "C\t" $0 "/Contents/Info.plist"}' >> "$CASK"
  done < "$MATCHES"
  progress 21 "Leggo le app che hai"
  total="$(/usr/bin/wc -l < "$CASK" | /usr/bin/tr -d ' ')"
  read_plists "$CASK" > "$PKG_TMP"
  if [ "$(/usr/bin/tail -n 1 "$PKG_TMP")" = "OK${TAB}$total" ]; then
    /usr/bin/awk -F "$TAB" '$1!="OK"' "$PKG_TMP" >> "$INST"
  else
    # Un elenco a metà farebbe sembrare orfane app che ci sono: rileggo tutto uno per uno
    vlog "lettura rapida non riuscita, passo a quella lenta"
    n=0
    while IFS="$TAB" read -r kind f; do
      n=$((n+1)); progress $((21 + 24 * n / total)) "Leggo le app che hai"
      v="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$f" 2>/dev/null)" && printf 'I\t%s\n' "$v" >> "$INST"
      [ "$kind" = "A" ] || continue
      for k in CFBundleName CFBundleDisplayName; do v="$(/usr/libexec/PlistBuddy -c "Print :$k" "$f" 2>/dev/null)" && printf 'N\t%s\n' "$v" >> "$INST"; done
      /usr/libexec/PlistBuddy -c 'Print :SMPrivilegedExecutables' "$f" 2>/dev/null | /usr/bin/sed -n 's/^    \([A-Za-z0-9.-]*\) = .*/I	\1/p' >> "$INST"
    done < "$CASK"
  fi
  : > "$PKG_TMP"
  # Quasi ogni app ha un bundle ID: se ne mancano tante la lettura è andata male
  apps="$(/usr/bin/grep -c '^A' "$CASK")"; ids="$(/usr/bin/awk -F "$TAB" '$1=="I" && !s[$2]++ {n++} END {print n+0}' "$INST")"
  [ $((ids * 10)) -ge $((apps * 6)) ] || die "ho letto solo $ids app su $apps: mi fermo per non scambiare per resti i dati di app che hai"
  progress 45 "Confronto con l'archivio"

  # 2) Archivio: percorsi di app assenti, che nessuna app presente usa
  /usr/bin/awk -F "$TAB" '
    function norm(x){ x=tolower(x); gsub(/[^a-z0-9]/, "", x); return x }
    function vendor(x,  c,n){ x=tolower(x); n=split(x,c,"."); if (n<2) return x; if (c[2]=="github"||c[2]=="gitlab"||c[2]=="googlecode") return c[1] "." c[2] "." c[3]; return c[1] "." c[2] }
    function wide(p,  c,n,i,x){  # troppo generico: il jolly prenderebbe i file di altre app
        n=split(p,c,"/")
        for (i=1;i<=n;i++) if (index(c[i],"*")) {
          x=tolower(c[i]); gsub(/\*/, " ", x); gsub(/[^a-z0-9]+/, " ", x); x=" " x " "
          gsub(/ (com|org|net|io|app|plist|savedstate|binarycookies|log|logs|sfl|sfl2|sfl3|ips|crash|diag|helper|agent|db|txt) /, "  ", x)
          gsub(/ (com|org|net|io|app|plist|savedstate|binarycookies|log|logs|sfl|sfl2|sfl3|ips|crash|diag|helper|agent|db|txt) /, "  ", x)
          gsub(/ /, "", x); if (length(x)<3) return 1
        }
        return 0
      }
    NR==FNR { if ($1=="N") name[norm($2)]=1; else { id[tolower($2)]=1; ven[vendor($2)]=1 } next }
    /^#/ { next }
    { t=$2; apps[t]=apps[t] SUBSEP $1; if (!(t in first)) first[t]=$1; if (norm($1) in name) here[t]=1
      if ($3=="ID") { nid[t]++; one[t]=tolower($4); if (vendor($4) in ven) vs[t]=1 }
      else if (!wide($4)) { n++; tok[n]=t; pat[n]=$4 } }
    END {
      for (t in first) if (nid[t]==1 && (one[t] in id)) here[t]=1
      for (i=1;i<=n;i++) if (tok[i] in here) used[tolower(pat[i])]=1
      for (i=1;i<=n;i++) {
        k=tolower(pat[i]); if ((k in used) || (k in out)) { if (!(k in used) && tok[i] !~ /@/ && out[k] ~ /@/) { out[k]=tok[i] } continue }
        out[k]=tok[i]; ord[++m]=k; p[k]=pat[i]
      }
      for (i=1;i<=m;i++) { k=ord[i]; t=out[k]; print p[k] "\t" first[t] "\t" ((t in vs)?1:0) }
    }' "$INST" "$DB" > "$CASK"
  ( while IFS="$TAB" read -r p o v; do
      # shellcheck disable=SC2088
      case "$p" in "~/Library/"*|"~/."*) p="$HOME/${p#??}" ;; /Library/*|/Users/Shared/*) ;; *) continue ;; esac
      case "$p" in
        *"*"*) IFS=''; for f in $p; do [ -e "$f" ] && printf '%s\t%s\t%s\n' "$f" "$o" "$v"; done; unset IFS ;;
        *) [ -e "$p" ] && printf '%s\t%s\t%s\n' "$p" "$o" "$v" ;;
      esac
    done < "$CASK" ) > "$MATCHES"

  progress 52 "Esamino le cartelle di sistema"
  # 3) Tutto ciò che ha per nome un bundle ID
  for L in "$USER_LIB" "$SYS_LIB"; do
    for d in "Application Support" Caches Containers "Group Containers" HTTPStorages "Saved Application State" WebKit Preferences Preferences/ByHost \
             "Application Scripts" LaunchAgents LaunchDaemons PrivilegedHelperTools Logs Cookies; do
      [ -d "$L/$d" ] || continue
      /usr/bin/find "$L/$d" -mindepth 1 -maxdepth 1 -name '*.*.*' 2>/dev/null
    done
  done | /usr/bin/awk '{print $0 "\t\t"}' >> "$MATCHES"

  /usr/bin/awk -F "$TAB" -v home="$HOME" '
    function norm(x){ x=tolower(x); gsub(/[^a-z0-9]/, "", x); return x }
    function vendor(x,  c,n){ x=tolower(x); n=split(x,c,"."); if (n<2) return x; if (c[2]=="github"||c[2]=="gitlab"||c[2]=="googlecode") return c[1] "." c[2] "." c[3]; return c[1] "." c[2] }
    # da un nome di file al bundle ID che contiene, oppure ""
    function ident(b){
      sub(/\.(plist|savedState|binarycookies|log|sfl[0-9]*)$/, "", b); sub(/\.plist\..*$/, "", b)
      sub(/\.[0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+-[0-9A-Fa-f]+$/, "", b)
      if (match(b, /^[A-Z0-9]+\./) && RLENGTH==11) b=substr(b,12)
      sub(/^group\./, "", b)
      if (b !~ /^[A-Za-z][A-Za-z]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9._ -]+$/) return ""
      return tolower(b)
    }
    function related(x,  p,q){  # la stessa app, un suo componente o chi la contiene
      if (x in id) return 1
      p=x; while (match(p, /\.[^.]*$/)) { p=substr(p,1,RSTART-1); if (p !~ /\./) break; if ((p in id) && split(p,q,".")>=3) return 1 }
      for (p in id) if (index(p, x ".")==1) return 1
      return 0
    }
    FNR==1 { file++ }
    file==1 { if ($1=="N") name[norm($2)]=1; else { id[tolower($2)]=1; ven[vendor($2)]=1 } next }
    file==2 {  # più app citano lo stesso ID: vale quella che ci si riconosce nel nome
      if ($3=="ID" && $2 !~ /@/) { z=tolower($4); fit=index(norm(z), norm($1))>0; if (!(z in dbn) || (fit && !good[z])) { dbn[z]=$1; good[z]=fit } }
      next }
    {
      path=$1; owner=$2; k=tolower(path); if (k in seen) next
      n=split(path,c,"/"); x=ident(c[n])
      if (x ~ /^(com\.apple|it\.redsolo78|org\.cups|org\.sparkle-project|org\.swift|org\.llvm|org\.python|org\.openbsd|com\.openssh|homebrew\.mxcl|com\.crashlytics|com\.plausiblelabs|com\.firebase|com\.google\.firebase|com\.microsoft\.appcenter|com\.bugsnag|com\.segment|io\.sentry|net\.hockeyapp|org\.cocoapods|com\.github\.squirrel|systemgroup)(\.|$)/) next
      if (k ~ /\/com\.apple\./ && k !~ /sharedfilelist/) next
      if (owner=="" && x=="") next
      if (x!="" && related(x)) next
      # il nome di una cartella coincide con un'"'"'app presente
      base=c[n]; sub(/\.(plist|log)$/, "", base); if (norm(base) in name) next
      seen[k]=1
      doubt = ($3=="1") || (x!="" && (vendor(x) in ven))
      if (owner!="") {
        a=norm(owner); b=""; for (i=3;i<=n;i++) b=b norm(c[i]); own=(length(a)>=4 && index(b, a))
        if (own) doubt = 0
        # cartelle nascoste e condivise: spesso sono di strumenti da Terminale
        if (index(path, home "/.")==1 || path ~ /^\/Users\/Shared\//) doubt=1
        if (x!="" && !index(b, a)) owner=x   # il file non nomina quell'"'"'app: meglio mostrare la sua firma
      } else if ((x in dbn) && good[x]) owner=dbn[x]
      else {
        p=x; while (match(p, /\.[^.]*$/)) { p=substr(p,1,RSTART-1); if ((p in dbn) && good[p]) { owner=dbn[p]; break } }
        if (owner=="") { owner=x; if (path !~ /\/(Containers|Saved Application State|Application Scripts)\//) doubt=1 }
      }
      print (doubt?"NAME":"BID") "\t" path "\t" owner
    }' "$INST" "$DB" "$MATCHES" > "$OWN"

  # 4) Avvii automatici: se il programma esiste ancora, qualcuno lo usa
  while IFS="$TAB" read -r t p o; do
    case "$p" in
      */LaunchAgents/*.plist|*/LaunchDaemons/*.plist)
        g="$(program_of "$p")"
        case "$g" in /*) if [ -e "$g" ]; then t=NAME; else t=BID; fi ;; *) t=NAME ;; esac ;;
      "$SYS_LIB"/PrivilegedHelperTools/*) t=NAME ;;
    esac
    printf '%s\n' "$p" >> "$EXTRA"
    printf '%s\t%s\n' "$t" "$p" >> "$CAND"
    emit OWNER "$p" "$o"
  done < "$OWN"
}

if [ "$ORPHANS" -eq 1 ]; then
  find_orphans
else
# --- Bundle ID (Info.plist > Spotlight; niente AppleScript che può lanciare l'app) ---
if [ -z "$BUNDLE_ID" ] && [ -n "$APP_PATH" ]; then
  BUNDLE_ID="$(plist_get "$APP_PATH" CFBundleIdentifier || true)"
  if [ -z "$BUNDLE_ID" ]; then
    BUNDLE_ID="$(/usr/bin/mdls -name kMDItemCFBundleIdentifier -raw "$APP_PATH" 2>/dev/null || true)"
    [ "$BUNDLE_ID" = "(null)" ] && BUNDLE_ID=""
  fi
  if [ -n "$BUNDLE_ID" ] && ! valid_bundle_id "$BUNDLE_ID"; then
    log "Attenzione: bundle ID strano ($BUNDLE_ID), lo ignoro."
    BUNDLE_ID=""
  fi
fi

case "$BUNDLE_ID" in
  com.apple.*)
    # App Apple installate in /Applications (Pages, Keynote...) si possono togliere,
    # ma i loro residui in ~/Library sono spesso condivisi: avviso.
    log "Attenzione: app Apple ($BUNDLE_ID). Controlla bene la lista prima di cancellare." ;;
esac

[ -n "$APP_PATH" ] || [ -n "$BUNDLE_ID" ] || [ -n "$APP_NAME" ] || die "niente da cercare"

# --- Archivio dei residui (residui.tsv: app, ricetta, tipo, valore) ---
BNAME=""; DNAME=""
if [ -n "$APP_PATH" ]; then
  BNAME="$(plist_get "$APP_PATH" CFBundleName || true)"
  DNAME="$(plist_get "$APP_PATH" CFBundleDisplayName || true)"
fi
CASK_OK=0
if [ -f "$DB" ]; then
  # Se il bundle ID compare nella ricetta è di sicuro la stessa app; altrimenti è solo un omonimo.
  N1="$(low "$APP_NAME")" N2="$(low "$BNAME")" N3="$(low "$DNAME")" BL="$(low "$BUNDLE_ID")" /usr/bin/awk -F "$TAB" '
    BEGIN { a=ENVIRON["N1"]; b=ENVIRON["N2"]; c=ENVIRON["N3"]; id=ENVIRON["BL"] }
    /^#/ { next }
    $1 != "" && (tolower($1)==a || tolower($1)==b || tolower($1)==c) {
      n++; tok[n]=$2; typ[n]=$3; val[n]=$4
      if (id != "" && index(tolower($4), id)) ok[$2]=1
      if ($2 !~ /@/) stable=1
    }
    END {
      for (t in ok) any=1
      print (any || id == "") ? "OK" : "NO"
      for (i=1; i<=n; i++) {
        if (any && !(tok[i] in ok)) continue
        if (!any && stable && tok[i] ~ /@/) continue
        print tok[i] "\t" typ[i] "\t" val[i]
      }
    }' "$DB" > "$CASK"
  [ "$(/usr/bin/head -n 1 "$CASK")" = "OK" ] && CASK_OK=1
  # App già cancellata: il bundle ID lo ricavo dall'archivio, se è uno solo
  if [ -z "$BUNDLE_ID" ]; then
    ids="$(/usr/bin/awk -F "$TAB" '$2=="ID" && !seen[$3]++ {print $3}' "$CASK")"
    if [ -n "$ids" ] && [ "$(printf '%s\n' "$ids" | /usr/bin/wc -l | /usr/bin/tr -d ' ')" -eq 1 ] && valid_bundle_id "$ids"; then BUNDLE_ID="$ids"; fi
  fi
else
  log "Nota: manca residui.tsv accanto allo script, la ricerca è meno completa."
fi

# --- App installate: servono a capire quali file sono condivisi ---
for a in /Applications/*.app /Applications/*/*.app "$HOME"/Applications/*.app; do
  [ -d "$a" ] || continue
  id="$(plist_get "$a" CFBundleIdentifier || true)"
  [ -n "$id" ] && printf '%s\t%s\n' "$id" "$a"
done > "$INST"
if [ "$LEFTOVERS" -eq 1 ] && [ -n "$BUNDLE_ID" ]; then
  still="$(B="$(low "$BUNDLE_ID")" /usr/bin/awk -F "$TAB" 'tolower($1)==ENVIRON["B"]{print $2; exit}' "$INST")"
  [ -z "$still" ] || die "l'app è ancora installata: $still. Selezionala direttamente."
fi
# Produttore = prime due parti del bundle ID (tre per com.github.utente e simili)
VENDOR=""; VENDOR_SHARED=0
if [ -n "$BUNDLE_ID" ]; then
  case "$BUNDLE_ID" in
    com.github.*|io.github.*|com.gitlab.*|io.gitlab.*|com.googlecode.*) VENDOR="$(printf '%s' "$BUNDLE_ID" | /usr/bin/cut -d. -f1-3)" ;;
    *) VENDOR="$(printf '%s' "$BUNDLE_ID" | /usr/bin/cut -d. -f1-2)" ;;
  esac
  if V="$(low "$VENDOR")." B="$(low "$BUNDLE_ID")" /usr/bin/awk -F "$TAB" '
      index(tolower($1), ENVIRON["V"])==1 && tolower($1)!=ENVIRON["B"] {f=1} END{exit !f}' "$INST"; then VENDOR_SHARED=1; fi
  case "$BUNDLE_ID" in com.apple.*) VENDOR_SHARED=1 ;; esac
fi

if [ -z "$BUNDLE_ID" ]; then
  log "Attenzione: bundle ID sconosciuto, cerco solo per nome (risultati parziali)."
  log "  Se l'app è già stata cancellata, rilancia con --bundle-id <id>, ad esempio:"
  log "    ls ~/Library/Containers | grep -i '${APP_NAME:-nome}'"
fi

emit META "$APP_NAME" "$BUNDLE_ID" "$APP_PATH"

# --- App in esecuzione? ---
PROC="${APP_EXEC:-$APP_NAME}"
if [ -n "$PROC" ] && /usr/bin/pgrep -x "$PROC" >/dev/null 2>&1; then
  if [ "$KILL" -eq 1 ]; then
    vlog "[KILL] Chiudo $PROC"
    if [ -n "$BUNDLE_ID" ]; then
      /usr/bin/osascript -e 'on run argv' -e 'tell application id (item 1 of argv) to quit' -e 'end run' "$BUNDLE_ID" >/dev/null 2>&1 || true
    fi
    i=0
    while [ $i -lt 5 ] && /usr/bin/pgrep -x "$PROC" >/dev/null 2>&1; do sleep 1; i=$((i+1)); done
    /usr/bin/pkill -x "$PROC" >/dev/null 2>&1 || true
  else
    emit RUNNING "$PROC"
    log "Attenzione: '$PROC' è in esecuzione. Chiudila o usa --kill."
  fi
fi

# --- Candidati: "TAG<TAB>PATH" ---
#   APP  = il bundle stesso
#   BID  = residuo che corrisponde al bundle ID (affidabile)
#   COPY = altra copia dell'app trovata da Spotlight   -> chiede sempre conferma
#   NAME = trovato solo per nome, o forse condiviso      -> chiede sempre conferma

# -mindepth 1: mai restituire la cartella base stessa (es. "Application Support")
find_in(){  # $1 tag, $2 base, $3... pattern
  tag="$1"; base="$2"; shift 2
  [ -d "$base" ] || return 0
  for pat in "$@"; do
    /usr/bin/find "$base" -mindepth 1 -maxdepth 1 -name "$pat" -exec printf '%s\t%s\n' "$tag" {} \; 2>/dev/null >> "$CAND"
  done
}

# Nomi con cui l'app può chiamare le sue cartelle; quelli generici non dicono niente
good_name(){
  [ "${#1}" -ge "$MIN_NAME_LEN" ] || return 1
  case "$(low "$1")" in
    electron|applet|launcher|java|javaapplicationstub|javaapplauncher|universaljavaapplicationstub|main|helper|update|updater|autoupdate|stub|player|\
    google|microsoft|adobe|apple|mozilla|jetbrains|preferences|caches|logs|data|common|shared|support|crashreporter|music|photos|messages|mail|notes|calendar|safari|finder|dock|fonts) return 1 ;;
  esac
  case "$1" in */*) return 1 ;; esac
  return 0
}
esc(){ printf '%s' "$1" | /usr/bin/sed 's/[][*?\\]/\\&/g'; }
find_ci(){  # come find_in, ma senza badare a maiuscole e minuscole
  tag="$1"; base="$2"; shift 2
  [ -d "$base" ] || return 0
  for pat in "$@"; do
    /usr/bin/find "$base" -mindepth 1 -maxdepth 1 -iname "$pat" -exec printf '%s\t%s\n' "$tag" {} \; 2>/dev/null >> "$CAND"
  done
}
# BID se il percorso nomina proprio questa app, o se nessun'altra app installata è dello stesso produttore
tag_for(){
  case "$1" in
    "$HOME"/Library/*|"$HOME"/.*|/Library/*|/opt/*|/var/folders/*) ;;
    *) echo NAME; return ;;   # Documenti, cartelle condivise...: decide sempre la persona
  esac
  if P="${1#"$HOME"}" B="$(low "$BUNDLE_ID")" A="$APP_NAME" C="$BNAME" E="$APP_EXEC" /usr/bin/awk '
    function n(x){ x=tolower(x); gsub(/[^a-z0-9]/, "", x); return x }
    BEGIN {
      if (ENVIRON["B"]!="" && index(tolower(ENVIRON["P"]), ENVIRON["B"])) exit 0
      k=split(ENVIRON["P"], c, "/")
      m[1]=n(ENVIRON["A"]); m[2]=n(ENVIRON["C"]); m[3]=n(ENVIRON["E"])
      for (i=1;i<=k;i++) for (j=1;j<=3;j++) if (length(m[j])>=4 && index(n(c[i]), m[j])) exit 0
      exit 1
    }'; then echo BID; return; fi
  if [ "$CASK_OK" -eq 1 ] && [ "$VENDOR_SHARED" -eq 0 ]; then echo BID; else echo NAME; fi
}
smart(){ { [ -e "$1" ] || [ -L "$1" ]; } || return 0; printf '%s\t%s\n' "$(tag_for "$1")" "$1" >> "$CAND"; }

# 1) .app
[ -n "$APP_PATH" ] && [ "$IN_TRASH" -eq 0 ] && add_path APP "$APP_PATH"

if [ -n "$BUNDLE_ID" ]; then
  B="$BUNDLE_ID"

  # 2) Altre copie dell'app con lo stesso bundle ID, solo nelle cartelle note
  /usr/bin/mdfind "kMDItemCFBundleIdentifier == '$B'" 2>/dev/null | while IFS= read -r p; do
    [ -n "$p" ] || continue
    [ "$p" = "$APP_PATH" ] && continue
    case "$p" in "$HOME"/.Trash/*) continue ;; esac
    [ -n "$APP_PATH" ] && case "$p" in "$APP_PATH"/*) continue ;; esac
    case "$p" in *.app/*) vlog "[SKIP] dentro un altro bundle: $p"; continue ;; esac
    case "$p" in
      /Applications/*|"$HOME"/Applications/*) printf 'COPY\t%s\n' "$p" ;;
      *) vlog "[SKIP] fuori dalle cartelle note: $p" ;;
    esac
  done >> "$CAND"

  # 3) Residui per bundle ID (match esatto o "ID.qualcosa", non "ID*")
  for L in "$USER_LIB" "$SYS_LIB"; do
    find_ci BID "$L/Preferences"             "$B.plist" "$B.*.plist" "$B.plist.*"
    find_ci BID "$L/Preferences/ByHost"      "$B.*.plist"
    find_ci BID "$L/Application Support"     "$B" "$B.*"
    find_ci BID "$L/Caches"                  "$B" "$B.*"
    find_ci BID "$L/Logs"                    "$B" "$B.*"
    find_ci BID "$L/LaunchAgents"            "$B.plist" "$B.*.plist"
    find_ci BID "$L/LaunchDaemons"           "$B.plist" "$B.*.plist"
    find_ci BID "$L/PrivilegedHelperTools"   "$B" "$B.*"
  done
  find_ci BID "$USER_LIB/HTTPStorages"            "$B" "$B.*"
  find_ci BID "$USER_LIB/Containers"              "$B" "$B.*"
  find_ci BID "$USER_LIB/Group Containers"        "$B" "*.$B" "*.$B.*"
  find_ci BID "$USER_LIB/Saved Application State" "$B.savedState" "$B.*.savedState"
  find_ci BID "$USER_LIB/Application Scripts"     "$B" "$B.*" "*.$B"
  find_ci BID "$USER_LIB/WebKit"                  "$B" "$B.*"
  find_ci BID "$USER_LIB/Cookies"                 "$B.binarycookies"
  find_ci BID "$USER_LIB/SyncedPreferences"       "$B.plist" "$B.*.plist"
  find_ci BID "$USER_LIB/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments" "$B.sfl*" "$B.*.sfl*"
  # Cache e file temporanei per utente (/var/folders/...)
  for v in DARWIN_USER_CACHE_DIR DARWIN_USER_TEMP_DIR; do
    d="$(/usr/bin/getconf "$v" 2>/dev/null)" && [ -n "$d" ] && find_ci BID "${d%/}" "$B" "$B.*"
  done
  # App per iPhone e iPad: il container ha per nome un codice
  for d in "$USER_LIB"/Containers/*-*-*-*-*; do
    [ -f "$d/.com.apple.containermanagerd.metadata.plist" ] || continue
    [ "$(/usr/libexec/PlistBuddy -c 'Print :MCMMetadataIdentifier' "$d/.com.apple.containermanagerd.metadata.plist" 2>/dev/null)" = "$B" ] && add_path BID "$d"
  done
  # Plugin che dichiarano lo stesso bundle ID
  for L in "$USER_LIB" "$SYS_LIB"; do
    for sub in "Internet Plug-Ins" PreferencePanes QuickLook Spotlight Services "Screen Savers" "Input Methods" \
               "Audio/Plug-Ins/Components" "Audio/Plug-Ins/VST" "Audio/Plug-Ins/VST3" "Audio/Plug-Ins/HAL"; do
      for d in "$L/$sub"/*; do
        [ -f "$d/Contents/Info.plist" ] || continue
        case "$(plist_get "$d" CFBundleIdentifier)" in "$B"|"$B".*) add_path BID "$d" ;; esac
      done
    done
  done
fi

# 3b) Quello che l'app dichiara di sé: componenti interni, gruppi di dati, servizi privilegiati
if [ -n "$APP_PATH" ]; then
  /usr/bin/find "$APP_PATH/Contents" -mindepth 2 -name Info.plist -path '*/Contents/Info.plist' 2>/dev/null | while IFS= read -r f; do
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$f" 2>/dev/null
  done | /usr/bin/sort -u > "$MATCHES"
  while IFS= read -r id; do
    valid_bundle_id "$id" || continue
    [ "$id" != "$BUNDLE_ID" ] || continue
    # solo componenti dello stesso produttore: i framework di altri non c'entrano
    [ -n "$VENDOR" ] || continue
    case "$(low "$id")" in "$(low "$VENDOR")".*) ;; *) continue ;; esac
    for f in "Preferences/$id.plist" "Application Support/$id" "Caches/$id" "HTTPStorages/$id" "HTTPStorages/$id.binarycookies" "Containers/$id" \
             "Application Scripts/$id" "Saved Application State/$id.savedState" "WebKit/$id" "LaunchAgents/$id.plist" "Logs/$id"; do
      smart "$USER_LIB/$f"
    done
    for f in "LaunchAgents/$id.plist" "LaunchDaemons/$id.plist" "PrivilegedHelperTools/$id" "Application Support/$id" "Caches/$id" "Preferences/$id.plist"; do
      smart "$SYS_LIB/$f"
    done
  done < "$MATCHES"

  /usr/bin/codesign -d --entitlements - --xml "$APP_PATH" 2>/dev/null > "$MATCHES"
  /usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups' "$MATCHES" 2>/dev/null \
    | /usr/bin/sed -n 's/^    \([^ ].*\)$/\1/p' | while IFS= read -r g; do
      case "$g" in ""|*/*|.*) continue ;; esac
      smart "$USER_LIB/Group Containers/$g"
      smart "$USER_LIB/Application Scripts/$g"
    done

  /usr/libexec/PlistBuddy -c 'Print :SMPrivilegedExecutables' "$APP_PATH/Contents/Info.plist" 2>/dev/null \
    | /usr/bin/sed -n 's/^    \([A-Za-z0-9.-]*\) = .*/\1/p' > "$MATCHES"
  for d in "$APP_PATH/Contents/Library/LaunchServices" "$APP_PATH/Contents/Library/LaunchDaemons" "$APP_PATH/Contents/Library/LaunchAgents"; do
    [ -d "$d" ] && /bin/ls "$d" | /usr/bin/sed 's/\.plist$//' >> "$MATCHES"
  done
  while IFS= read -r h; do
    valid_bundle_id "$h" || continue
    for f in "$SYS_LIB/PrivilegedHelperTools/$h" "$SYS_LIB/LaunchDaemons/$h.plist" "$SYS_LIB/LaunchAgents/$h.plist" "$USER_LIB/LaunchAgents/$h.plist"; do smart "$f"; done
  done < "$MATCHES"

  # 3c) File che puntano all'app: avvii automatici e comandi da terminale
  for f in "$USER_LIB"/LaunchAgents/*.plist "$SYS_LIB"/LaunchAgents/*.plist "$SYS_LIB"/LaunchDaemons/*.plist; do
    [ -f "$f" ] || continue
    if /usr/libexec/PlistBuddy -c Print "$f" 2>/dev/null | /usr/bin/grep -Fq -e "$APP_PATH/"; then add_path BID "$f"; fi
  done
  for d in /usr/local/bin /opt/homebrew/bin "$HOME/bin" "$HOME/.local/bin"; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do
      [ -L "$f" ] || continue
      case "$(/usr/bin/readlink "$f")" in "$APP_PATH"/*) add_path BID "$f" ;; esac
    done
  done
fi

# 3d) Percorsi noti dall'archivio
expand(){  # espande i jolly senza spezzare gli spazi
  ( IFS=''; for f in $1; do if [ -e "$f" ] || [ -L "$f" ]; then printf '%s\n' "$f"; fi; done )
}
if [ -s "$CASK" ]; then
  /usr/bin/awk -F "$TAB" '
      function wide(p,  c,n,i,x){  # troppo generico: il jolly prenderebbe i file di altre app
        n=split(p,c,"/")
        for (i=1;i<=n;i++) if (index(c[i],"*")) {
          x=tolower(c[i]); gsub(/\*/, " ", x); gsub(/[^a-z0-9]+/, " ", x); x=" " x " "
          gsub(/ (com|org|net|io|app|plist|savedstate|binarycookies|log|logs|sfl|sfl2|sfl3|ips|crash|diag|helper|agent|db|txt) /, "  ", x)
          gsub(/ (com|org|net|io|app|plist|savedstate|binarycookies|log|logs|sfl|sfl2|sfl3|ips|crash|diag|helper|agent|db|txt) /, "  ", x)
          gsub(/ /, "", x); if (length(x)<3) return 1
        }
        return 0
      }
      $2=="P" && !seen[$3]++ && !wide($3) {print $3}' "$CASK" | while IFS= read -r p; do
    # shellcheck disable=SC2088
    case "$p" in "~/"*) p="$HOME/${p#??}" ;; esac
    expand "$p"
  done | while IFS= read -r f; do
    printf '%s\n' "$f" >> "$EXTRA"
    smart "$f"
  done
  # Voce di Homebrew, se l'app era stata installata da lì
  /usr/bin/awk -F "$TAB" 'NR>1 && !seen[$1]++ {print $1}' "$CASK" | while IFS= read -r t; do
    [ "$CASK_OK" -eq 1 ] && for d in /opt/homebrew/Caskroom /usr/local/Caskroom; do add_path BID "$d/$t"; done
  done
fi

# 3e) Cartelle "Produttore/App" (es. Google/Chrome) e cartelle con il nome esatto dell'app
FIRST="${APP_NAME%% *}"; REST="${APP_NAME#* }"; [ "$REST" != "$APP_NAME" ] || REST=""
V2=""; LAST=""
if [ -n "$BUNDLE_ID" ]; then V2="$(printf '%s' "$VENDOR" | /usr/bin/awk -F. '{print $NF}')"; LAST="${BUNDLE_ID##*.}"; fi
for L in "$USER_LIB/Application Support" "$USER_LIB/Caches" "$USER_LIB/Logs" "$USER_LIB/Preferences" "$USER_LIB" \
         "$SYS_LIB/Application Support" "$SYS_LIB/Caches" "$SYS_LIB/Logs" "$SYS_LIB"; do
  [ -d "$L" ] || continue
  for v in "$V2" "$FIRST"; do
    [ "${#v}" -ge 3 ] || continue
    /usr/bin/find "$L" -mindepth 1 -maxdepth 1 -type d -iname "$(esc "$v")" 2>/dev/null | while IFS= read -r vd; do
      case "$L" in "$USER_LIB"|"$SYS_LIB") std_library "$(basename "$vd")" && continue ;; esac
      for n in "$LAST" "$REST" "$APP_NAME" "$BNAME" "$APP_EXEC"; do
        [ "${#n}" -ge 3 ] || continue
        case "$n" in */*) continue ;; esac
        find_ci BID "$vd" "$(esc "$n")"
      done
    done
  done
done
for n in "$APP_NAME" "$BNAME" "$DNAME" "$APP_EXEC"; do
  good_name "$n" || continue
  t=BID
  if [ "$VENDOR_SHARED" -eq 1 ] && [ "$(low "$n")" = "$(low "$V2")" ]; then t=NAME; fi
  e="$(esc "$n")"
  for L in "$USER_LIB" "$SYS_LIB"; do
    find_ci $t "$L/Application Support" "$e"
    find_ci $t "$L/Caches"              "$e"
    find_ci $t "$L/Logs"                "$e" "$e.log"
    find_ci $t "$L/Preferences"         "$e.plist" "$e"
    find_ci $t "$L/Logs/DiagnosticReports" "${e}-20*" "${e}_20*"
  done
  find_ci $t "$USER_LIB/Logs/DiagnosticReports/Retired" "${e}-20*" "${e}_20*"
  find_ci $t "$USER_LIB/Application Support/CrashReporter" "${e}_*.plist"
  find_ci $t "$USER_LIB/HTTPStorages" "$e"
  find_ci $t "$USER_LIB/WebKit" "$e"
  find_ci $t "$USER_LIB/Saved Application State" "$e.savedState"
  find_ci NAME "$HOME/.config" "$e"
  find_ci NAME "$HOME/.cache" "$e"
  find_ci NAME "$HOME/.local/share" "$e"
  find_ci NAME "/Users/Shared" "$e"
done

# Servizi privilegiati avviati dai LaunchDaemon trovati
/usr/bin/awk -F "$TAB" '$1=="BID" && $2 ~ /^\/Library\/Launch(Daemons|Agents)\/.*\.plist$/ {print $2}' "$CAND" > "$MATCHES"
while IFS= read -r f; do
  for k in ':Program' ':ProgramArguments:0'; do
    h="$(/usr/libexec/PlistBuddy -c "Print $k" "$f" 2>/dev/null)" || continue
    case "$h" in /Library/PrivilegedHelperTools/*/*) ;; /Library/PrivilegedHelperTools/?*) add_path BID "$h" ;; esac
  done
done < "$MATCHES"

# Ricevute dei pacchetti di installazione che appartengono solo a questa app
PKG_OWN=""
if [ -n "$BUNDLE_ID" ]; then
  PKG_OWN="$(/usr/sbin/pkgutil --pkgs 2>/dev/null | B="$(low "$BUNDLE_ID")" /usr/bin/awk '
    { l=tolower($0) } l !~ /^com\.apple\./ && (l==ENVIRON["B"] || index(l, ENVIRON["B"] ".")==1)')"
fi

# 4) Fallback per nome (solo nomi abbastanza specifici, sempre con conferma)
NAME_LEN=${#APP_NAME}
if [ -n "$APP_NAME" ] && [ "$NAME_LEN" -ge "$MIN_NAME_LEN" ]; then
  N1="$APP_NAME"
  N2="$(printf '%s' "$APP_NAME" | /usr/bin/tr ' ' '_')"
  N3="$(printf '%s' "$APP_NAME" | /usr/bin/tr -d ' ')"
  for n in "$N1" "$N2" "$N3"; do
    find_in NAME "$USER_LIB/Preferences"         "*$n*.plist"
    find_in NAME "$USER_LIB/Application Support" "*$n*"
    find_in NAME "$USER_LIB/Caches"              "*$n*"
    find_in NAME "$USER_LIB/Logs"                "*$n*"
    find_in NAME "$SYS_LIB/Application Support"  "*$n*"
    find_in NAME "$SYS_LIB/Caches"               "*$n*"
  done
elif [ -n "$APP_NAME" ]; then
  log "Nome '$APP_NAME' troppo corto: salto la ricerca per nome."
fi
fi   # ricerca per una singola app

# Un percorso, una volta sola, con il tag più affidabile
# (il disco non distingue maiuscole e minuscole). Se c'è una cartella, il suo contenuto è già compreso.
/usr/bin/awk -F "$TAB" '
  BEGIN { rank["APP"]=1; rank["BID"]=2; rank["COPY"]=3; rank["NAME"]=4 }
  NF>=2 && $2!="" {
    k=tolower($2)
    if (!(k in best)) { best[k]=rank[$1]; tag[k]=$1; path[k]=$2; order[++n]=k }
    else if (rank[$1] < best[k]) { best[k]=rank[$1]; tag[k]=$1 }
  }
  END {
    for (i=1;i<=n;i++) {
      k=order[i]; skip=0; p=k
      while (match(p, /\/[^\/]*$/) && RSTART>1) { p=substr(p,1,RSTART-1); if (p in best && best[p]<=best[k]) { skip=1; break } }
      if (!skip) print tag[k] "\t" path[k]
    }
  }' "$CAND" | /usr/bin/awk -F "$TAB" '{ o=($1=="APP")?1:($1=="BID")?2:($1=="COPY")?3:4; print o "\t" $0 }' | /usr/bin/sort -s -n -k1,1 | /usr/bin/cut -f2- > "$UNIQ"

# Ultimo controllo su tutto quello che è stato trovato, da qualunque parte arrivi:
# - preferenze di macOS che non si chiamano com.apple.* (l'archivio può attribuirle a un'app dal nome simile);
# - per i resti orfani, i file esclusi dalla persona, quello che contengono e le cartelle che li contengono.
LIST=/dev/null; if [ "$ORPHANS" -eq 1 ] && [ -f "$IGNORE" ]; then LIST="$IGNORE"; fi
/usr/bin/awk -F "$TAB" -v list="$LIST" '
  BEGIN {
    n=split("contextstoreagent loginwindow pbs diagnostics_agent mobilemeaccounts familycircled knowledge-agent mbuseragent siriknowledged askpermissiond nsurlsessiond icloudmailagent systemuiserver sharedfilelistd .globalpreferences .globalpreferences_m", a, " ")
    for (i=1;i<=n;i++) mac[a[i]]=1
    while ((getline line < list) > 0) if (line!="") keep[++k]=tolower(line)
  }
  {
    p=tolower($2); n=split(p,c,"/"); b=c[n]
    if (p ~ /\/library\/preferences\/(byhost\/)?[^\/]*$/) {
      sub(/\.plist(\..*)?$/, "", b); sub(/\.[0-9a-f]+-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+$/, "", b)
      if (b in mac) next
    }
    for (i=1;i<=k;i++) if (p==keep[i] || index(p, keep[i] "/")==1 || index(keep[i], p "/")==1) next
    print
  }' "$UNIQ" > "$CAND" && /bin/cat "$CAND" > "$UNIQ" || die "controllo finale non riuscito: mi fermo senza toccare niente"
if [ "$ORPHANS" -eq 1 ] && [ -f "$IGNORE" ]; then
  while IFS= read -r p || [ -n "$p" ]; do [ -z "$p" ] || emit IGNORED "$p"; done < "$IGNORE"
fi

# --- Header ---
printf "=== TARGET ===\n"
[ -n "$APP_ARG" ]   && printf "Arg        : %s\n" "$APP_ARG"
[ -n "$APP_PATH" ]  && printf "App path   : %s\n" "$APP_PATH"
[ -n "$APP_NAME" ]  && printf "App name   : %s\n" "$APP_NAME"
[ -n "$BUNDLE_ID" ] && printf "Bundle ID  : %s\n" "$BUNDLE_ID"
MODE="DRY-RUN"; [ "$DELETE" -eq 1 ] && MODE="DELETE"
printf "Mode       : %s (force=%s, kill=%s, forget_pkg=%s)\n\n" "$MODE" "$FORCE" "$KILL" "$FORGET"

# --- Protezioni sui percorsi ---
known(){ [ -s "$EXTRA" ] && /usr/bin/grep -Fxq -e "$1" "$EXTRA"; }

is_protected(){
  case "$1" in
    */../*|*/..|*/./*) return 0 ;;
  esac
  # Un comando da terminale si toglie solo se è un collegamento verso questa app
  case "$1" in
    /usr/local/bin/*/*|/opt/homebrew/bin/*/*) return 0 ;;
    /usr/local/bin/?*|/opt/homebrew/bin/?*)
      if [ -L "$1" ] && [ -n "$APP_PATH" ]; then case "$(/usr/bin/readlink "$1")" in "$APP_PATH"/*) return 1 ;; esac; fi
      return 0 ;;
    /usr/local/Caskroom/*/*|/opt/homebrew/Caskroom/*/*) return 0 ;;
    /usr/local/Caskroom/?*|/opt/homebrew/Caskroom/?*) return 1 ;;
  esac
  case "$1" in
    ""|/|/System|/System/*|/usr|/usr/*|/opt|/opt/homebrew|/opt/homebrew/*|/bin/*|/sbin/*|/etc/*|/private|/private/var/db/*|/var/db/*|/var|/Users|/Users/Shared) return 0 ;;
    /Applications|/Applications/|/Library|/Library/|"$HOME"|"$HOME"/|"$HOME/Library"|"$HOME/Library/") return 0 ;;
    /*) ;;
    *) return 0 ;;   # percorso relativo: no
  esac
  base="$(basename "$1")"; parent="$(dirname "$1")"
  # Primo livello della home: solo se l'archivio lo indica per questa app
  if [ "$parent" = "$HOME" ]; then
    case "$base" in
      Applications|Desktop|Documents|Downloads|Library|Movies|Music|Pictures|Public|bin|.Trash|.ssh|.gnupg|.aws|.azure|.kube|.docker|.config|.cache|.local|.git*|.npm*|.bash*|.zsh*|.zprofile|.profile|.vim*|.CFUserTextEncoding) return 0 ;;
    esac
    known "$1" && return 1
    return 0
  fi
  if [ "$parent" = "$USER_LIB" ] || [ "$parent" = "$SYS_LIB" ]; then
    std_library "$base" && return 0
    known "$1" && return 1
    return 0
  fi
  case "$1" in
    "$USER_LIB/Application Support/com.apple."*/*) ;;
    "$USER_LIB"/Keychains/*|"$SYS_LIB"/Keychains/*|"$USER_LIB/Mobile Documents"/*|"$USER_LIB/Application Support/com.apple."*) return 0 ;;
    "$USER_LIB/Preferences/ByHost"|"$USER_LIB/Logs/DiagnosticReports"|"$SYS_LIB/Logs/DiagnosticReports"|"$USER_LIB/Application Support/CrashReporter"|"$USER_LIB/Application Support/Apple"|"$SYS_LIB/Application Support/Apple"|"$SYS_LIB"/Audio/Plug-Ins|"$USER_LIB"/Audio/Plug-Ins) return 0 ;;
  esac
  return 1
}

# --- Rimozione di un elemento ---
TRASHED=0; REMOVED=0; FAILED=0; SKIPPED=0
FAIL_LIST=""

# Annota nello storico, per poter tornare indietro
TRASH_DIR="$HOME/.Trash/Dati di $(printf '%s' "${APP_NAME:-$BUNDLE_ID}" | /usr/bin/tr '/' '-') $(/bin/date '+%Y-%m-%d %H.%M.%S')"
RECORD=""
record(){  # campi della riga
  if [ -z "$RECORD" ]; then
    /bin/mkdir -p "$STORE" 2>/dev/null || return 0
    RECORD="$STORE/$(/bin/date '+%Y%m%d-%H%M%S')-$$.tsv"
    printf '#\t%s\t%s\t%s\t%s\n' "${APP_NAME:-$BUNDLE_ID}" "$BUNDLE_ID" "$(/bin/date '+%s')" "$TRASH_DIR" > "$RECORD" 2>/dev/null || { RECORD=""; return 0; }
  fi
  _row="$1"; shift
  for _field in "$@"; do _row="$_row$TAB$_field"; done
  printf '%s\n' "$_row" >> "$RECORD"
}

to_trash(){  # il Finder può cambiare nome al file: mi faccio dire dove l'ha messo
  own="$(owner_of "$1")"; size="$(size_of "$1")"
  where="$(/usr/bin/osascript \
    -e 'on run argv' \
    -e 'set f to POSIX file (item 1 of argv)' \
    -e 'tell application "Finder" to set r to delete f' \
    -e 'try' \
    -e 'return POSIX path of (r as alias)' \
    -e 'end try' \
    -e 'return ""' \
    -e 'end run' "$1" 2>/dev/null)" || return 1
  where="${where%/}"
  [ -n "$where" ] || where="$HOME/.Trash/$(basename "$1")"
  [ -e "$1" ] || record F "$1" "$where" "$own" "$size"
  return 0
}

# Cestino: una cartella per app, con dentro i percorsi originali, così si può rimettere a posto
bin_it(){  # $1 path, $2 "root" se serve la password
  case "$1" in
    "$HOME"/*) dest="$TRASH_DIR/Home/${1#"$HOME"/}" ;;
    *) dest="$TRASH_DIR/Disco$1" ;;
  esac
  /bin/mkdir -p "$(dirname "$dest")" 2>/dev/null || return 1
  own="$(owner_of "$1")"; size="$(size_of "$1")"
  if [ "${2:-}" = "root" ]; then
    # Il proprietario resta quello originale: serve per rimetterlo a posto in sicurezza
    asroot /bin/mv "$1" "$dest" || return 1
  else
    /bin/mv "$1" "$dest" 2>/dev/null || return 1
  fi
  if [ -e "$1" ] || [ -L "$1" ]; then return 1; fi
  record F "$1" "$dest" "$own" "$size"
}
# Cache, log e file temporanei si ricreano da soli: nel Cestino occuperebbero solo posto
worth_keeping(){
  [ "$TRASH" -eq 1 ] || return 1
  [ -L "$1" ] && return 1
  case "$1" in */Library/Caches/*|*/Library/Logs/*|/var/folders/*|"$HOME"/.cache/*) return 1 ;; esac
  return 0
}

remove_item(){  # $1 path -> 0 rimosso, 1 errore; imposta HOW
  p="$1"; HOW="rm"

  # LaunchAgent/Daemon: scaricali prima di cancellare il plist
  case "$p" in
    "$USER_LIB/LaunchAgents/"*|"$SYS_LIB/LaunchAgents/"*)
      /bin/launchctl bootout "gui/$(/usr/bin/id -u)" "$p" >/dev/null 2>&1 || true ;;
    "$SYS_LIB/LaunchDaemons/"*)
      asroot /bin/launchctl bootout system "$p" >/dev/null 2>&1 || true ;;
  esac

  # Preferenze utente: passa da cfprefsd, altrimenti la cache può riscriverle
  # (con --trash il file va prima messo al sicuro)
  dom=""
  case "$p" in
    "$USER_LIB"/Preferences/*/*) ;;
    "$USER_LIB"/Preferences/*.plist) dom="$(basename "$p" .plist)" ;;
  esac
  # Privacy: toglie all'app i permessi concessi (fotocamera, microfono, file...)
  if [ "$p" = "$APP_PATH" ] && [ -n "$BUNDLE_ID" ]; then /usr/bin/tccutil reset All "$BUNDLE_ID" >/dev/null 2>&1 || true; fi

  case "$p" in
    *.app|/Applications/*|"$HOME"/Applications/*) ;;
    "$SYS_LIB"/*) if worth_keeping "$p" && bin_it "$p" root; then HOW="trash"; return 0; fi ;;
    *) if worth_keeping "$p"; then
         if bin_it "$p" || { to_trash "$p" && [ ! -e "$p" ]; }; then
           [ -z "$dom" ] || /usr/bin/defaults delete "$dom" >/dev/null 2>&1 || true
           HOW="trash"; return 0
         fi
         # chi ha chiesto il Cestino non deve trovarsi i dati cancellati per sempre
         return 1
       fi ;;
  esac
  case "$p" in "$SYS_LIB"/*) if worth_keeping "$p"; then return 1; fi ;; esac
  [ -z "$dom" ] || /usr/bin/defaults delete "$dom" >/dev/null 2>&1 || true

  case "$p" in
    *.app|/Applications/*|"$HOME"/Applications/*)
      if to_trash "$p"; then HOW="trash"; return 0; fi
      /bin/rm -rf "$p" 2>/dev/null && [ ! -e "$p" ] && return 0
      asroot /bin/rm -rf "$p" && [ ! -e "$p" ] && return 0
      return 1 ;;
    "$SYS_LIB"/*)
      asroot /bin/rm -rf "$p" && [ ! -e "$p" ] && return 0
      return 1 ;;
    *)
      link=""; if [ -L "$p" ]; then link="$(/usr/bin/readlink "$p")"; fi
      /bin/rm -rf "$p" 2>/dev/null
      if [ ! -e "$p" ] && [ ! -L "$p" ]; then
        [ -z "$link" ] || record L "$p" "$link"
        return 0
      fi
      # Container protetti da macOS (TCC): il Terminale non può, il Finder di solito sì
      case "$p" in
        "$USER_LIB/Containers/"*|"$USER_LIB/Group Containers/"*)
          if to_trash "$p" && [ ! -e "$p" ]; then HOW="trash"; return 0; fi ;;
      esac
      # rm fallito: riprova mostrando l'errore
      /bin/rm -rf "$p"
      { [ -e "$p" ] || [ -L "$p" ]; } || return 0
      return 1 ;;
  esac
}

if [ ! -s "$UNIQ" ]; then
  printf "Nessun file candidato trovato.\n"
else
  if [ "$DELETE" -eq 1 ] && [ "$FORCE" -ne 1 ] && [ "$HAS_TTY" -ne 1 ]; then
    [ -n "$ONLY" ] || die "nessun terminale per chiedere conferma: usa --force (o lancialo da Terminale)"
  fi

  ITEMS="$(/usr/bin/wc -l < "$UNIQ" | /usr/bin/tr -d ' ')"; SEEN=0
  BASE=0; [ "$ORPHANS" -eq 0 ] || BASE=55
  exec 3< "$UNIQ"
  while IFS="$TAB" read -r tag path <&3; do
    [ -n "$path" ] || continue

    if is_protected "$path"; then
      printf "[SKIP] %s (percorso protetto)\n" "$path"
      emit PROTECTED "$path"
      SKIPPED=$((SKIPPED+1)); continue
    fi

    kind="FILE"; [ -d "$path" ] && kind="DIR "
    note=""
    case "$tag" in
      NAME) note="  (match per nome: conferma sempre)" ;;
      COPY) note="  (altra copia dell'app: conferma sempre)" ;;
    esac
    printf "[%-4s] %s %s%s\n" "$tag" "$kind" "$path" "$note"

    if [ "$DELETE" -ne 1 ]; then
      if [ "$PORCELAIN" -eq 1 ]; then
        progress $((BASE + (100 - BASE) * SEEN / ITEMS)) "Misuro quanto occupano"; SEEN=$((SEEN+1))
        emit ITEM "$tag" "$(size_of "$path")" "$path"
      fi
      continue
    fi

    need_confirm=1
    if [ -n "$ONLY" ]; then
      if ! /usr/bin/grep -Fxq -e "$path" "$ONLY"; then
        printf "  -> saltato (non scelto)\n"
        SKIPPED=$((SKIPPED+1)); continue
      fi
      need_confirm=0
    fi
    if [ "$FORCE" -eq 1 ]; then
      case "$tag" in APP|BID) need_confirm=0 ;; esac
    fi

    if [ "$need_confirm" -eq 1 ]; then
      if [ "$HAS_TTY" -ne 1 ]; then
        printf "  -> saltato (serve conferma, nessun terminale)\n"
        SKIPPED=$((SKIPPED+1)); continue
      fi
      if ! ask "Cancello questo elemento?"; then
        SKIPPED=$((SKIPPED+1)); continue
      fi
    fi

    if remove_item "$path"; then
      printf '%s\n' "$path" >> "$DONE"
      if [ "$HOW" = "trash" ]; then
        emit TRASHED "$path"
        printf "  -> spostato nel Cestino\n"; TRASHED=$((TRASHED+1))
      else
        emit REMOVED "$path"
        printf "  -> rimosso\n"; REMOVED=$((REMOVED+1))
      fi
    else
      emit FAILED "$path"
      printf "  -> ERRORE: non rimosso\n"
      FAILED=$((FAILED+1))
      FAIL_LIST="${FAIL_LIST}  $path
"
    fi
  done
  exec 3<&-

  if [ -s "$DONE" ]; then
    # Controllo finale: qualche servizio può ricreare un file appena cancellato
    sleep 1
    while IFS= read -r path <&3; do
      [ -e "$path" ] || continue
      case "$path" in *.app) continue ;; esac
      if /bin/rm -rf "$path" 2>/dev/null && [ ! -e "$path" ]; then continue; fi
      case "$path" in "$SYS_LIB"/*) asroot /bin/rm -rf "$path" && [ ! -e "$path" ] && continue ;; esac
      emit FAILED "$path"; FAILED=$((FAILED+1)); FAIL_LIST="${FAIL_LIST}  $path (ricreato)
"
    done 3< "$DONE"
    # Cartelle del produttore rimaste vuote (es. Application Support/Google)
    while IFS= read -r path <&3; do
      d="$(dirname "$path")"
      while [ -d "$d" ]; do
        case "$d" in "$USER_LIB"/*|"$SYS_LIB"/*) ;; *) break ;; esac
        parent="$(dirname "$d")"
        if [ "$parent" = "$USER_LIB" ] || [ "$parent" = "$SYS_LIB" ]; then std_library "$(basename "$d")" && break; else is_protected "$d" && break; fi
        case "$d" in */com.apple.*|*/Preferences/ByHost|*/Audio/*) break ;; esac
        [ "$(/bin/ls -A "$d" 2>/dev/null)" = ".DS_Store" ] && /bin/rm -f "$d/.DS_Store" 2>/dev/null
        [ -z "$(/bin/ls -A "$d" 2>/dev/null)" ] || break
        /bin/rmdir "$d" 2>/dev/null || { case "$d" in "$SYS_LIB"/*) asroot /bin/rmdir "$d" 2>/dev/null ;; *) false ;; esac; } || break
        d="$parent"
      done
    done 3< "$DONE"
    if [ -n "$PKG_OWN" ] && /usr/bin/grep -Fxq -e "$APP_PATH" "$DONE"; then
      printf '%s\n' "$PKG_OWN" | while IFS= read -r pkg; do asroot /usr/sbin/pkgutil --forget "$pkg" >/dev/null 2>&1 </dev/null; done
    fi
  fi

  if [ "$DELETE" -eq 1 ]; then
    printf "\n=== RIEPILOGO ===\n"
    printf "Nel Cestino : %d\n" "$TRASHED"
    printf "Rimossi     : %d\n" "$REMOVED"
    printf "Saltati     : %d\n" "$SKIPPED"
    printf "Errori      : %d\n" "$FAILED"
    [ "$TRASHED" -gt 0 ] && printf "(gli elementi nel Cestino spariscono quando lo svuoti)\n"
    if [ "$FAILED" -gt 0 ]; then
      printf "\nNon rimossi:\n%s" "$FAIL_LIST"
      case "$FAIL_LIST" in
        *"/Library/Containers/"*|*"/Library/Group Containers/"*)
          printf "Suggerimento: macOS protegge i Container delle app e anche il Finder non è riuscito.\n"
          printf "Dai al Terminale 'Accesso completo al disco' (Impostazioni > Privacy e sicurezza),\n"
          printf "chiudi e riapri il Terminale, poi riprova. Oppure trascina le cartelle nel Cestino dal Finder.\n" ;;
      esac
    fi
  else
    printf "\nℹ Dry-run completato. Aggiungi --delete per cancellare.\n"
  fi
fi

emit END
if [ "$PORCELAIN" -eq 1 ] && [ "$FORGET" -ne 1 ]; then
  [ "$FAILED" -eq 0 ] || exit 2
  exit 0
fi

# --- pkg receipts ---
: > "$PKG_TMP"
set --
[ -n "$BUNDLE_ID" ] && set -- "$@" -e "$BUNDLE_ID"
if [ "$ORPHANS" -eq 0 ] && [ -n "$APP_NAME" ] && [ "$NAME_LEN" -ge "$MIN_NAME_LEN" ]; then
  set -- "$@" -e "$(printf '%s' "$APP_NAME" | /usr/bin/tr ' ' '_')" -e "$(printf '%s' "$APP_NAME" | /usr/bin/tr -d ' ')"
fi
if [ $# -gt 0 ]; then
  printf "\n=== pkg receipts correlati (se presenti) ===\n"
  /usr/sbin/pkgutil --pkgs 2>/dev/null | /usr/bin/grep -iF "$@" > "$PKG_TMP" || true
  if [ ! -s "$PKG_TMP" ]; then
    printf "(nessuno trovato)\n"
  else
    while IFS= read -r pkg; do
      [ -n "$pkg" ] || continue
      vol="$(/usr/sbin/pkgutil --pkg-info "$pkg" 2>/dev/null | /usr/bin/awk -F': ' '/^volume:/{print $2}')"
      loc="$(/usr/sbin/pkgutil --pkg-info "$pkg" 2>/dev/null | /usr/bin/awk -F': ' '/^location:/{print $2}')"
      nfiles="$(/usr/sbin/pkgutil --files "$pkg" 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
      printf "%s  (file: %s, in: %s%s)\n" "$pkg" "$nfiles" "${vol:-/}" "$loc"
    done < "$PKG_TMP"
    printf "\nNota: --forget-pkg cancella solo la RICEVUTA, non i file installati.\n"
    printf "Per vedere cosa ha installato un pacchetto: pkgutil --files <pkg>\n"
    if [ "$FORGET" -eq 1 ]; then
      if [ "$DELETE" -eq 1 ]; then
        printf "\nEseguo pkgutil --forget...\n"
        while IFS= read -r pkg; do
          [ -n "$pkg" ] || continue
          asroot /usr/sbin/pkgutil --forget "$pkg" || log "pkgutil --forget fallito: $pkg"
        done < "$PKG_TMP"
      else
        printf "(dry-run: --forget-pkg richiede anche --delete)\n"
      fi
    else
      printf "Aggiungi --forget-pkg --delete per eseguire pkgutil --forget.\n"
    fi
  fi
fi

[ "$FAILED" -eq 0 ] || exit 2
exit 0
