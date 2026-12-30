"""Trova le serie e conta le ripetizioni da un accelerometro a 3 assi (anello, orologio, telefono).

Questo file è la specifica: `ios/Piatto/RepEngine.swift` fa gli stessi passi con gli stessi numeri e un test li confronta.
Nessun numero previsto dalla scheda entra nel conteggio: un motore che conosce la risposta sembra sempre preciso.

Passi: campioni a 25 Hz → media mobile doppia (0,3 s) → finestre di 8 s ogni 0,5 s con periodicità (autocorrelazione)
lungo l'asse principale del movimento → finestre attive vicine = una serie → ogni picco deve somigliare alla ripetizione
mediana della serie (forma e ampiezza) → conta il gruppo più lungo di ripetizioni simili e vicine.
"""
from __future__ import annotations
from dataclasses import dataclass, field
import numpy as np

FS = 25.0


@dataclass(frozen=True)
class Soglie:
    liscia: float = 0.3        # s, media mobile applicata due volte
    finestra: float = 8.0      # s
    passo: float = 0.5         # s
    periodicita: float = 0.6   # autocorrelazione minima
    ampiezza: float = 0.05     # g; con il bilanciere il polso ruota poco: panca a 3 s per ripetizione ≈ 0,06 g
    t_min: float = 1.25        # s a ripetizione: il passo camminando è ~1 s e resta fuori
    t_max: float = 6.5
    pausa: float = 2.5         # s tra due tratti attivi della stessa serie
    unione: float = 6.0        # s: due serie più vicine di così sono una serie con una pausa in mezzo
    somiglianza: float = 0.6   # ogni ripetizione contro quella mediana
    rapporto: float = 0.45     # ampiezza contro quella mediana
    picco: float = 0.45        # prominenza, in quota dell'ampiezza
    minimo: int = 4            # ripetizioni
    mezza: int = 3             # ripetizioni di ogni metà, quando c'è una pausa in mezzo
    durata: float = 6.0        # s
    passi: float = 0.5         # autocorrelazione del modulo al ritmo dei passi: sopra, si sta camminando
    urto: float = 0.1          # g: quanto deve scuotere ogni passo
    falcata: float = 1.2       # s: due passi, il ritmo più lento cercato; una ripetizione ne dura almeno 1,25


@dataclass
class Serie:
    inizio: float
    fine: float
    ripetizioni: int           # contate dal motore, senza correzioni
    periodo: float             # s a ripetizione
    somiglianza: float
    periodicita: float
    istanti: list[float] = field(default_factory=list)
    accordo: int = 0           # differenza fra conteggio sui massimi e sui minimi
    orientamento: tuple = (0.0, 0.0, 0.0)   # g: come sta la mano in media, basta a distinguere due esercizi

    @property
    def confidenza(self) -> str:
        if self.somiglianza >= 0.93 and self.accordo == 0 and self.periodicita >= 0.8:
            return "alta"
        return "media" if self.somiglianza >= 0.85 and self.accordo <= 1 else "bassa"


# ---------------------------------------------------------------- mattoni

def ricampiona(t, x, fs=FS, t0=None, t1=None):
    """Interpolazione lineare su una griglia regolare: gli istanti di anello e BLE non sono regolari."""
    t, x = np.asarray(t, float), np.asarray(x, float)
    g = np.arange(t[0] if t0 is None else t0, t[-1] if t1 is None else t1, 1 / fs)
    return g, np.stack([np.interp(g, t, x[:, i]) for i in range(3)], 1)


def media_mobile(x, larghezza):
    w = max(1, int(larghezza) | 1)
    h = w // 2
    n = len(x)
    c = np.cumsum(np.concatenate([np.zeros((1,) + x.shape[1:]), x]), 0)
    a, b = np.maximum(0, np.arange(n) - h), np.minimum(n, np.arange(n) + h + 1)
    d = b - a
    return (c[b] - c[a]) / (d if x.ndim == 1 else d[:, None])


def asse(x):
    """Direzione lungo cui il segnale varia di più (potenze della covarianza)."""
    c = x.T @ x
    v = np.array([1.0, 0.7, 0.4])
    for _ in range(60):
        v = c @ v
        v = v / (np.sqrt(v @ v) + 1e-12)
    return v


def periodo(s, fs, t_max, t_min=0.6, preferenza=0.85):
    """(secondi, autocorrelazione) del periodo più corto fra quelli quasi migliori; (None, 0) se non c'è ritmo."""
    n = len(s)
    lo, hi = max(2, int(t_min * fs)), min(int(t_max * fs), int(n * 0.6))
    if hi <= lo + 2:
        return None, 0.0
    r = np.zeros(hi + 1)
    for k in range(lo, hi + 1):
        a, b = s[:n - k], s[k:]
        r[k] = (a @ b) / np.sqrt((a @ a) * (b @ b) + 1e-12)
    picchi = [k for k in range(lo + 1, hi) if r[k] >= r[k - 1] and r[k] > r[k + 1] and r[k] > 0.15]
    if not picchi:
        return None, 0.0
    m = max(r[k] for k in picchi)
    k = next(k for k in picchi if r[k] >= preferenza * m)
    return k / fs, float(r[k])


def picchi(s, distanza, prominenza):
    """Massimi distanti almeno `distanza`, i più alti per primi, poi via quelli che non sporgono abbastanza."""
    c = [i for i in range(1, len(s) - 1) if s[i] >= s[i - 1] and s[i] > s[i + 1]]
    c.sort(key=lambda i: (-s[i], i))
    tenuti: list[int] = []
    for i in c:
        if all(abs(i - j) >= distanza for j in tenuti):
            tenuti.append(i)
    tenuti.sort()
    while True:
        peggiore = None
        for q, i in enumerate(tenuti):
            a = tenuti[q - 1] if q else 0
            b = tenuti[q + 1] if q + 1 < len(tenuti) else len(s) - 1
            sx, dx = s[i] - s[a:i + 1].min(), s[i] - s[i:b + 1].min()
            p = min(sx, dx) if 0 < q < len(tenuti) - 1 else max(sx, dx)
            if p < prominenza and (peggiore is None or p < peggiore[0]):
                peggiore = (p, q)
        if peggiore is None:
            return tenuti
        tenuti.pop(peggiore[1])


def percentile(s, q):
    """Percentile con interpolazione lineare, scritto a mano per avere lo stesso numero in Swift."""
    o = np.sort(s)
    p = (len(o) - 1) * q
    i = int(p)
    return float(o[i] + (o[min(i + 1, len(o) - 1)] - o[i]) * (p - i))


def cammina(x, s: Soglie = Soglie()) -> bool:
    """Ogni passo scuote tutto il corpo: nel modulo dell'accelerazione, che non dipende da come è girato il polso, il
    ritmo di un passo o di due c'è camminando e non c'è sollevando un peso. x è un tratto grezzo a 25 Hz."""
    m = media_mobile(np.sqrt((x * x).sum(1)), 3)
    m = m - media_mobile(m, FS)
    if np.sqrt((m * m).mean()) < s.urto:
        return False
    return periodo(m, FS, s.falcata, 0.32)[1] >= s.passi


# ---------------------------------------------------------------- serie già delimitata

def conta(x, fs=FS, s: Soglie = Soglie()):
    """Ripetizioni in un tratto di cui si conoscono inizio e fine (pulsante, timer): (numero, periodicità, periodo)."""
    l = media_mobile(media_mobile(np.asarray(x, float), s.liscia * fs), s.liscia * fs)
    d = l - l.mean(0)
    p = d @ asse(d)
    T, q = periodo(p - media_mobile(p, 3 * fs), fs, 7.0)
    if T is None:
        return 0, 0.0, None
    p = p - media_mobile(p, 1.6 * T * fs)
    amp = percentile(p, 0.9) - percentile(p, 0.1)
    a, b = len(picchi(p, 0.6 * T * fs, s.picco * amp)), len(picchi(-p, 0.6 * T * fs, s.picco * amp))
    return (max(a, b) if abs(a - b) <= 1 else (a + b) // 2), q, T


# ---------------------------------------------------------------- allenamento intero, dal vivo

def _simile(y, p, h, modello):
    a, b = max(0, p - h), min(len(y), p + h + 1)
    if b - a < 1.4 * h:
        return 0.0, 0.0
    w, m = y[a:b], modello[a - (p - h):a - (p - h) + (b - a)]
    w, m = w - w.mean(0), m - m.mean(0)
    nw, nm = np.sqrt((w * w).sum()), np.sqrt((m * m).sum())
    return float((w * m).sum() / (nw * nm + 1e-12)), float(nw / (nm + 1e-12))


class Motore:
    """Riceve campioni (t in secondi, x y z in g) e restituisce le serie appena finite.

    `in_corso()` dà il conteggio provvisorio della serie che si sta facendo."""

    def __init__(self, soglie: Soglie = Soglie()):
        self.s = soglie
        self.x = np.zeros((0, 3))          # griglia a 25 Hz
        self.scartati = 0                  # campioni già buttati dalla testa
        self.t0 = None
        self._ultimo = None                # ultimo campione grezzo
        self._prossima = 0                 # indice assoluto della prossima finestra
        self.tratti: list[list[float]] = []
        self._sospesa: Serie | None = None  # ultima serie trovata: può ancora continuare dopo una pausa
        self._fine_precedente = 0.0

    # -- ingresso

    def aggiungi(self, t, x) -> list[Serie]:
        t, x = np.atleast_1d(np.asarray(t, float)), np.atleast_2d(np.asarray(x, float))
        if len(t) == 0:
            return []
        if self._ultimo is not None:
            t, x = np.concatenate([[self._ultimo[0]], t]), np.concatenate([[self._ultimo[1]], x])
        else:
            self.t0 = t[0]
        self._ultimo = (t[-1], x[-1])
        n0 = self.scartati + len(self.x)
        n1 = int(np.floor((t[-1] - self.t0) * FS + 1e-9)) + 1
        if n1 > n0:
            g = self.t0 + np.arange(n0, n1) / FS
            self.x = np.concatenate([self.x, np.stack([np.interp(g, t, x[:, i]) for i in range(3)], 1)])
        return self._avanza(False)

    def chiudi(self) -> list[Serie]:
        """Fine allenamento: restituisce anche la serie rimasta aperta."""
        return self._avanza(True)

    def in_corso(self) -> Serie | None:
        if not self.tratti or self.adesso - self.tratti[-1][1] > 4:
            return None
        trovata = self._analizza(*self.tratti[-1])
        return self._unisci(trovata) if trovata else None

    @property
    def adesso(self) -> float:
        return (self.scartati + len(self.x)) / FS

    # -- finestre

    def _avanza(self, tutto: bool) -> list[Serie]:
        s, out = self.s, []
        W, H, margine = int(s.finestra * FS), int(s.passo * FS), int(s.liscia * FS) + 1
        while self._prossima + W + (0 if tutto else margine) <= self.scartati + len(self.x):
            a = self._prossima
            self._prossima += H
            if self._attiva(a, W, margine):
                i, f = a / FS + s.finestra / 4, (a + W) / FS - s.finestra / 4
                if self.tratti and i - self.tratti[-1][1] <= s.pausa:
                    self.tratti[-1][1] = f
                else:
                    self.tratti.append([i, f])
            out += self._finite((a + W) / FS, False)
        if tutto:
            out += self._finite(self.adesso, True)
        self._pulisci()
        return out

    def _attiva(self, a, W, margine) -> bool:
        s = self.s
        i = a - self.scartati
        b0, b1 = max(0, i - 2 * margine), min(len(self.x), i + W + 2 * margine)
        l = media_mobile(media_mobile(self.x[b0:b1], s.liscia * FS), s.liscia * FS)[i - b0:i - b0 + W]
        l = l - l.mean(0)
        amp = np.sqrt((l * l).sum(1).mean())
        if amp < s.ampiezza:
            return False
        p = l @ asse(l)
        p = p - media_mobile(p, 3 * FS) * 0.5
        T, q = periodo(p - p.mean(), FS, s.t_max)
        if T is None or q < s.periodicita or T < s.t_min:
            return False
        return not cammina(self.x[i:i + W], s)

    def _finite(self, ora, tutto) -> list[Serie]:
        out = []
        while self.tratti and (tutto or len(self.tratti) > 1 or ora - self.tratti[0][1] > 12):
            trovata = self._analizza(*self.tratti.pop(0))
            if not trovata:
                continue
            self._fine_precedente = trovata.fine
            unita = self._unisci(trovata)
            if unita is trovata and self._sospesa:
                out.append(self._sospesa)
            self._sospesa = unita
        # una serie è finita quando da un po' non arriva un'altra ripetizione
        if self._sospesa and (tutto or not self.tratti and ora - self._sospesa.fine > 10):
            out.append(self._sospesa)
            self._sospesa = None
        return out

    def _unisci(self, n: Serie) -> Serie:
        p = self._sospesa
        if not p or n.inizio - p.fine >= self.s.unione:
            return n
        return Serie(p.inizio, n.fine, p.ripetizioni + n.ripetizioni, p.periodo, min(p.somiglianza, n.somiglianza),
                     min(p.periodicita, n.periodicita), p.istanti + n.istanti, p.accordo + n.accordo, p.orientamento)

    def _pulisci(self):
        """In memoria restano due minuti, o la serie aperta con il suo contorno."""
        tieni = self.adesso - 120
        if self.tratti:
            tieni = min(tieni, self.tratti[0][0] - 30)
        via = int(tieni * FS) - self.scartati
        if via > 25 * 60:
            self.x = self.x[via:]
            self.scartati += via

    # -- una serie

    def _analizza(self, inizio, fine) -> Serie | None:
        s = self.s
        base = self.scartati
        prima = int(self._fine_precedente * FS) - base     # quello che è già di un'altra serie non si conta due volte
        i, j = max(0, prima, int(inizio * FS) - base), min(len(self.x), int(fine * FS) - base)
        if j - i < 3 * FS:
            return None
        e = int(25 * FS)
        l0, l1 = max(0, i - e - 40), min(len(self.x), j + e + 40)
        l = media_mobile(media_mobile(self.x[l0:l1], s.liscia * FS), s.liscia * FS)
        nucleo = l[i - l0:j - l0]
        m = nucleo.mean(0)
        v = asse(nucleo - m)
        p = (nucleo - m) @ v
        T, q = periodo(p - media_mobile(p, 3 * FS), FS, s.t_max)
        if T is None or T < s.t_min:
            return None
        e = int(min(25.0, 8 * T) * FS)
        lo, hi = max(0, i - e, prima), min(len(self.x), j + e)
        y = l[lo - l0:hi - l0] - m
        z = y @ v
        z = z - media_mobile(z, 1.6 * T * FS)
        c0, c1 = i - lo, j - lo
        amp = percentile(z[c0:c1], 0.9) - percentile(z[c0:c1], 0.1)
        h = int(T * FS / 2)
        prove, pausa = [], False
        for segno in (1, -1):
            pk = picchi(segno * z, 0.6 * T * FS, s.picco * amp)
            dentro = [k for k in pk if c0 <= k <= c1 and k - h >= 0 and k + h < len(y)]
            if len(dentro) < 3:
                continue
            modello = np.median(np.stack([y[k - h:k + h + 1] for k in dentro]), 0)
            voti = {k: _simile(y, k, h, modello) for k in pk}
            buone = [k for k in pk if voti[k][0] >= s.somiglianza and s.rapporto <= voti[k][1] <= 1 / s.rapporto]
            gruppi = []
            for k in buone:
                if gruppi and k - gruppi[-1][-1] <= max(1.9 * T, T + s.pausa) * FS:
                    gruppi[-1].append(k)
                else:
                    gruppi.append([k])
            # una pausa a metà lascia due gruppi vicini: sono la stessa serie, se tutti e due sono fatti di ripetizioni
            uniti = []
            for g in gruppi:
                if uniti and min(len(g), uniti[-1][1]) >= s.mezza and (g[0] - uniti[-1][0][-1]) / FS - T < s.unione:
                    uniti[-1] = (uniti[-1][0] + g, len(g))
                else:
                    uniti.append((g, len(g)))
            gruppo = max((u[0] for u in uniti), key=len, default=[])
            pausa = pausa or len(gruppo) > max(map(len, gruppi), default=0)
            if len(gruppo) >= s.minimo:
                prove.append((float(np.mean([voti[k][0] for k in gruppo])), gruppo))
        if not prove:
            return None
        # i due versi danno quasi sempre lo stesso numero: se differiscono di uno, o c'è una pausa, quello che ne ha meno
        # ha perso le ripetizioni ai bordi
        piu = pausa or abs(len(prove[0][1]) - len(prove[-1][1])) == 1
        voto, g = max(prove, key=lambda k: (len(k[1]) if piu else 0, k[0]))
        a, b = (base + lo + g[0]) / FS - T / 2, (base + lo + g[-1]) / FS + T / 2
        if b - a < s.durata:
            return None
        return Serie(a, b, len(g), T, voto, q, [(base + lo + k) / FS for k in g],
                     abs(len(prove[0][1]) - len(prove[1][1])) if len(prove) == 2 else 2, tuple(float(q) for q in m))


def trova_serie(t, x, soglie: Soglie = Soglie()) -> list[Serie]:
    """Un allenamento registrato, tutto insieme."""
    m = Motore(soglie)
    return m.aggiungi(t, x) + m.chiudi()


# ---------------------------------------------------------------- quale esercizio

VICINO = 0.15     # g: sotto, è lo stesso esercizio di prima anche se la scheda ne aspetta uno mai visto
NETTO = 0.6        # l'altro esercizio deve essere molto più vicino di quello atteso


def quale(orientamento, visti: dict, atteso: str) -> str:
    """Quale esercizio è, fra quello che la scheda si aspetta e quelli già visti oggi ({nome: [orientamenti]}).

    Senza questo, una serie persa in un jump set sposterebbe tutte le successive sull'esercizio sbagliato."""
    o = np.asarray(orientamento, float)
    d = {n: float(np.linalg.norm(o - np.mean(v, 0))) for n, v in visti.items() if len(v)}
    if not d:
        return atteso
    vicino = min(d, key=d.get)
    if vicino == atteso or (d[vicino] < NETTO * d[atteso] if atteso in d else d[vicino] < VICINO):
        return vicino
    return atteso


# ---------------------------------------------------------------- profili e correzioni

class Profilo:
    """Scarto fra conteggio e realtà per un esercizio: la mediana delle ultime cinque correzioni, con lo scarto medio
    del dataset che vale due voti. Così una correzione da sola non sposta niente (su MM-Fit peggiorava il conteggio
    dopo), tre concordi sì. Mai oltre due ripetizioni: oltre non è uno scarto, è un errore."""

    def __init__(self, iniziale: int = 0):
        self.iniziale, self.scarti = iniziale, []

    def correggi(self, contate: int, vere: int):
        self.scarti = (self.scarti + [vere - contate])[-5:]

    @property
    def scarto(self) -> int:
        o = sorted(self.scarti + [self.iniziale] * 2)
        a, b = o[(len(o) - 1) // 2], o[len(o) // 2]        # in parità vince il più vicino al punto di partenza
        return max(-2, min(2, a if abs(a - self.iniziale) <= abs(b - self.iniziale) else b))

    def applica(self, contate: int) -> int:
        return max(1, contate + self.scarto)
