#!/bin/sh
# Chiede la password quando sudo ne ha bisogno (solo per i file in /Library).
# La password va da questa finestra a sudo e non viene salvata.
exec /usr/bin/osascript \
  -e 'set r to display dialog "Per cancellare i file in /Library serve la password di questo Mac." with title "Estirpa" default answer "" with hidden answer buttons {"Annulla", "Continua"} default button 2 cancel button 1 with icon caution' \
  -e 'return text returned of r' 2>/dev/null
