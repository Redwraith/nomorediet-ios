"""python -m unittest discover -s tests   (dalla cartella tools/sensori, serve numpy)"""
import asyncio, contextlib, datetime as dt, io, json, os, sqlite3, sys, tempfile, unittest
from pathlib import Path
import numpy as np
RADICE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(RADICE))
from tempra_sensori import colmi, occhiali, prova_anello
from tempra_sensori.conteggio import Motore, Profilo, conta, quale, ricampiona, trova_serie
from tempra_sensori.registra import Registrazione
from tempra_sensori.simulatore import AnelloFinto, polso

SERIE = [(n, T, p) for n in (5, 8, 10, 15) for T, p in ((2.5, 0), (4.5, 0), (3.0, 2.5))]   # normali, lente, con pausa


class Conteggio(unittest.TestCase):
    def controlla(self, fs, tolleranza):
        for seme, (n, T, p) in enumerate(SERIE):
            t, x, _ = polso([(n, T, p)], fs=fs, seme=seme)
            s = trova_serie(t, x)
            self.assertEqual(len(s), 1, (fs, n, T, p))
            self.assertLessEqual(abs(s[0].ripetizioni - n), tolleranza, (fs, n, T, p))

    def test_serie_simulate_a_50_hz(self): self.controlla(50, 1)
    def test_serie_simulate_alla_frequenza_dell_anello_di_serie(self): self.controlla(4.17, 1)

    def test_pausa_a_meta_serie(self):
        for fs in (25, 4.17):
            for n in (8, 10, 15):
                for pausa in (1.5, 2.0):
                    for seme in range(5):
                        t, x, _ = polso([(n, 3.0, pausa)], fs=fs, seme=seme)
                        s = trova_serie(t, x)
                        self.assertEqual(len(s), 1, (fs, n, pausa, seme)); self.assertLessEqual(abs(s[0].ripetizioni - n), 1, (fs, n, pausa, seme))

    def test_allenamento_intero(self):
        t, x, vere = polso([(10, 3, 0), (8, 3, 0), (12, 2.5, 0)])
        s = trova_serie(t, x)
        self.assertEqual(len(s), 3)
        for a, (i, f, n) in zip(s, vere):
            self.assertLess(abs(a.inizio - i), 4); self.assertLess(abs(a.fine - f), 4); self.assertLessEqual(abs(a.ripetizioni - n), 1)

    def test_dal_vivo_uguale_a_tutto_insieme(self):
        t, x, _ = polso([(10, 3, 0), (8, 4, 0)])
        m, s = Motore(), []
        for k in range(0, len(t), 7): s += m.aggiungi(t[k:k + 7], x[k:k + 7])
        s += m.chiudi()
        self.assertEqual([(round(a.inizio, 2), a.ripetizioni) for a in s], [(round(a.inizio, 2), a.ripetizioni) for a in trova_serie(t, x)])

    def test_conteggio_provvisorio_durante_la_serie(self):
        t, x, vere = polso([(10, 3, 0)])
        m, visti = Motore(), []
        for k in range(0, len(t), 25):
            m.aggiungi(t[k:k + 25], x[k:k + 25])
            if vere[0][0] < t[k] < vere[0][1] and m.in_corso(): visti.append(m.in_corso().ripetizioni)
        self.assertTrue(visti); self.assertGreaterEqual(max(visti), 6); self.assertLessEqual(max(visti), 10)

    def test_riposo_camminata_e_gesti_non_sono_serie(self):
        t, x, _ = polso([], riposo=300)
        self.assertEqual(trova_serie(t, x), [])
        s = np.arange(0, 180, 1 / 25)                      # tre minuti di passi a 1,9 Hz con le braccia che oscillano
        a = 0.35 * np.sin(2 * np.pi * 0.95 * s)
        self.assertEqual(trova_serie(s, np.stack([np.sin(a), 0 * s, np.cos(a) + 0.15 * np.sin(2 * np.pi * 1.9 * s)], 1)), [])

    def test_camminata_lenta_con_le_braccia_che_oscillano(self):
        # il difetto: a passo lento un'oscillazione del braccio dura più di 1,25 s e sembrava una ripetizione
        from tempra_sensori.conteggio import Soglie
        t = np.arange(0, 90, 1 / 50)
        a, passo = 0.5 * np.sin(2 * np.pi * t / 1.4), 0.25 * np.sin(2 * np.pi * t / 0.7)
        x = np.stack([np.sin(a), 0 * t, np.cos(a) + passo], 1)
        self.assertTrue(trova_serie(t, x, Soglie(passi=9)))
        self.assertEqual(trova_serie(t, x), [])

    def test_l_orientamento_del_sensore_non_conta(self):
        t, x, _ = polso([(10, 3, 0)])
        q, _ = np.linalg.qr(np.random.default_rng(5).normal(size=(3, 3)))
        self.assertEqual(trova_serie(t, x @ q)[0].ripetizioni, trova_serie(t, x)[0].ripetizioni)

    def test_serie_delimitata_e_bilanciere(self):
        t, x, vere = polso([(8, 3, 0)])
        _, s = ricampiona(t, x, 25, vere[0][0], vere[0][1])
        self.assertLessEqual(abs(conta(s)[0] - 8), 1)
        # panca a 3 s: il polso non ruota, resta solo l'accelerazione del bilanciere
        t = np.arange(0, 84, 1 / 25); z = np.ones(len(t)); k = (t >= 30) & (t < 54)
        z[k] += 0.25 * (2 * np.pi / 3) ** 2 * np.cos(2 * np.pi * (t[k] - 30) / 3) / 9.81
        x = np.stack([0 * z, 0 * z, z], 1) + np.random.default_rng(1).normal(0, 0.015, (len(t), 3))
        self.assertLessEqual(abs(trova_serie(t, x)[0].ripetizioni - 8), 1)

    def test_quale_esercizio(self):
        a, b = (1, 0, 0), (0, 1, 0)
        self.assertEqual(quale(a, {}, "x"), "x")
        self.assertEqual(quale(a, {"a": [a], "b": [b]}, "b"), "a")
        self.assertEqual(quale(a, {"a": [a]}, "nuovo"), "a"); self.assertEqual(quale(b, {"a": [a]}, "nuovo"), "nuovo")
        self.assertEqual(quale((.5, .5, 0), {"a": [a], "b": [b]}, "b"), "b")

    def test_profilo(self):
        p = Profilo(0); p.correggi(8, 9)
        self.assertEqual(p.applica(8), 8)                  # una correzione da sola non sposta niente
        p.correggi(9, 10); p.correggi(7, 8)
        self.assertEqual(p.applica(8), 9)
        for _ in range(5): p.correggi(5, 12)
        self.assertEqual(p.scarto, 2)                      # oltre due non è uno scarto
        q = Profilo(1); self.assertEqual(q.applica(8), 9); q.correggi(8, 8); self.assertEqual(q.applica(8), 9)
        for _ in range(3): q.correggi(8, 8)
        self.assertEqual(q.applica(8), 8)


class Anello(unittest.TestCase):
    def test_pacchetti_di_un_r02_vero(self):
        # dalla registrazione pubblica di edgeimpulse/example-data-collection-colmi-r02
        # anello fermo: il modulo dev'essere la gravità (la fonte legge Z con il segno sbagliato e ottiene 3,7 g)
        for esadecimale, (x, y, z) in {"a10312030b0d170400000000000000ec": (372, 291, 189), "a103110a0b01160800000000000000e9": (360, 282, 177)}.items():
            a = colmi.leggi(bytes.fromhex(esadecimale))
            self.assertEqual((a.x * 512, a.y * 512, a.z * 512), (x, y, z))
            self.assertAlmostEqual((a.x ** 2 + a.y ** 2 + a.z ** 2) ** 0.5, 1, delta=0.05)

    def test_comandi(self):
        self.assertEqual(colmi.batteria().hex(), "03" + "00" * 14 + "03")
        self.assertEqual(colmi.grezzo(True).hex(), "a104" + "00" * 13 + "a5")
        self.assertEqual(len(colmi.imposta_ora(dt.datetime.now())), 16)
        self.assertRaises(ValueError, colmi.pacchetto, 1, b"x" * 15)

    def test_letture(self):
        p = colmi.pacchetto
        self.assertEqual(colmi.leggi(p(0x03, bytes([64, 1]))), colmi.Batteria(64, True))
        self.assertEqual(colmi.leggi(p(0x69, bytes([1, 0, 72]))), colmi.Misura(colmi.BATTITO, 72, 0))
        self.assertEqual(colmi.leggi(p(0x43, bytes([0x26, 0x12, 0x20, 40, 0, 1, 10, 0, 200, 1, 44, 1]))), colmi.Passi(dt.date(2026, 12, 20), 40, 456, 10, 300))
        self.assertIsNone(colmi.leggi(p(0x43, b"\xff")))
        rotto = bytearray(p(0x03, bytes([64]))); rotto[1] = 65
        self.assertIsNone(colmi.leggi(bytes(rotto))); self.assertIsNone(colmi.leggi(b"")); self.assertIsNone(colmi.leggi(b"\x03" * 5))

    def test_storico_battito(self):
        s = colmi.StoricoBattito(); p = colmi.pacchetto
        self.assertIsNone(s.aggiungi(p(0x15, bytes([0, 3, 5]))))
        self.assertIsNone(s.aggiungi(p(0x15, bytes([1]) + (1_700_000_000).to_bytes(4, "little") + bytes([60, 0, 62]))))
        v = s.aggiungi(p(0x15, bytes([2, 70])))
        self.assertEqual(v[:2], [(1_700_000_000, 60), (1_700_000_600, 62)]); self.assertIn((1_700_000_000 + 9 * 300, 70), v)

    def test_sonno_in_due_pezzi(self):
        notte = bytes([0]) + bytes([10]) + (1410).to_bytes(2, "little") + (390).to_bytes(2, "little") + bytes([2, 60, 3, 45, 4, 20])
        corpo = bytes([1]) + notte
        m = b"\xbc\x27" + len(corpo).to_bytes(2, "little") + b"\0\0" + corpo
        s = colmi.Sonno(); self.assertIsNone(s.aggiungi(m[:9]))
        self.assertEqual(s.aggiungi(m[9:]), [colmi.Notte(0, 1410, 390, (("leggero", 60), ("profondo", 45), ("rem", 20)))])

    def test_anello_finto_dal_pacchetto_alla_serie(self):
        a = AnelloFinto(4.17, serie=((10, 3, 0), (8, 3, 0)), perdita=0.03)
        self.assertEqual(list(a.flusso()), [])                  # senza il comando non manda niente
        a.scrivi(colmi.grezzo(True))
        r = Registrazione("colmi")
        for t, p in a.flusso():
            v = colmi.leggi(p); r.aggiungi(t, v.x, v.y, v.z)
        self.assertAlmostEqual(r.frequenza()["hz"], 4.05, delta=0.2)
        s = trova_serie(r.t, r.xyz)
        self.assertEqual(len(s), 2); self.assertTrue(all(abs(q.ripetizioni - n) <= 1 for q, n in zip(s, (10, 8))))

    def test_strumento_senza_anello(self):
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(io.StringIO()) as o:
            fai = lambda *a: asyncio.run(prova_anello.principale(argomenti(*a)))
            fai("sonda"); fai("registra", d)
            f = next(Path(d).glob("*.csv")); fai("conta", d, str(f))
        self.assertIn("al limite", o.getvalue()); self.assertIn("serie", o.getvalue())


def argomenti(azione, cartella="", file=None):
    import argparse
    return argparse.Namespace(azione=azione, file=file, indirizzo=None, finto=True, secondi=999, esercizio="Curl", ripetizioni=10, modo="normale", cartella=cartella, formato="csv", delimitata=False)


class Registrazioni(unittest.TestCase):
    def test_csv_json_sqlite(self):
        r = Registrazione("colmi", "Curl", "2026-12-28T18:00:00+01:00", etichette=[dict(ripetizioni=10)])
        for i in range(20): r.aggiungi(i / 4, 0.1, 0.2, 1 - i / 100)
        with tempfile.TemporaryDirectory() as d:
            for e in (".csv", ".json"):
                b = Registrazione.carica(r.salva(Path(d) / ("a" + e)))
                self.assertEqual((b.t, b.xyz, b.etichette, b.esercizio), (r.t, r.xyz, r.etichette, "Curl"))
            f = r.salva(Path(d) / "a.sqlite"); r.salva(f)
            c = sqlite3.connect(f)
            self.assertEqual(c.execute("select count(*) from campione").fetchone()[0], 40)
            self.assertEqual(c.execute("select count(*) from sessione").fetchone()[0], 2); c.close()


class Occhiali(unittest.TestCase):
    def test_famiglia(self):
        self.assertEqual(occhiali.famiglia([occhiali.DPVR["servizio"].upper()]), "dpvr")
        self.assertEqual(occhiali.famiglia([occhiali.HEYCYAN["servizio"]]), "heycyan"); self.assertIsNone(occhiali.famiglia(["180f"]))

    def test_comandi_dpvr(self):
        self.assertEqual(occhiali.dpvr_comando(0x22, b"\x31").hex(), "ab5500032231" + "53")
        for c in occhiali.VIETATI: self.assertRaises(ValueError, occhiali.dpvr_comando, c)
        self.assertEqual(occhiali.dpvr_leggi(bytes.fromhex("ac5500032201" + "23")), (0x22, b"\x01"))
        self.assertIsNone(occhiali.dpvr_leggi(bytes.fromhex("ac550003220124")))

    def pezzo(self, tipo, corpo):
        p = bytes([tipo]) + corpo
        return b"\x52\x58" + (len(p) + 1).to_bytes(2, "big") + p + bytes([sum(p) & 255]) + b"\x58\x52"

    def test_anteprima(self):
        self.assertEqual(self.pezzo(0x97, bytes.fromhex("00003f5802")).hex(), "52580007970000" + "3f58023058" + "52")   # esempio della specifica
        j = b"\xff\xd8" + bytes(range(256)) * 3 + b"\xff\xd9"
        pezzi = [self.pezzo(0x97, len(j).to_bytes(4, "big") + b"\1")] + [self.pezzo(0x98, i.to_bytes(4, "big") + j[i:i + 496]) for i in range(0, len(j), 496)]
        fine = self.pezzo(0x99, b"\0")
        a = occhiali.Anteprima(); self.assertTrue(all(a.aggiungi(p) is None for p in pezzi)); self.assertEqual(a.aggiungi(fine), j)
        for p in pezzi[:-1]: a.aggiungi(p)
        self.assertIsNone(a.aggiungi(fine))                                    # un pezzo perso: niente foto a metà

    def test_elenco(self):
        x = "<LIST><File><NAME>a.JPG</NAME><FPATH>A:\\DCIM\\100HUNTI\\a.JPG</FPATH></File><File><FPATH>A:\\DCIM\\v.MP4</FPATH></File></LIST><a href=\"http://altro/x.jpg\"><a href=\"../x.jpg\">"
        self.assertEqual(occhiali.elenco_http(x), ["a.JPG", "/DCIM/100HUNTI/a.JPG"])


class Vettori(unittest.TestCase):
    def test_i_vettori_per_swift_sono_aggiornati(self):
        import genera_vettori
        self.assertEqual(json.loads(genera_vettori.FILE.read_text(encoding="utf-8")), json.loads(json.dumps(genera_vettori.vettori())))


if __name__ == "__main__":
    unittest.main()
