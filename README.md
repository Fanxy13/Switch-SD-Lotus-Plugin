# Switch-SD

Ein Plugin für [Lotus](https://github.com/Fanxy13/homebrew-lotus): Spiele auf die SD-Karte der Switch, auch über 4 GB.

    lotus plugin install https://github.com/Fanxy13/Switch-SD-Lotus-Plugin
    lotus switch

- `lotus switch` (in Lotus `/switch`) zeigt die Karte und nimmt Spiele per Ziehen an, `lotus switch <Spiel> …` kopiert direkt. Ein Ordner gibt seine Spiele her.
- Ein Spiel über 4 GB wird auf FAT32 ein Ordner mit den Teilen `00`, `01`, … Danach setzt das Plugin auf Wunsch das Archiv-Bit (der Mac fragt nach dem Passwort). Sonst macht es Hekate: *Tools → Arch bit • RCM Touch • Pkg1/2 → Fix Archive Bit*.
- Jede Kopie wird nach dem Neu-Einlesen der Karte Byte für Byte mit dem Original verglichen. ctrl-c stoppt, eine halbe Kopie bleibt nicht liegen.
- `lotus switch archivbit` setzt das Archiv-Bit nachträglich.

Für macOS, Lotus 2.16 oder neuer und Python 3. Die Karte wird an den Ordnern `atmosphere`, `Nintendo` oder `bootloader` erkannt. Einstellungen in `~/.local/share/lotus/plugins/switch/settings`: `KARTE=<Name>`, wenn mehrere Karten stecken, und `ORDNER=<Ordner>` (sonst `Spiele`).
