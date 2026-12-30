"""Quante serie inventa il motore su chi cammina o fa altro: WISDM (UCI 507), orologio al polso, 51 persone (quasi tutte a 20 Hz, quattro a 50),
tre minuti per attività. Nessuna di queste attività è un esercizio: ogni serie trovata è un errore.
    python valuta_passi.py CARTELLA      (data_16xx_accel_watch.txt; i dati non sono nel repository)
Le soglie si scelgono sulle persone pari, il risultato si legge sulle dispari.
"""
import glob, multiprocessing as mp, os, sys
from collections import defaultdict
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tempra_sensori.conteggio import Motore, Soglie

NOMI = dict(A="cammina", B="corre", C="scale", E="in piedi", G="lava i denti", K="beve", S="piega vestiti")


def una_persona(a):
    file, soglie = a
    righe = defaultdict(list)
    for r in open(file):
        p = r.strip().rstrip(";").split(",")
        if len(p) == 6 and p[1] in NOMI:
            righe[p[1]].append([float(q) for q in p[2:]])
    out = []
    for c, x in righe.items():
        ns, x = np.array(x)[:, 0], np.array(x)[:, 1:] / 9.81
        t = np.arange(len(x)) * np.median(np.diff(ns)) / 1e9      # gli orari hanno dei salti, il passo fra due campioni no
        m, serie = Motore(soglie), []
        for k in range(0, len(t), 20):
            serie += m.aggiungi(t[k:k + 20], x[k:k + 20])
        serie += m.chiudi()
        out.append((int(os.path.basename(file)[5:9]) % 2, NOMI[c], t[-1] / 3600, len(serie), sum(s.ripetizioni for s in serie)))
    return out


def misura(cartella, soglie=Soglie(), pool=None):
    file = sorted(glob.glob(os.path.join(cartella, "**", "data_*_accel_watch.txt"), recursive=True))
    assert file, cartella
    parti = [r for p in pool.map(una_persona, [(f, soglie) for f in file]) for r in p]
    for dispari, nome in ((0, "messa a punto (pari)"), (1, "prova (dispari)")):
        print(nome)
        for a in NOMI.values():
            v = [r for r in parti if r[0] == dispari and r[1] == a]
            ore = sum(r[2] for r in v)
            print(f"  {a:14} {ore:4.1f} h  serie inventate {sum(r[3] for r in v) / ore:5.1f}/h  ripetizioni {sum(r[4] for r in v) / ore:6.0f}/h  persone con errori {sum(r[3] > 0 for r in v)}/{len(v)}")


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    with mp.Pool(os.cpu_count()) as pool:
        misura(sys.argv[1], pool=pool)
