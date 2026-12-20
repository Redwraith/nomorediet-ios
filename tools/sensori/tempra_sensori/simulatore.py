"""Dispositivi finti per provare tutto prima che arrivino quelli veri. I numeri fatti qui non dicono niente sulla precisione reale."""
from __future__ import annotations
import numpy as np
from . import colmi


def polso(serie, fs=25.0, seme=1, riposo=40.0, rumore=0.015):
    """Accelerometro di un polso (g) durante un allenamento. serie = [(ripetizioni, secondi a ripetizione, pausa in mezzo)].

    Durante la serie l'avambraccio ruota avanti e indietro; nei recuperi c'è un po' di camminata e qualche gesto a caso."""
    r = np.random.default_rng(seme)
    t, angolo, passo, vere = [0.0], [0.2], [0.0], []

    def avanti(durata, f, cammina=0.0):
        t0, a0 = t[-1], angolo[-1]
        for k in range(1, int(durata * fs) + 1):
            s = k / fs
            t.append(t0 + s); angolo.append(a0 + f(s)); passo.append(cammina * np.sin(2 * np.pi * 1.9 * s))

    def recupero(durata):
        avanti(durata * 0.4, lambda s: 0.0)
        g = r.uniform(-0.5, 0.5)
        avanti(durata * 0.2, lambda s: g * np.sin(np.pi * s / (durata * 0.2)), cammina=0.15)
        avanti(durata * 0.4, lambda s: 0.0)

    recupero(riposo)
    for n, secondi, pausa in serie:
        inizio = t[-1]
        for k in range(n):
            T = secondi * r.uniform(0.94, 1.06) * (1 + 0.25 * max(0, k - n + 3) / 3)   # le ultime rallentano
            A = r.uniform(0.95, 1.05)
            avanti(T, lambda s: A * (1 - np.cos(2 * np.pi * min(s / T, 1))) / 2)
            if pausa and k == n // 2 - 1:
                avanti(pausa, lambda s: 0.0)
        vere.append((inizio, t[-1], n))
        recupero(riposo)
    t, a = np.array(t), np.array(angolo)
    x = np.stack([np.sin(a), np.full(len(a), 0.1), np.cos(a) + np.array(passo)], 1) + r.normal(0, rumore, (len(a), 3))
    return t, x, vere


class AnelloFinto:
    """Parla come un Colmi: stessi pacchetti, stessa somma di controllo, alla frequenza che gli si dà."""

    nome, indirizzo = "R02_TEST", "simulato"

    def __init__(self, campioni_hz=4.0, serie=((10, 3.0, 0),), perdita=0.0, seme=1, accelerometro=True):
        self.hz, self.perdita, self.accelerometro = campioni_hz, perdita, accelerometro
        self.t, self.x, self.vere = polso(serie, fs=100.0, seme=seme)
        self.r = np.random.default_rng(seme); self.grezzo = False

    def scrivi(self, p: bytes) -> list[bytes]:
        if not colmi.valido(p):
            return []
        if p[0] == 0x03:
            return [colmi.pacchetto(0x03, bytes([77, 0]))]
        if p[0] == 0x69:
            return [colmi.pacchetto(0x69, bytes([p[1], 0, 72 if p[1] == colmi.BATTITO else 97]))]
        if p[0] == 0xA1:
            self.grezzo = p[1] == 0x04
        return []

    def flusso(self):
        """(istante di arrivo, pacchetto) come li consegna il Bluetooth: un po' irregolari, qualcuno perso."""
        if not (self.grezzo and self.accelerometro):
            return
        for t in np.arange(0, self.t[-1], 1 / self.hz):
            if self.r.random() < self.perdita:
                continue
            x, y, z = (int(np.clip(np.interp(t, self.t, self.x[:, i]) * colmi.LSB_PER_G, -2048, 2047)) & 0xFFF for i in range(3))
            dati = bytes([0x03]) + b"".join(bytes([v >> 4, v & 15]) for v in (y, z, x))
            yield t + abs(self.r.normal(0, 0.01)), colmi.pacchetto(0xA1, dati)
