#!/usr/bin/env python3
"""Setzt auf einer FAT32-Karte das Archiv-Bit an geteilten Spielen, wie Hekates "Fix Archive Bit", aber nur im
Spiele-Ordner: an jedem Ordner darin, der eine Datei "00" enthaelt. Dann sieht die Switch den Ordner als eine Datei.
Pro Ordner aendert es genau ein Byte (das Attribut im Verzeichniseintrag). Vorher prueft es, dass dort noch derselbe
Eintrag steht, danach liest es das Byte zurueck. Ohne --schreiben wird die Karte nur gelesen.
  archivbit.py <geraet> <ordner> [--schreiben]       geraet: /dev/rdiskNsM, die Karte abgemeldet
Auf stdout, Tab getrennt:  spiel <name> gesetzt|offen   gesetzt <name>   uebersprungen <name> <grund>   fehler <text>"""
import os, sys, struct

SEC = 512


def aus(*w):
    print("\t".join(str(x) for x in w), flush=True)


def fehler(text):
    aus("fehler", text)
    sys.exit(1)


def lfn_pruefsumme(kurz):
    s = 0
    for b in kurz:
        s = (((s & 1) << 7) | (s >> 1)) + b & 0xFF
    return s


class Karte:
    def __init__(self, pfad, schreiben):
        self.fd = os.open(pfad, os.O_RDWR if schreiben else os.O_RDONLY)
        bs = self.lies(0, SEC)
        if bs[510:512] != b"\x55\xaa" or bs[82:90] != b"FAT32   ":
            fehler("das ist keine FAT32-Karte")
        self.bps = struct.unpack_from("<H", bs, 11)[0]
        spc, nfats = bs[13], bs[16]
        rsv = struct.unpack_from("<H", bs, 14)[0]
        fatsz = struct.unpack_from("<I", bs, 36)[0]
        tot = struct.unpack_from("<H", bs, 19)[0] or struct.unpack_from("<I", bs, 32)[0]
        if self.bps not in (512, 1024, 2048, 4096) or not spc or not nfats or not fatsz:
            fehler("der Bootsektor ergibt keinen Sinn")
        self.root = struct.unpack_from("<I", bs, 44)[0]
        self.cs = self.bps * spc
        self.fat_off = rsv * self.bps
        self.data_off = (rsv + nfats * fatsz) * self.bps
        self.maxc = (tot - rsv - nfats * fatsz) // spc + 1
        self.cache = {}

    def lies(self, off, n):
        a = off - off % SEC
        e = off + n + (-(off + n)) % SEC
        b = os.pread(self.fd, e - a, a)
        if len(b) != e - a:
            fehler("die Karte liess sich nicht ganz lesen")
        return b[off - a:off - a + n]

    def naechster(self, c):
        off = self.fat_off + 4 * c
        sek = off - off % self.bps
        if sek not in self.cache:
            self.cache[sek] = self.lies(sek, self.bps)
        return struct.unpack_from("<I", self.cache[sek], off - sek)[0] & 0x0FFFFFFF

    def kette(self, c):
        out, seen = [], set()
        while 2 <= c <= self.maxc and c not in seen:
            out.append(c)
            seen.add(c)
            c = self.naechster(c)
            if c >= 0x0FFFFFF8:
                return out
        fehler("ein Verzeichnis auf der Karte ist beschaedigt")

    def pos(self, c):
        return self.data_off + (c - 2) * self.cs

    def eintraege(self, c):
        """Die Eintraege eines Verzeichnisses: name, attr, cl (erster Cluster), off (Lage des Eintrags), kurz"""
        kette = self.kette(c)
        data = b"".join(self.lies(self.pos(x), self.cs) for x in kette)
        out, lfn, ck = [], {}, None
        for i in range(0, len(data) - 31, 32):
            e = data[i:i + 32]
            if e[0] == 0:
                break
            if e[11] == 0x0F:                                   # Teil eines langen Namens
                if e[0] == 0xE5:
                    lfn = {}
                    continue
                if e[0] & 0x40:
                    lfn, ck = {}, e[13]
                lfn[e[0] & 0x1F] = e[1:11] + e[14:26] + e[28:32]
                continue
            if e[0] == 0xE5 or e[11] & 0x08 or e[0:1] == b".":   # geloescht, Kartenname, . und ..
                lfn = {}
                continue
            name = None
            if lfn and ck == lfn_pruefsumme(e[0:11]):
                roh = b"".join(lfn[k] for k in sorted(lfn)).decode("utf-16-le", "replace")
                name = roh.split("\x00")[0].replace("\uffff", "")
            if name is None:
                b = e[0:8].rstrip(b" ").decode("cp850", "replace")
                x = e[8:11].rstrip(b" ").decode("cp850", "replace")
                if e[12] & 0x08:
                    b = b.lower()
                if e[12] & 0x10:
                    x = x.lower()
                name = b + ("." + x if x else "")
            lfn = {}
            cl = (struct.unpack_from("<H", e, 20)[0] << 16) | struct.unpack_from("<H", e, 26)[0]
            q, r = divmod(i, self.cs)
            out.append(dict(name=name, attr=e[11], cl=cl, off=self.pos(kette[q]) + r, kurz=bytes(e[0:11])))
        return out


def main():
    if len(sys.argv) < 3:
        fehler("Aufruf: archivbit.py <geraet> <ordner> [--schreiben]")
    geraet, ordner, schreiben = sys.argv[1], sys.argv[2], "--schreiben" in sys.argv[3:]
    k = Karte(geraet, schreiben)
    oben = [e for e in k.eintraege(k.root) if e["name"].lower() == ordner.lower() and e["attr"] & 0x10 and e["cl"]]
    if not oben:
        return
    offen = []
    for e in k.eintraege(oben[0]["cl"]):
        if not e["attr"] & 0x10 or not e["cl"]:
            continue
        drin = {x["name"] for x in k.eintraege(e["cl"]) if not x["attr"] & 0x10}
        if "00" not in drin:
            continue
        aus("spiel", e["name"], "gesetzt" if e["attr"] & 0x20 else "offen")
        if not e["attr"] & 0x20:
            offen.append(e)
    if not schreiben:
        return
    for e in offen:
        pos = e["off"] + 11
        sek = pos - pos % SEC
        i = pos - sek
        buf = bytearray(os.pread(k.fd, SEC, sek))
        if bytes(buf[i - 11:i]) != e["kurz"] or buf[i] != e["attr"]:
            aus("uebersprungen", e["name"], "der Eintrag hat sich inzwischen geaendert")
            continue
        buf[i] |= 0x20
        os.pwrite(k.fd, bytes(buf), sek)
        os.fsync(k.fd)
        if os.pread(k.fd, SEC, sek)[i] & 0x20:
            aus("gesetzt", e["name"])
        else:
            aus("fehler", "nicht gesetzt: " + e["name"])


if __name__ == "__main__":
    try:
        main()
    except OSError as e:
        fehler(e.strerror or str(e))
