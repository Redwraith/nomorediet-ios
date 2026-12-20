"""Anello vero dal PC (Windows, Bluetooth). Serve `pip install bleak numpy`. L'app del telefono (QRing, Tempra) dev'essere scollegata.

    python -m tempra_sensori.prova_anello cerca
    python -m tempra_sensori.prova_anello sonda  [--indirizzo XX]      versione, batteria e frequenza vera dell'accelerometro
    python -m tempra_sensori.prova_anello registra --esercizio "Curl" --ripetizioni 10 --modo normale --secondi 60
    python -m tempra_sensori.prova_anello conta registrazioni/FILE.csv
Aggiungi --finto per provare senza anello.
"""
from __future__ import annotations
import argparse, asyncio, datetime as dt, sys, time
from pathlib import Path
from . import colmi
from .conteggio import conta, ricampiona, trova_serie
from .registra import Registrazione
from .simulatore import AnelloFinto


class AnelloVero:
    def __init__(self, indirizzo): self.indirizzo = indirizzo

    async def __aenter__(self):
        from bleak import BleakClient
        self.c = BleakClient(self.indirizzo); await self.c.connect(); return self

    async def __aexit__(self, *a): await self.c.disconnect()

    async def versioni(self):
        out = []
        for u in (colmi.VERSIONE_HW, colmi.VERSIONE_FW):
            try: out.append(bytes(await self.c.read_gatt_char(u)).decode(errors="replace").strip("\0"))
            except Exception: out.append("non disponibile")
        return out

    async def ascolta(self, comandi, secondi, arrivato):
        t0 = time.perf_counter()
        await self.c.start_notify(colmi.NOTIFICHE, lambda _, p: arrivato(time.perf_counter() - t0, bytes(p)))
        for c in comandi: await self.c.write_gatt_char(colmi.SCRIVI, c, response=False)
        await asyncio.sleep(secondi)
        if any(c[0] == 0xA1 for c in comandi): await self.c.write_gatt_char(colmi.SCRIVI, colmi.grezzo(False), response=False)
        await self.c.stop_notify(colmi.NOTIFICHE)


class AnelloDiProva(AnelloFinto):
    async def __aenter__(self): return self
    async def __aexit__(self, *a): pass
    async def versioni(self): return ["R02_TEST_V1", "R02_TEST_1.0"]
    async def ascolta(self, comandi, secondi, arrivato):
        for c in comandi:
            for p in self.scrivi(c): arrivato(0.0, p)
        for t, p in self.flusso():
            if t > secondi: break
            arrivato(t, p)


async def cerca():
    from bleak import BleakScanner
    return [(d.name, d.address, a.rssi) for d, a in (await BleakScanner.discover(8, return_adv=True)).values() if d.name and colmi.NOME.match(d.name)]


async def apri(a):
    if a.finto: return AnelloDiProva()
    if a.indirizzo: return AnelloVero(a.indirizzo)
    trovati = await cerca()
    if not trovati: sys.exit("Nessun anello trovato. Scollegalo da QRing, avvicinalo al PC e riprova.")
    return AnelloVero(max(trovati, key=lambda t: t[2])[1])


def giudizio(hz: float) -> str:
    """Soglie misurate su MM-Fit (docs/SENSORI-FATTIBILITA.md)."""
    if hz >= 8: return "buona: il conteggio non perde niente rispetto a 100 Hz"
    if hz >= 4.5: return "sufficiente: qualche serie persa in più"
    if hz >= 3: return "al limite: usala solo con inizio e fine serie dati dal pulsante"
    return "non basta per contare: usa iPhone o fotocamera"


async def principale(a):
    if a.azione == "cerca":
        for n, i, r in ([("R02_TEST", "simulato", -50)] if a.finto else await cerca()): print(f"{n}  {i}  {r} dBm")
        return
    if a.azione == "conta":
        r = Registrazione.carica(a.file); print("frequenza", r.frequenza())
        if a.delimitata: print("ripetizioni:", conta(ricampiona(r.t, r.xyz)[1])[0])
        for s in trova_serie(r.t, r.xyz): print(f"serie {s.inizio:6.1f}–{s.fine:6.1f} s  {s.ripetizioni} ripetizioni  confidenza {s.confidenza}")
        print("dichiarate:", r.etichette); return
    reg = Registrazione("colmi", a.esercizio, dt.datetime.now().astimezone().isoformat(timespec="seconds"))

    def arrivato(t, p):
        v = colmi.leggi(p)
        if isinstance(v, colmi.Accelerazione): reg.aggiungi(t, v.x, v.y, v.z)
        elif v is not None: print(v)

    async with await apri(a) as anello:
        hw, fw = await anello.versioni(); print("hardware:", hw, "· firmware:", fw)
        if a.azione == "sonda":
            await anello.ascolta([colmi.batteria(), colmi.grezzo(True)], a.secondi, arrivato)
            f = reg.frequenza(); print("accelerometro:", f)
            print("giudizio:", giudizio(f["hz"]) if reg.t else "nessun campione: questa variante non manda l'accelerometro")
        else:
            print(f"registro {a.secondi} s: parti quando vuoi"); await anello.ascolta([colmi.grezzo(True)], a.secondi, arrivato)
            reg.etichette = [dict(esercizio=a.esercizio, ripetizioni=a.ripetizioni, modo=a.modo)]
            nome = f"{dt.datetime.now():%Y%m%d-%H%M%S}-{a.esercizio.lower().replace(' ', '-') or 'prova'}.{a.formato}"
            print("salvato", reg.salva(Path(a.cartella) / nome), reg.frequenza())


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"): sys.stdout.reconfigure(encoding="utf-8")
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("azione", choices=["cerca", "sonda", "registra", "conta"]); p.add_argument("file", nargs="?")
    p.add_argument("--indirizzo"); p.add_argument("--finto", action="store_true"); p.add_argument("--secondi", type=float, default=30)
    p.add_argument("--esercizio", default=""); p.add_argument("--ripetizioni", type=int, default=0); p.add_argument("--modo", default="normale")
    p.add_argument("--cartella", default="registrazioni"); p.add_argument("--formato", choices=["csv", "json", "sqlite"], default="csv"); p.add_argument("--delimitata", action="store_true")
    asyncio.run(principale(p.parse_args()))
