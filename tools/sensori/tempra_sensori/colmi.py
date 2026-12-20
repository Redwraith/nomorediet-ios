"""Protocollo degli anelli Colmi R02/R03 (firmware di serie). Nessun cloud, nessun account, nessun accoppiamento.

Ricavato da progetti aperti, non da documentazione del produttore: https://github.com/tahnok/colmi_r02_client ,
https://github.com/CitizenOneX/colmi_r06_fbp , https://github.com/edgeimpulse/example-data-collection-colmi-r02 .
Non ancora provato su un anello di Simone: prima cosa da fare è `python -m tempra_sensori.prova_anello sonda`.

Qui non c'è nessun comando che scriva il firmware: cambiarlo con quello di un altro chip rende l'anello inutilizzabile.
"""
from __future__ import annotations
import datetime as dt, re, struct
from dataclasses import dataclass

# il sonno passa da un secondo servizio, con messaggi più lunghi di 16 byte
SCRIVI_LUNGO, NOTIFICHE_LUNGHE = "de5bf72a-d711-4e47-af26-65e3012a5dc7", "de5bf729-d711-4e47-af26-65e3012a5dc7"
SERVIZIO, SCRIVI, NOTIFICHE = (f"6e40{x}-b5a3-f393-e0a9-e50e24dcca9e" for x in ("fff0", "0002", "0003"))
VERSIONE_HW, VERSIONE_FW = (f"0000{x}-0000-1000-8000-00805f9b34fb" for x in ("2a27", "2a26"))
NOME = re.compile(r"^R0\d_[0-9A-Z]{4}$")
BATTITO, SPO2, STRESS = 1, 3, 8
LSB_PER_G = 512   # ±4 g su 12 bit con segno


def pacchetto(comando: int, dati: bytes = b"") -> bytes:
    """16 byte: comando, 14 di contenuto, somma di controllo."""
    if not 0 <= comando <= 255 or len(dati) > 14:
        raise ValueError("comando o contenuto fuori misura")
    p = bytes([comando]) + bytes(dati).ljust(14, b"\0")
    return p + bytes([sum(p) & 0xFF])


def valido(p: bytes) -> bool:
    return len(p) == 16 and sum(p[:15]) & 0xFF == p[15]


bcd = lambda n: n // 10 << 4 | n % 10
batteria = lambda: pacchetto(0x03)
lampeggia = lambda: pacchetto(0x10)
grezzo = lambda acceso: pacchetto(0xA1, bytes([0x04 if acceso else 0x02]))
misura = lambda tipo: pacchetto(0x69, bytes([tipo, 1]))
ferma_misura = lambda tipo: pacchetto(0x6A, bytes([tipo, 0, 0]))
passi = lambda giorni_fa=0: pacchetto(0x43, bytes([giorni_fa, 0x0F, 0, 0x5F, 1]))
storico_battito = lambda giorno: pacchetto(0x15, struct.pack("<I", int(dt.datetime.combine(giorno, dt.time(), dt.timezone.utc).timestamp())))


def imposta_ora(ora: dt.datetime) -> bytes:
    u = ora.astimezone(dt.timezone.utc)
    return pacchetto(0x01, bytes([bcd(u.year % 100), bcd(u.month), bcd(u.day), bcd(u.hour), bcd(u.minute), bcd(u.second), 1]))


@dataclass(frozen=True)
class Accelerazione:
    x: float; y: float; z: float     # g
@dataclass(frozen=True)
class Batteria:
    percento: int; in_carica: bool
@dataclass(frozen=True)
class Misura:
    tipo: int; valore: int; errore: int
@dataclass(frozen=True)
class Passi:
    data: dt.date; quarto: int; passi: int; calorie: int; metri: int


def _12(alto, basso):
    v = alto << 4 | basso & 0x0F
    return v - 4096 if v & 0x800 else v


def accelerazione(p: bytes):
    """A1 03: tre assi a 12 bit, nell'ordine Y, Z, X."""
    y, z, x = (_12(p[i], p[i + 1]) / LSB_PER_G for i in (2, 4, 6))
    return Accelerazione(x, y, z)


def leggi(p: bytes):
    """Un pacchetto ricevuto: il valore, oppure None se è rovinato o non ci serve."""
    p = bytes(p)
    if not valido(p):
        return None
    if p[0] == 0xA1 and p[1] == 0x03:
        return accelerazione(p)
    if p[0] == 0x03:
        return Batteria(min(p[1], 100), p[2] == 1)
    if p[0] == 0x73 and p[1] == 0x0C:
        return Batteria(min(p[2], 100), p[3] == 1)
    if p[0] == 0x69:
        return Misura(p[1], p[3], p[2])
    if p[0] == 0x43 and p[1] not in (0xF0, 0xFF):
        da = lambda b: (b >> 4) * 10 + (b & 15)
        try:
            return Passi(dt.date(2000 + da(p[1]), da(p[2]), da(p[3])), p[4], p[9] | p[10] << 8, p[7] | p[8] << 8, p[11] | p[12] << 8)
        except ValueError:
            return None
    return None


class StoricoBattito:
    """Più pacchetti 0x15: il primo dice quanti sono, il secondo da quando, poi un valore ogni 5 minuti (0 = non misurato)."""

    def __init__(self):
        self.valori: list[int] = []; self.totale = 0; self.inizio = None; self.pronto = False

    def aggiungi(self, p: bytes):
        if not valido(p) or p[0] != 0x15:
            return None
        n = p[1]
        if n == 0xFF:
            self.pronto = True; self.valori = []
        elif n == 0:
            self.valori, self.totale, self.pronto = [], p[2], False
        elif n == 1:
            self.inizio = struct.unpack("<I", p[2:6])[0]; self.valori = list(p[6:15])
        else:
            self.valori += list(p[2:15])
        if self.totale and n == self.totale - 1:
            self.pronto = True
        return [(self.inizio + 300 * i, v) for i, v in enumerate(self.valori[:288]) if v] if self.pronto and self.inizio is not None else None


CHIEDI_SONNO = bytes([0xBC, 0x27, 1, 0, 0xFF, 0, 0xFF])
FASI = {2: "leggero", 3: "profondo", 4: "rem", 5: "sveglio"}


@dataclass(frozen=True)
class Notte:
    giorni_fa: int; inizio: int; fine: int; fasi: tuple     # minuti dalla mezzanotte; fasi = ((nome, minuti), …)


class Sonno:
    """Messaggio BC 27, spezzato su più notifiche: si ricompone e poi si legge. Formato da Gadgetbridge (YawellRingPacketHandler)."""

    def __init__(self): self.b = bytearray()

    def aggiungi(self, p: bytes):
        self.b = bytearray(p) if p[:2] == b"\xbc\x27" else self.b + p
        if len(self.b) < 6 or self.b[:2] != b"\xbc\x27" or len(self.b) < 6 + int.from_bytes(self.b[2:4], "little"):
            return None
        d, i, notti = bytes(self.b[6:6 + int.from_bytes(self.b[2:4], "little")]), 1, []
        self.b = bytearray()
        for _ in range(d[0] if d else 0):
            if i + 6 > len(d): break
            n = d[i + 1]
            coppie = d[i + 6:i + 2 + n]
            notti.append(Notte(d[i], int.from_bytes(d[i + 2:i + 4], "little"), int.from_bytes(d[i + 4:i + 6], "little"),
                               tuple((FASI.get(a, "?"), b) for a, b in zip(coppie[::2], coppie[1::2]) if b)))
            i += 2 + n
        return notti
