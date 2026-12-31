# macOS App Uninstaller

Script POSIX `/bin/sh` che rimuove un'app macOS e i suoi residui (preferenze, cache, container, LaunchAgent/Daemon, helper…).
Di default è in **dry-run**: mostra cosa cancellerebbe senza toccare nulla.

> **In prova.** Cancella file: controlla sempre l'elenco e aspetta qualche giorno prima di svuotare il Cestino.
> Per antivirus, VPN e app con estensioni di sistema usa il disinstallatore ufficiale. Nessuna garanzia.

## Nebula Cleaner, l'app con finestra

![Un'app e i suoi residui, con dati di esempio](immagini/analisi.jpg)

Scegli un'app o trascinala nella finestra: la sua icona compare sul chip innestato nel cervello e ogni residuo è un elettrodo.
Azzurro vuol dire sicuro, ambra da controllare, spento non selezionato, rosso non rimosso. Se i residui sono più di dieci,
l'ultimo elettrodo raccoglie i più piccoli: l'elenco a destra li mostra sempre tutti.
Le app si scelgono dal cilindro o dall'alveare, dove le più pesanti stanno al centro.
Decidi cosa togliere e tieni premuto **Elimina**. Sotto usa sempre `uninstall.sh`.

```sh
./app/crea-app.sh     # compila e installa Nebula Cleaner.app in /Applications
```

Servono gli strumenti da riga di comando di Apple (`xcode-select --install`) e macOS 12 o successivo.
I dati vanno nel Cestino, in una cartella con i percorsi originali; cache e log vengono cancellati.
Per un'app già eliminata, scrivine il nome nella ricerca e premi **Cerca i resti**.
L'Accesso completo al disco va dato a **Nebula Cleaner**, non al Terminale. Dopo ogni ricompilazione va dato di nuovo.

## Uso da Terminale

> Lancialo **senza `sudo`**: chiede la password da solo quando serve (file in `/Library`).
> Con `sudo` `$HOME` diventa `/var/root` e i residui in `~/Library` non verrebbero trovati.

```sh
./uninstall.sh "NomeApp"                      # dry-run
./uninstall.sh "NomeApp.app" --delete         # rimuove, chiede conferma per ogni elemento
./uninstall.sh "NomeApp" --delete --force     # niente conferma per app + match per bundle ID
./uninstall.sh --bundle-id com.vendor.App --delete
```

| Opzione | Effetto |
|---|---|
| `--delete` | Rimuove davvero (senza: dry-run) |
| `--force` | Niente conferma per i match affidabili (`APP`, `BID`). I match `NAME` e `COPY` chiedono **sempre** conferma |
| `--kill` | Chiude l'app se è in esecuzione |
| `--forget-pkg` | Con `--delete`, esegue `pkgutil --forget` sulle ricevute trovate |
| `--bundle-id ID` | Usa questo bundle ID |
| `--keep-fda` | Non revoca a fine script l'Accesso completo al disco |
| `--verbose`, `-v` | Output dettagliato |
| `--orphans` | Trova da solo i resti di app che non ci sono più |
| `--ignore PATH` | Quel file non è un resto: `--orphans` non lo propone più (ripetibile) |
| `--unignore PATH` | Toglie un file dagli esclusi (ripetibile) |
| `--ignored` | Elenca gli esclusi |
| `--leftovers` | L'app non c'è più: cerca solo i resti |
| `--trash` | Sposta i dati nel Cestino invece di cancellarli (cache e log no) |
| `--history` | Elenca le eliminazioni che si possono annullare |
| `--restore ID` | Rimette i file al loro posto, se sono ancora nel Cestino |
| `--porcelain` | Output per programmi (TSV su stdout), usato da Nebula Cleaner |
| `--only FILE` | Tocca solo i percorsi elencati nel file, uno per riga, senza altre conferme |
| `--trace` | `set -x` |
| `--help`, `-h` | Aiuto |

## Accesso completo al disco (temporaneo)

Per cancellare i Container delle app macOS richiede che il terminale abbia l'*Accesso completo al disco*.
Lo script lo gestisce come un permesso **temporaneo**:

1. **All'avvio con `--delete`** controlla se il terminale ha il permesso. Se manca mostra un popup:
   con *Apri Impostazioni* si apre il pannello giusto.
2. **Attivi l'interruttore** del terminale (se non c'è, aggiungilo con **+**) ed esci con **Cmd+Q**.
   macOS non permette a nessuno script di attivarlo da solo.
3. **Lo script riapre il terminale e rilancia lo stesso comando** (solo Terminale e iTerm2, entro 10 minuti).
4. **A fine `--delete`**, anche in caso di errore o Ctrl+C, revoca il permesso con
   `tccutil reset SystemPolicyAllFiles <terminale>`. Per tenerlo: `--keep-fda`.

Il dry-run non richiede il permesso e non lo revoca.

Terminali riconosciuti: Terminale, iTerm2, Ghostty, Warp, Visual Studio Code. Con un altro terminale lo
script avvisa e il permesso va tolto a mano.

## Come classifica i candidati

| Tag | Cosa | Con `--force` |
|---|---|---|
| `APP` | Il bundle `.app` (va nel **Cestino** tramite Finder) | senza conferma |
| `BID` | Residuo che corrisponde al bundle ID (`ID`, `ID.*`) | senza conferma |
| `COPY` | Altra copia dell'app con lo stesso bundle ID | chiede conferma |
| `NAME` | Residuo che corrisponde solo al nome dell'app | chiede conferma |

Senza un terminale (es. lanciato da uno script) i `NAME`/`COPY` vengono saltati.

## Cartelle controllate

`~/Library`: Preferences (+ByHost), Application Support, Caches, HTTPStorages, Containers, Group Containers,
Saved Application State, Application Scripts, Logs, WebKit, Cookies, LaunchAgents.
`/Library`: Preferences, Application Support, Caches, LaunchAgents, LaunchDaemons, PrivilegedHelperTools.

## Note

- I LaunchAgent/Daemon vengono scaricati con `launchctl bootout` prima di cancellare il plist.
- Le preferenze utente passano da `defaults delete` per non farle riscrivere da `cfprefsd`.
- macOS (Sonoma+) protegge `~/Library/Containers`: se `rm` fallisce, lo script sposta il Container
  nel Cestino tramite Finder. Se fallisce anche così, dai al Terminale *Accesso completo al disco*
  (Impostazioni > Privacy e sicurezza), chiudi e riapri il Terminale e riprova.
- Se l'app è già nel Cestino lo script la usa per ricavare il bundle ID (serve *Accesso completo al
  disco* per leggere `~/.Trash`). Se l'app non c'è più, usa `--bundle-id`:
  `ls ~/Library/Containers | grep -i nomeapp`.
- `pkgutil --forget` cancella solo la **ricevuta** del pacchetto, non i file installati
  (vedi `pkgutil --files <pkg>`).
- Microsoft Office: lo script non tocca `~/Library/Group Containers/UBF8T346G9.Office`, condiviso tra
  Word/Excel/PowerPoint/Outlook. Cancellalo a mano solo se rimuovi tutto Office.
- Exit code: `0` ok, `1` errore di uso, `2` alcuni elementi non sono stati rimossi,
  `3` manca l'Accesso completo al disco.

## Dove cerca

1. Nomi che contengono il bundle ID dell'app, in tutte le cartelle di `~/Library`, `/Library` e `/var/folders`.
2. Quello che l'app dichiara di sé: componenti interni, gruppi di dati, servizi privilegiati.
3. Avvii automatici e comandi da Terminale che puntano all'app.
4. `residui.tsv`: percorsi noti per oltre 4.000 app, ricavati da [Homebrew Cask](https://github.com/Homebrew/homebrew-cask) (BSD 2-Clause).
5. Cartelle `Produttore/App` (es. `Google/Chrome`) e cartelle con il nome dell'app.

I file che potrebbero servire ad altre app dello stesso produttore sono segnati *da controllare* e non vengono preselezionati.
Non cerca nel Portachiavi, in iCloud Drive e nei tuoi documenti.

L'archivio si aggiorna da solo: ogni settimana GitHub lo rigenera nel ramo `archivio` ed Nebula Cleaner, all'avvio, scarica quello nuovo
(al massimo una volta al giorno). Se qualcosa non torna tiene quello che ha. Scarica soltanto: non invia dati sulle tue app.
A mano: `sh strumenti/genera-archivio.sh CARTELLA_HOMEBREW_CASK residui.tsv nuovo.tsv`.

## Resti orfani

![Resti orfani, con dati di esempio](immagini/resti-orfani.jpg)

**Trova resti orfani** (o `./uninstall.sh --orphans`) cerca da solo i dati di app che non hai più. Un file è proposto solo se nessuna
app presente sul Mac lo riconosce come suo. È *sicuro* se lo identifica l'archivio o se sta in una cartella che solo le app creano;
è *da controllare* se hai ancora app dello stesso produttore, se è una cartella nascosta o se il programma collegato esiste ancora.
Niente è preselezionato. Le cartelle dal nome sconosciuto non vengono elencate: non c'è modo di sapere di chi siano.

Se un file proposto ti serve, premi **Non è un resto**: non ricompare più. Li ritrovi, e puoi rimetterli, da **Esclusi** nella stessa
schermata. L'elenco è in `~/Library/Application Support/Nebula Cleaner/esclusi.txt`.

## Tornare indietro

Ogni eliminazione resta annotata in `~/Library/Application Support/Nebula Cleaner/storico`. Finché non svuoti il Cestino,
**Ripristina** (o `./uninstall.sh --history` e `./uninstall.sh --restore ID`) rimette i file al loro posto.
Non sovrascrive mai un file che esiste già. Cache, log, permessi di privacy e ricevute di installazione non tornano.

## Changelog

### v3.1
- Resti orfani: **Non è un resto** esclude un file, che non viene più proposto.
- I percorsi nell'elenco si possono selezionare e copiare; **Mostra nel Finder** apre la cartella.
- Le preferenze di macOS che non si chiamano `com.apple.*` (es. `ContextStoreAgent.plist`) non vengono più attribuite ad altre app.

### v3.0.1
- La finestra si sposta trascinandola dalla fascia in alto.

### v3.0
- Nuova grafica e nuovo nome: Estirpa diventa Nebula Cleaner. Lo storico delle eliminazioni passa da solo alla versione nuova.

### v2.8
- L'archivio dei residui si aggiorna da solo.
- Chiudendo Estirpa si fermano subito anche i calcoli in corso.

### v2.7.1
- Percentuale durante la ricerca, che ora è più veloce e si può interrompere.

### v2.7
- Ricerca automatica dei resti orfani (`--orphans`).
- Corretto un percorso troppo generico nell'archivio (BetterMouse) che poteva includere le preferenze di altre app.

### v2.6
- Ripristino delle eliminazioni (`--history`, `--restore`).

### v2.5
- Ricerca dei residui riscritta (vedi *Dove cerca*).
- `--trash` sposta i dati nel Cestino, `--leftovers` cerca i resti di un'app già eliminata.
- Toglie anche i permessi di privacy dell'app, le ricevute di installazione e le cartelle rimaste vuote.

### v2.4
- Estirpa: app Mac con finestra, in `app/`.
- Nuove opzioni `--porcelain` e `--only`.

### v2.3
- Dopo aver attivato il permesso e chiuso il terminale, lo script lo riapre e rilancia da solo lo stesso comando.
- Il dry-run non revoca più l'Accesso completo al disco: lo fa solo `--delete`.

### v2.2
- Con `--delete` richiede l'Accesso completo al disco: se manca, popup con link alle Impostazioni e stop.
- A fine script (anche su errore/Ctrl+C) revoca sempre il permesso con `tccutil`; `--keep-fda` per tenerlo.

### v2.1
- Si ferma se lanciato con `sudo` (con `$HOME=/var/root` non troverebbe i residui).
- Container protetti: se `rm` fallisce, li sposta nel Cestino tramite Finder.
- Cerca l'app anche nel Cestino (anche rinominata) per ricavare il bundle ID, senza ricestinarla.
- Se il bundle ID è sconosciuto, avvisa e suggerisce `--bundle-id`.

### v2
- Rimossa l'auto-invocazione accidentale in fondo allo script (ricorsione infinita con `--force --delete`).
- La conferma `[y/N]` legge da `/dev/tty`: prima leggeva il file dei candidati e saltava un elemento su due.
- `vlog` non fa più uscire lo script con `set -e` (es. `--kill` senza `--verbose`).
- `find -mindepth 1`: un nome come "Support" non può più far cancellare l'intera `Application Support`.
- Pattern per bundle ID più stretti (`ID` / `ID.*` invece di `ID*`).
- Match per nome e copie dell'app trovate da Spotlight chiedono sempre conferma; nomi sotto 4 caratteri esclusi.
- Ricerca app: se più app corrispondono, si ferma invece di sceglierne una a caso.
- Bundle ID letto da `Info.plist` (PlistBuddy), validato; niente AppleScript che può avviare l'app.
- `osascript` riceve nome/percorso come argomenti (niente injection con le virgolette).
- Un errore su un singolo elemento non interrompe più la rimozione; riepilogo finale.
- Aggiunti `~/Library/LaunchAgents`, `HTTPStorages`, `/Library/PrivilegedHelperTools`.
- `launchctl bootout` prima di cancellare agent/daemon; `defaults delete` per le preferenze.
- Ricerca pkg receipts anche per nome (`Microsoft_PowerPoint`), con numero di file installati.
- `mktemp` portabile.

## Componenti di altri

- `residui.tsv`: ricavato da [Homebrew Cask](https://github.com/Homebrew/homebrew-cask), licenza BSD 2-Clause (`LICENSE-homebrew-cask.txt`).
- Carattere [Saira](https://github.com/Omnibus-Type/Saira), incluso in `app/Resources/ui/fonts.css`, licenza SIL Open Font License 1.1 (`LICENSE-Saira.txt`).

## Licenza

MIT, vedi `LICENSE`. I componenti di altri elencati sopra mantengono la loro licenza.
