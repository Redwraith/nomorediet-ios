"""Riconosce la famiglia degli occhiali appena arrivano, senza cambiare niente su di loro. Serve `pip install bleak`.

    python -m tempra_sensori.prova_occhiali                 elenca i dispositivi vicini e i servizi di quello scelto
    python -m tempra_sensori.prova_occhiali --indirizzo XX
    python -m tempra_sensori.prova_occhiali --http http://192.168.43.1     elenco foto, con il PC già nella loro rete
"""
from __future__ import annotations
import argparse, asyncio, sys, urllib.request
from . import occhiali


async def bluetooth(indirizzo):
    from bleak import BleakClient, BleakScanner
    if not indirizzo:
        for d, a in sorted((await BleakScanner.discover(8, return_adv=True)).values(), key=lambda x: -x[1].rssi):
            print(f"{a.rssi:4} dBm  {d.address}  {d.name or '(senza nome)'}  {occhiali.famiglia(a.service_uuids) or ''}")
        return print("\nAccendi e spegni gli occhiali per capire quale riga è la loro, poi rilancia con --indirizzo.")
    async with BleakClient(indirizzo) as c:
        for s in c.services:
            print(s.uuid, [f"{k.uuid} {','.join(k.properties)}" for k in s.characteristics])
        print("famiglia:", occhiali.famiglia(s.uuid for s in c.services) or "sconosciuta: si importa dalla libreria foto")


def http(base):
    for via in ("/?custom=1&cmd=3015", "/DCIM/", "/"):
        try:
            foto = occhiali.elenco_http(urllib.request.urlopen(base.rstrip("/") + via, timeout=5).read(2_000_000).decode(errors="replace"))
            print(via, len(foto), "foto", foto[:5])
        except OSError as e: print(via, e)


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"): sys.stdout.reconfigure(encoding="utf-8")
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); p.add_argument("--indirizzo"); p.add_argument("--http")
    a = p.parse_args()
    http(a.http) if a.http else asyncio.run(bluetooth(a.indirizzo))
