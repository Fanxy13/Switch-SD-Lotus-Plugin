#!/usr/bin/env python3
"""Kopiert ein Spiel auf die SD-Karte der Switch und vergleicht die Kopie danach mit dem Original.
  kopie.py kopieren <quelle> <ziel> <teil>   teil 0: eine Datei. Sonst wird <ziel> ein Ordner mit den Teilen
                                            00, 01, ... von je <teil> Bytes (geteilte Datei der Switch: 0xFFFF0000).
  kopie.py pruefen  <quelle> <ziel> <teil>   liest Original und Kopie und vergleicht sie Byte fuer Byte.
Auf stdout eine Zeile je Ereignis:  fort <bytes>   teil <name> <bytes>   fehler <text>
Status 0: gut, 1: fehlgeschlagen, 3: das Ziel gab es schon (nichts angefasst). Ein angefangenes Ziel bleibt
liegen, das Plugin raeumt es weg."""
import os, sys, time

BUF = 8 << 20


def melde(*w):
    print(*w, flush=True)


def fehler(text):
    melde("fehler", text)
    sys.exit(1)


def teile(ziel, teil, groesse):
    """Wohin welche Bytes kommen: [(pfad, laenge), ...]"""
    if teil == 0:
        return [(ziel, groesse)]
    n = max(1, -(-groesse // teil))
    return [(os.path.join(ziel, "%02d" % i), min(teil, groesse - i * teil)) for i in range(n)]


class Fortschritt:
    def __init__(self):
        self.bytes, self.zuletzt = 0, time.monotonic()

    def dazu(self, n):
        self.bytes += n
        if time.monotonic() - self.zuletzt > 0.25:
            melde("fort", self.bytes)
            self.zuletzt = time.monotonic()


def kopieren(quelle, ziel, teil):
    groesse = os.path.getsize(quelle)
    if os.path.lexists(ziel):
        melde("fehler", "gibt es auf der Karte schon")
        sys.exit(3)
    if teil:
        os.mkdir(ziel)
    fort = Fortschritt()
    with open(quelle, "rb") as q:
        for pfad, laenge in teile(ziel, teil, groesse):
            with open(pfad, "xb") as z:          # x: nie etwas ueberschreiben
                rest = laenge
                while rest:
                    b = q.read(min(BUF, rest))
                    if not b:
                        fehler("das Original wurde beim Lesen kuerzer")
                    z.write(b)
                    rest -= len(b)
                    fort.dazu(len(b))
                z.flush()
                os.fsync(z.fileno())
            if teil:
                melde("teil", os.path.basename(pfad), laenge)
        if q.read(1):
            fehler("das Original wurde beim Lesen laenger")
    melde("fort", fort.bytes)


def pruefen(quelle, ziel, teil):
    groesse = os.path.getsize(quelle)
    soll = teile(ziel, teil, groesse)
    if teil:
        if not os.path.isdir(ziel):
            fehler("der Ordner fehlt auf der Karte")
        da = sorted(os.listdir(ziel))
        namen = [os.path.basename(p) for p, _ in soll]
        if da != namen:
            fehler("im Ordner liegt nicht genau %s, sondern: %s" % (", ".join(namen), ", ".join(da) or "nichts"))
    fort = Fortschritt()
    with open(quelle, "rb") as q:
        for pfad, laenge in soll:
            name = os.path.basename(pfad) if teil else "die Kopie"
            if not os.path.isfile(pfad):
                fehler("%s fehlt auf der Karte" % name)
            if os.path.getsize(pfad) != laenge:
                fehler("%s hat %d statt %d Bytes" % (name, os.path.getsize(pfad), laenge))
            with open(pfad, "rb") as z:
                rest = laenge
                while rest:
                    n = min(BUF, rest)
                    if q.read(n) != z.read(n):
                        fehler("%s weicht vom Original ab" % name)
                    rest -= n
                    fort.dazu(n)
    melde("fort", fort.bytes)


if __name__ == "__main__":
    if len(sys.argv) != 5 or sys.argv[1] not in ("kopieren", "pruefen"):
        fehler("Aufruf: kopie.py kopieren|pruefen <quelle> <ziel> <teil>")
    try:
        teil = int(sys.argv[4])
        (kopieren if sys.argv[1] == "kopieren" else pruefen)(sys.argv[2], sys.argv[3], teil)
    except OSError as e:
        fehler(e.strerror or str(e))
