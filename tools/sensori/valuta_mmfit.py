"""Misura il motore su MM-Fit (https://mmfit.github.io): accelerometro da polso, ripetizioni contate a mano.

I dati non sono nel repository. Cartella con i file wNN_sw_l_acc.npy, wNN_sw_r_acc.npy, wNN_labels.csv:
    python valuta_mmfit.py CARTELLA --insieme prova --hz 100 25 8 5 4 2 1
Messa a punto e prova sono allenamenti diversi: le soglie sono state scelte solo sui primi.
"""
import argparse, csv, itertools, json, multiprocessing as mp, os, sys
from collections import Counter, defaultdict
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tempra_sensori.conteggio import Motore, Profilo, conta, quale, ricampiona, FS

MESSA_A_PUNTO = [1, 2, 3, 4, 6, 7, 8, 16, 17, 18]
PROVA = [0, 5, 9, 10, 11, 12, 13, 14, 15, 19, 20]
NOMI = {"squats": "squat", "pushups": "push-up", "dumbbell_shoulder_press": "lento avanti manubri", "lunges": "affondi", "dumbbell_rows": "rematore manubri",
        "situps": "sit-up (crunch)", "tricep_extensions": "estensioni tricipiti", "bicep_curls": "curl alternati", "lateral_shoulder_raises": "alzate laterali",
        "jumping_jacks": "jumping jack"}
FUORI = {"jumping jack"}   # 1 s a ripetizione come il passo: non è nella scheda e il motore lo esclude apposta


def carica(cartella, w, lato, hz):
    a = np.load(os.path.join(cartella, f"w{w:02}_sw_{lato}_acc.npy"), allow_pickle=False)
    fotogrammi, t, x = a[:, 0], (a[:, 1] - a[0, 1]) / 1000, a[:, 2:] / 9.81
    vere = []
    for i0, i1, n, nome in csv.reader(open(os.path.join(cartella, f"w{w:02}_labels.csv"))):
        i, j = np.searchsorted(fotogrammi, [int(i0), int(i1)])
        nome = NOMI[nome]
        # nei curl alternati ogni polso vede solo il suo braccio
        vere.append((t[i], t[min(j, len(t) - 1)], int(n) // 2 if nome == "curl alternati" else int(n), nome))
    if hz < 100:
        t, x = ricampiona(t, x, hz)
        x = np.round(np.clip(x, -4, 4) * 512) / 512   # ±4 g a 12 bit, come l'accelerometro dell'anello
    return t, x, vere


def un_polso(a):
    cartella, w, lato, hz = a
    t, x, vere = carica(cartella, w, lato, hz)
    delimitate = []
    for i, f, n, e in vere:
        _, s = ricampiona(t, x, FS, i, f)
        if len(s) > 50:
            c, _, _ = conta(s)
            # tagliando la serie in un punto a caso le due parti devono ridare il totale
            k = int(len(s) * np.random.default_rng(int(i * 10)).uniform(0.35, 0.65))
            delimitate.append((e, n, c, conta(s[:k])[0] + conta(s[k:])[0]))
    m, trovate = Motore(), []
    for k in range(0, len(t), max(1, int(hz))):          # un secondo alla volta, come arriverebbe dal vivo
        trovate += m.aggiungi(t[k:k + max(1, int(hz))], x[k:k + max(1, int(hz))])
    trovate += m.chiudi()
    t0, usate, libere, viste = t[0], set(), [], []
    for i, f, n, e in vere:
        i, f = i - t0, f - t0
        sopra = [(min(f, s.fine) - max(i, s.inizio), k) for k, s in enumerate(trovate)]
        sopra = [c for c in sopra if c[0] > 0.5 * (f - i)]
        if sopra:
            k = max(sopra)[1]
            usate.add(k)
            s = trovate[k]
            libere.append((e, n, s.ripetizioni, s.confidenza))
            viste.append((e, s.orientamento))
        else:
            libere.append((e, n, None, None))
    inventate = sum(1 for k, s in enumerate(trovate) if k not in usate and not any(min(f - t0, s.fine) > max(i - t0, s.inizio) for i, f, _, _ in vere))
    return delimitate, libere, inventate, (t[-1] - t[0]) / 3600, viste


def riga(coppie):
    d = np.array([abs(a - b) for a, b in coppie])
    return dict(n=len(d), esatte=float((d == 0).mean()), entro1=float((d <= 1).mean()), errore_medio=float(d.mean()), errore_massimo=int(d.max())) if len(d) else dict(n=0)


def misura(cartella, insieme, hz, profili, pool):
    parti = pool.map(un_polso, [(cartella, w, l, hz) for w in insieme for l in "lr"])
    out = dict(hz=hz, per_esercizio={})
    D, L = [r for p in parti for r in p[0] if r[0] not in FUORI], [r for p in parti for r in p[1] if r[0] not in FUORI]
    out["delimitata"] = riga([(n, c) for _, n, c, _ in D])
    out["tagliata_in_due"] = riga([(n, c) for _, n, _, c in D])
    T = [r for r in L if r[2] is not None]
    corr = lambda e, c: Profilo(profili.get(e, 0)).applica(c)
    out["automatica"] = dict(serie=len(L), trovate=len(T) / len(L), grezzo=riga([(n, c) for _, n, c, _ in T]), con_profilo=riga([(n, corr(e, c)) for e, n, c, _ in T]),
                             inventate_ora=sum(p[2] for p in parti) / sum(p[3] for p in parti), ore=sum(p[3] for p in parti))
    out["automatica"]["buone_su_tutte"] = sum(abs(n - corr(e, c)) <= 1 for e, n, c, _ in T) / len(L)
    for conf in ("alta", "media", "bassa"):
        out["automatica"]["confidenza_" + conf] = riga([(n, corr(e, c)) for e, n, c, q in T if q == conf])
    # correzioni in fila, allenamento dopo allenamento, partendo da zero: come se fosse una persona sola (sono di più,
    # quindi il guadagno vero su una persona può essere diverso)
    prima, dopo, pr = [], [], {}
    for p in parti:
        for e, n, c, _ in p[1]:
            if e in FUORI or c is None: continue
            q = pr.setdefault(e, Profilo(0))
            if len(q.scarti) >= 3: prima.append((n, c)); dopo.append((n, q.applica(c)))
            q.correggi(c, n)
    out["dopo_correzioni"] = dict(prima=riga(prima), dopo=riga(dopo))
    # quale dei due esercizi di un jump set: con l'ordine della scheda giusto, e con l'ordine sfasato di una serie
    Q = dict(ordine_giusto=[], ordine_sfasato=[], secondo_non_ancora_visto=[], primo_giro_giusto=[])
    for p in parti:
        v = [q for q in p[4] if q[0] not in FUORI]
        for a, b in itertools.combinations(sorted({q[0] for q in v}), 2):
            visti = {a: [], b: []}
            for e, o in (q for q in v if q[0] in visti):
                altro = b if e == a else a
                if visti[a] and visti[b]:
                    Q["ordine_giusto"].append(quale(o, visti, e) == e); Q["ordine_sfasato"].append(quale(o, visti, altro) == e)
                elif visti[e]:
                    Q["secondo_non_ancora_visto"].append(quale(o, visti, altro) == e)
                elif visti[altro]:
                    Q["primo_giro_giusto"].append(quale(o, visti, e) == e)
                visti[e].append(o)
    out["esercizio"] = {k: dict(n=len(x), giusto=float(np.mean(x))) for k, x in Q.items()}
    for e in sorted({r[0] for r in L}):
        le = [r for r in L if r[0] == e]; te = [r for r in le if r[2] is not None]
        out["per_esercizio"][e] = dict(delimitata=riga([(n, c) for x, n, c, _ in D if x == e]), trovate=len(te) / len(le), automatica=riga([(n, corr(e, c)) for _, n, c, _ in te]))
    out["_scarti"] = {e: Counter(n - c for x, n, c, _ in T if x == e) for e in {r[0] for r in T}}
    return out


def stampa(o):
    f = lambda r: f"esatte {r['esatte']:5.1%}  ±1 {r['entro1']:5.1%}  errore medio {r['errore_medio']:.2f}  massimo {r['errore_massimo']}  (n={r['n']})" if r["n"] else "-"
    a = o["automatica"]
    print(f"\n=== {o['hz']} Hz\nserie delimitata      {f(o['delimitata'])}\nstessa, in due pezzi  {f(o['tagliata_in_due'])}")
    print(f"automatica: trovate {a['trovate']:.1%} di {a['serie']}, inventate {a['inventate_ora']:.1f}/h\n  grezzo       {f(a['grezzo'])}\n  con profilo  {f(a['con_profilo'])}\n  trovate e giuste entro 1, su tutte: {a['buone_su_tutte']:.1%}")
    for c in ("alta", "media", "bassa"): print(f"  confidenza {c:6} {f(a['confidenza_' + c])}")
    print("  quale esercizio:", {k: f"{x['giusto']:.1%} di {x['n']}" for k, x in o["esercizio"].items()})
    print(f"  dopo 3 correzioni, senza profilo: prima {f(o['dopo_correzioni']['prima'])}\n                                   dopo  {f(o['dopo_correzioni']['dopo'])}")


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser(); ap.add_argument("cartella"); ap.add_argument("--insieme", choices=["messa_a_punto", "prova"], default="prova")
    ap.add_argument("--hz", nargs="+", type=float, default=[25]); ap.add_argument("--json"); ap.add_argument("--profili", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "profili.json"))
    ap.add_argument("--scrivi-profili", action="store_true", help="scarto medio per esercizio, solo dalla messa a punto")
    a = ap.parse_args()
    profili = json.load(open(a.profili, encoding="utf-8")) if os.path.exists(a.profili) and not a.scrivi_profili else {}
    tutti = []
    with mp.Pool(max(1, min(6, (os.cpu_count() or 2) - 2))) as pool:
        for hz in a.hz:
            o = misura(a.cartella, MESSA_A_PUNTO if a.insieme == "messa_a_punto" else PROVA, hz, profili, pool); stampa(o)
            if a.scrivi_profili:
                assert a.insieme == "messa_a_punto"
                json.dump({e: int(sorted(c.elements())[sum(c.values()) // 2]) for e, c in o["_scarti"].items()}, open(a.profili, "w", encoding="utf-8"), ensure_ascii=False, indent=1, sort_keys=True)
            if hz == a.hz[0]:
                for e, r in o["per_esercizio"].items():
                    d, q = r["delimitata"], r["automatica"]
                    print(f"  {e:24} delimitata ±1 {d['entro1']:4.0%} max {d['errore_massimo']} | trovate {r['trovate']:4.0%} esatte {q['esatte']:4.0%} ±1 {q['entro1']:4.0%} max {q['errore_massimo']}")
            o.pop("_scarti"); tutti.append(o)
    if a.json: json.dump(tutti, open(a.json, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
