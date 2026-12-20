"""Occhiali AI: due famiglie note, riconosciute dai servizi Bluetooth. DPVR G6 non è ancora stato verificato.

- "dpvr": servizio aa12, come sul modello G5 (https://github.com/wetty-serial/dpvr-link). Via Bluetooth arriva
  un'anteprima 368×480; la foto intera passa solo da Wi-Fi Direct, che iOS non offre alle app.
- "heycyan": servizio de5b…, occhiali che usano l'app HeyCyan (https://github.com/josephsamela/heycyan-python).
  Anteprima via Bluetooth, foto intera da un punto di accesso Wi-Fi degli occhiali con HTTP.

Solo comandi di lettura e scatto. I comandi di ripristino e aggiornamento (0x14, 0x63, 0x65) sono rifiutati.
"""
from __future__ import annotations
import re
from dataclasses import dataclass, field

uuid16 = lambda x: f"0000{x}-0000-1000-8000-00805f9b34fb"
DPVR = dict(servizio=uuid16("aa12"), scrivi=uuid16("aa13"), notifiche=uuid16("aa14"), immagini=uuid16("aa15"))
HEYCYAN = dict(servizio="de5bf728-d711-4e47-af26-65e3012a5dc7", scrivi="de5bf72a-d711-4e47-af26-65e3012a5dc7", notifiche="de5bf729-d711-4e47-af26-65e3012a5dc7")
VIETATI = {0x14, 0x63, 0x65}


def famiglia(servizi) -> str | None:
    s = {str(x).lower() for x in servizi}
    return "dpvr" if DPVR["servizio"] in s else "heycyan" if HEYCYAN["servizio"] in s else None


def dpvr_comando(comando: int, dati: bytes = b"") -> bytes:
    if comando in VIETATI:
        raise ValueError(f"comando 0x{comando:02x} escluso: ripristino o aggiornamento degli occhiali")
    return b"\xab\x55" + (len(dati) + 2).to_bytes(2, "big") + bytes([comando]) + dati + bytes([(comando + sum(dati)) & 0xFF])


def dpvr_leggi(p: bytes):
    """(comando, dati) di una risposta AC 55, None se non torna."""
    if len(p) < 6 or p[:2] != b"\xac\x55":
        return None
    n = int.from_bytes(p[2:4], "big")
    if len(p) != n + 4 or (sum(p[4:-1]) & 0xFF) != p[-1]:
        return None
    return p[4], p[5:-1]


@dataclass
class Anteprima:
    """Ricompone la JPEG che arriva a pezzi sul canale aa15:
    52 58 | lunghezza(2) | 97 + totale(4) + tipo(1), poi 98 + posizione(4) + dati, infine 99 + 00 | somma | 58 52.
    Un pezzo perso non viene rimandato: meglio nessuna foto (e un nuovo scatto) che una foto rovinata."""
    dati: bytearray = field(default_factory=bytearray)
    ricevuti: int = 0

    def aggiungi(self, p: bytes) -> bytes | None:
        if len(p) < 8 or p[:2] != b"\x52\x58" or p[-2:] != b"\x58\x52" or len(p) != int.from_bytes(p[2:4], "big") + 6 or sum(p[4:-3]) & 0xFF != p[-3]:
            return None
        tipo, corpo = p[4], p[5:-3]
        if tipo == 0x97 and len(corpo) == 5:
            totale = int.from_bytes(corpo[:4], "big")
            self.dati, self.ricevuti = bytearray(totale if totale <= 5_000_000 else 0), 0
        elif tipo == 0x98 and len(corpo) > 4:
            da, pezzo = int.from_bytes(corpo[:4], "big"), corpo[4:]
            if da + len(pezzo) <= len(self.dati):
                self.dati[da:da + len(pezzo)] = pezzo; self.ricevuti += len(pezzo)
        elif tipo == 0x99:
            intera = self.dati and self.ricevuti == len(self.dati) and self.dati[:2] == b"\xff\xd8"
            j, self.dati = bytes(self.dati), bytearray()
            return j if intera else None
        return None


def elenco_http(testo: str) -> list[str]:
    """Percorsi delle foto in un elenco HTTP, XML (cmd=3015) o pagina: solo immagini, solo percorsi relativi agli occhiali."""
    nomi = re.findall(r"<FPATH>([^<]+)</FPATH>|<NAME>([^<]+)</NAME>|href=\"([^\"]+)\"", testo, re.I)
    out = []
    for n in (next(x for x in t if x).strip() for t in nomi):
        n = re.sub(r"^[A-Za-z]:", "", n).replace("\\", "/")
        if re.search(r"\.jpe?g$", n, re.I) and "://" not in n and ".." not in n and n not in out:
            out.append(n)
    return out
