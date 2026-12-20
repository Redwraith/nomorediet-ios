"""Segnali finti e risultato atteso, per controllare che RepEngine.swift dia gli stessi numeri del Python.
    python genera_vettori.py"""
import json, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import numpy as np
from tempra_sensori.conteggio import conta, ricampiona, trova_serie
from tempra_sensori.simulatore import polso

FILE = Path(__file__).resolve().parents[2] / "ios" / "Tests" / "rep-vectors.json"
CASI = {"tre serie a 20 Hz": (20, [(10, 2.5, 0), (8, 4, 0), (12, 2, 0)], 1), "con pausa, anello di serie": (4.17, [(8, 3, 2.5), (10, 3, 2.0), (15, 2.5, 0)], 2),
        "lente": (10, [(5, 5, 0), (10, 4.5, 0)], 3), "solo riposo": (10, [], 4)}


def vettori():
    out = []
    for nome, (fs, serie, seme) in CASI.items():
        t, x, vere = polso(serie, fs=fs, seme=seme, riposo=30 if serie else 120)
        ms, v = np.round(t * 1000).astype(int), np.round(x * 512).astype(int)
        t, x = ms / 1000, v / 512
        s = trova_serie(t, x)
        d = []
        for i, f, _ in vere:
            n, q, T = conta(ricampiona(t, x, 25, i, f)[1])
            d.append(dict(inizio=round(i, 4), fine=round(f, 4), ripetizioni=n, periodicita=round(q, 4), periodo=round(T, 4)))
        out.append(dict(nome=nome, ms=ms.tolist(), x=v[:, 0].tolist(), y=v[:, 1].tolist(), z=v[:, 2].tolist(), vere=[n for *_, n in vere], delimitate=d,
                        serie=[dict(inizio=round(a.inizio, 4), fine=round(a.fine, 4), ripetizioni=a.ripetizioni, periodo=round(a.periodo, 4), somiglianza=round(a.somiglianza, 4),
                                    periodicita=round(a.periodicita, 4), accordo=a.accordo, confidenza=a.confidenza, orientamento=[round(q, 4) for q in a.orientamento]) for a in s]))
    return out


if __name__ == "__main__":
    FILE.write_text(json.dumps(vettori(), ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(FILE, FILE.stat().st_size)
