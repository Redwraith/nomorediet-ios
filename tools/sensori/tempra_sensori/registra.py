"""Registrazioni dell'accelerometro: CSV, JSON o SQLite, sempre sul PC. La cartella `registrazioni/` è fuori da git."""
from __future__ import annotations
import csv, json, sqlite3
from dataclasses import dataclass, field
from pathlib import Path
import numpy as np


@dataclass
class Registrazione:
    sorgente: str
    esercizio: str = ""
    inizio: str = ""                                   # ISO 8601
    t: list[float] = field(default_factory=list)       # secondi dall'inizio
    xyz: list[tuple[float, float, float]] = field(default_factory=list)   # g
    etichette: list[dict] = field(default_factory=list)  # {"inizio", "fine", "ripetizioni", "esercizio", "modo"}

    def aggiungi(self, t, x, y, z):
        self.t.append(round(float(t), 4)); self.xyz.append((round(x, 5), round(y, 5), round(z, 5)))

    def frequenza(self) -> dict:
        """Quella vera, non quella dichiarata: è il numero che decide se l'anello basta."""
        if len(self.t) < 3:
            return dict(campioni=len(self.t), hz=0.0, buco_massimo=None, buchi=0)
        d = np.diff(self.t); m = float(np.median(d))
        return dict(campioni=len(self.t), hz=round((len(self.t) - 1) / (self.t[-1] - self.t[0]), 2), mediana_ms=round(m * 1000, 1),
                    buco_massimo=round(float(d.max()), 2), buchi=int((d > 3 * m).sum()))

    def salva(self, percorso) -> Path:
        p = Path(percorso); p.parent.mkdir(parents=True, exist_ok=True)
        testa = dict(sorgente=self.sorgente, esercizio=self.esercizio, inizio=self.inizio, etichette=self.etichette, **self.frequenza())
        if p.suffix == ".csv":
            with open(p, "w", newline="", encoding="utf-8") as f:
                w = csv.writer(f); w.writerow(["t", "x", "y", "z"]); w.writerows((t, *a) for t, a in zip(self.t, self.xyz))
            p.with_suffix(".etichette.json").write_text(json.dumps(testa, ensure_ascii=False, indent=1), encoding="utf-8")
        elif p.suffix == ".json":
            p.write_text(json.dumps(dict(testa, campioni_txyz=[(t, *a) for t, a in zip(self.t, self.xyz)]), ensure_ascii=False), encoding="utf-8")
        elif p.suffix in (".sqlite", ".db"):
            with sqlite3.connect(p) as c:
                c.execute("create table if not exists sessione(id integer primary key, sorgente text, esercizio text, inizio text, etichette text)")
                c.execute("create table if not exists campione(sessione integer references sessione, t real, x real, y real, z real)")
                i = c.execute("insert into sessione(sorgente, esercizio, inizio, etichette) values(?,?,?,?)",
                              (self.sorgente, self.esercizio, self.inizio, json.dumps(self.etichette, ensure_ascii=False))).lastrowid
                c.executemany("insert into campione values(?,?,?,?,?)", ((i, t, *a) for t, a in zip(self.t, self.xyz)))
            c.close()
        else:
            raise ValueError("usa .csv, .json o .sqlite")
        return p

    @classmethod
    def carica(cls, percorso) -> "Registrazione":
        """Legge i CSV scritti qui e quelli esportati dall'app (stesse colonne, etichette nel file accanto)."""
        p = Path(percorso)
        if p.suffix == ".json":
            d = json.loads(p.read_text(encoding="utf-8")); righe = d["campioni_txyz"]
        else:
            righe = [tuple(map(float, r)) for r in list(csv.reader(p.read_text(encoding="utf-8").splitlines()))[1:]]
            e = p.with_suffix(".etichette.json")
            d = json.loads(e.read_text(encoding="utf-8")) if e.exists() else {}
        return cls(d.get("sorgente", ""), d.get("esercizio", ""), d.get("inizio", ""), [r[0] for r in righe], [tuple(r[1:4]) for r in righe], d.get("etichette", []))
