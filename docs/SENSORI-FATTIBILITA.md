# Contare le ripetizioni da solo: cosa si può fare davvero

20 dicembre 2026. Distingue tre cose: **misurato** (da noi, su dati reali di altre persone), **documentato** (da altri, con fonte), **da verificare** (nessun dato). Su Simone e sui suoi dispositivi non è ancora stato misurato niente: l'anello e gli occhiali non ci sono.

## In breve

- Contare è facile se si sa quando la serie inizia e finisce: **97,9%** delle serie entro ±1 (86,5% esatte).
- Farlo da solo in un allenamento intero è più difficile: **85,1%** delle serie trovate e contate entro ±1. Circa 1 serie su 7 va corretta, e ogni ora compaiono 1,6 serie inventate.
- Quando il motore dice "certezza alta" (22% delle serie trovate) non ha mai sbagliato di più di 1 (118 serie). Per questo solo quelle si confermano da sole; le altre restano con un "?".
- L'anello di serie manda **4,17 campioni al secondo**, non 25. Basta per serie lente e controllate (**80,2%**), poco per quelle veloci.
- In metà della scheda le mani stanno ferme (leg press, leg curl, leg extension, adductor, abductor: 11 caselle su 28). Lì nessun anello o orologio può contare: servono la fotocamera, il telefono sul pacco pesi o il pulsante.

## Come è stato misurato

[MM-Fit](https://mmfit.github.io): 21 allenamenti con uno smartwatch per polso, ripetizioni contate a mano. Soglie scelte su 10 allenamenti, risultati sugli altri 11 (576 serie, 14,2 ore di registrazione sommando i due polsi). Il motore riceve i dati un secondo alla volta, come dal vivo, e non sa quante ripetizioni prevede la scheda. Si ripete con `tools/sensori/valuta_mmfit.py`; numeri completi in [misure/conteggio-mmfit.json](misure/conteggio-mmfit.json).

Limiti da sapere:
- quasi tutte le serie del dataset sono da 10: un contatore finto che risponde sempre 10 sembrerebbe ottimo. Controprova: tagliando ogni serie in un punto a caso e sommando i due conteggi, il totale resta entro ±1 nel 96,4% dei casi, quindi il motore conta davvero;
- ritmo intorno a 2 s a ripetizione, carichi leggeri, niente cedimento. A cedimento il movimento si deforma: aspettati risultati peggiori;
- gli 11 allenamenti di prova sono stati riletti cinque volte mentre correggevo tre difetti (polso quasi fermo, pausa a metà serie, regola di apprendimento), sempre decidendo sugli altri 10. Il totale è rimasto fra 84,4% e 85,1%;
- la pausa a metà serie nel dataset quasi non c'è: funziona in simulazione (2 s di pausa: entro ±1 in tutte le 240 prove), va confermata dal vivo.


### Camminare non è una serie (30/12/2026)

Misurato su [WISDM](https://archive.ics.uci.edu/dataset/507) (orologio al polso, 51 persone, tre minuti per attività): lì ogni serie trovata è un errore. Soglie scelte sulle persone pari, risultati sulle 25 dispari. Si ripete con `tools/sensori/valuta_passi.py` o con il workflow "Misura del conteggio".

| Serie inventate all'ora | prima | adesso |
|---|---|---|
| cammina | 6,2 (6 persone su 25) | 0 (nessuna) |
| corre | 18,3 | 3,1 |
| scale | 32,4 | 15,0 |

Costo, sugli 11 allenamenti di prova di MM-Fit: serie trovate dal 92,9% al 90,1%; il conteggio di quelle trovate non cambia (±1: 91,6% e 90,8%). Sull'orologio il resto lo fa il pulsante: fuori da "Inizia" e "Fine" non si conta niente.

## Quanti campioni al secondo servono

| Campioni/s | Serie trovate e giuste entro ±1 | Con inizio e fine noti |
|---|---|---|
| 100 | 84,7% | 97,4% |
| 25 | 85,1% | 97,9% |
| 8 | 82,5% | 97,2% |
| 5 | 80,6% | 96,7% |
| **4,17 (anello di serie)** | **80,2%** | **96,2%** |
| 2 | 61,5% | 82,3% |
| 1 | 29,9% | 42,5% |

L'idea che servano 25 Hz non è confermata: sopra 8 non cambia quasi niente. Sotto 3 il conteggio non è utilizzabile.

Il valore di 4,17 viene dagli orari di una [registrazione pubblica di un R02 vero](https://github.com/edgeimpulse/example-data-collection-colmi-r02) (un pacchetto ogni 240 ms). È breve e riguarda una sola unità: altri progetti parlano di circa 1 al secondo. **Il primo test sull'anello è misurare questo numero.**

## Esercizio per esercizio, dal polso

"Da solo" = serie trovate e contate entro ±1, su tutte quelle fatte.

| Esercizio | Da solo a 25/s | Da solo a 4,17/s | Con inizio e fine noti (25/s) | Giudizio |
|---|---|---|---|---|
| Alzate laterali | 96% | 96% | 96% | supportato |
| Lento avanti (manubri) | 95% | 90% | 98% | supportato |
| Crunch (misurato sui sit-up) | 91% | 89% | 100% | supportato |
| Curl bicipiti (alternati) | 88% | 88% | 100% | supportato |
| Rematore (manubri) | 88% | 83% | 100% | supportato |
| Estensioni tricipiti | 86% | 82% | 100% | supportato |
| Squat | 86% | 80% | 100% | supportato, con errori |
| Push-up | 67% | 52% | 86% | parziale: spesso serie perse, la mano è ferma a terra |
| Affondi | 71% | 65% | 100% | parziale: solo con inizio e fine dati dal pulsante |
| Panca piana, stacco, trazioni, lat machine, pulley, dip | – | – | – | da verificare: la mano si muove, ma il dataset non li ha |
| Leg press | – | – | – | non dal polso: mani ferme |
| Plank | – | – | – | non ha ripetizioni: solo durata |

Con il bilanciere il polso quasi non ruota e resta solo l'accelerazione: a 3 s per ripetizione circa 0,06 g, contro 0,5 e più di un curl. In simulazione la panca a 3 s si conta, a 4 s dipende dall'escursione, a 5 s no. Va provato dal vivo.

Nella tua scheda: 17 caselle su 28 hanno la mano in movimento (Giorno 1 e 3 intere, più lo stacco rumeno). Il Giorno 2 è tutto a mani ferme.

## Su quale esercizio va scritta la serie

L'ordine della scheda non basta: in un jump set una serie persa sposterebbe tutte le successive sull'esercizio sbagliato. Come è orientata la mano in media distingue i due esercizi, anche alla frequenza dell'anello (11 allenamenti di prova, tutte le coppie di esercizi):

| Situazione | A 25/s | A 4,17/s |
|---|---|---|
| L'ordine è giusto: resta giusto | 99,9% | 99,6% |
| L'ordine è sfasato: viene raddrizzato | 98,0% | 96,8% |
| Primo giro, esercizio mai visto: non viene scambiato | 97,9% | 98,2% |
| Primo giro, esercizio già visto che la scheda non aspettava: riconosciuto | 80,5% | 80,3% |

Vale dentro la stessa seduta: se l'anello gira sul dito il riferimento cambia. Due esercizi con la mano uguale e vicini nella scheda restano un caso difficile: si toccano e si spostano.

## Quale dispositivo

| | Pro | Contro | Giudizio |
|---|---|---|---|
| **Anello Colmi, firmware di serie** | economico, senza cloud, schermo bloccato | 4,17/s; batteria da 17 mAh; con bilanciere e manubri può ferire il dito e rompersi | utile come prova e per battito e sonno; al limite per contare |
| **Anello con firmware modificato** | 50/s e oltre ([atc1441](https://github.com/atc1441/ATC_RF03_Ring)) | vale per un solo chip (BlueX RF03); con lo stesso nome "R02" si vendono anelli con chip diverso e il firmware sbagliato lo rende inutilizzabile | no, finché non si conosce la versione hardware esatta. Il guadagno atteso è di circa 5 punti |
| **Apple Watch** | 50–100/s, niente sotto l'impugnatura, già al polso | serve un'app per l'orologio. SideStore, AltStore e Sideloadly la tolgono o non la firmano; da Windows con Apple ID gratuito c'è [un solo resoconto riuscito](https://github.com/pookjw/HermesEnabler/issues/54), con una versione modificata di iloader, senza conferme. Con l'account sviluppatore a pagamento e TestFlight si installa da sola insieme a quella dell'iPhone | il candidato migliore: prima si decide come installarla |
| **iPhone in tasca o sul pacco pesi** | già pronto, vede anche gambe e macchine | iOS ferma il sensore a schermo bloccato; va spostato a mano | utile da subito per i dati e per le macchine |
| **Fotocamera iPhone** | vede anche leg press e leg curl | inquadratura fissa, una persona sola, batteria | già nell'app: la propone dove le mani sono ferme. Precisione mai misurata |
| **Occhiali DPVR** | foto dei pasti | non danno un flusso video all'iPhone e guardano dove guardi tu, non te stesso | non per contare |

Uno studio di dicembre 2026 ([arXiv 2612.11464](https://arxiv.org/abs/2612.11464)) arriva alla stessa conclusione: ottimi numeri sulle serie ritagliate, pochissime sedute intere senza errori. Il problema aperto sono inizio, fine e pause, non il conteggio.

**Consiglio:** prima di spendere altro, usa l'iPhone per raccogliere serie vere (sezione "Prova una serie"). Se compri l'anello, chiedi la versione hardware e trattalo come un esperimento.

## Occhiali DPVR G6

Il protocollo del G6 non è pubblico e non l'ho verificato. Documentato su modelli vicini:
- **[DPVR G5](https://github.com/wetty-serial/dpvr-link)**: via Bluetooth arriva un'anteprima 368×480 (circa 16 KB); la foto intera passa da Wi-Fi Direct, che iOS non offre alle app;
- **[famiglia HeyCyan](https://github.com/josephsamela/heycyan-python)**: foto intera da una rete Wi-Fi creata dagli occhiali. Collegarcisi da solo richiede un'autorizzazione Apple di cui non ho conferma per gli account gratuiti.

La strada che funziona comunque: l'app degli occhiali salva le foto nell'iPhone, Tempra prende quelle nuove dall'album. Appena arrivano, `prova_occhiali` dice a quale famiglia appartengono e se conviene il collegamento diretto.

## Quando potremo dire "affidabile"

Mai in generale: per un esercizio alla volta, su questo telefono, con **almeno 20 serie controllate, il 95% entro ±1 e nessun errore oltre 2**. È la regola scritta nell'app ("Quanto è preciso"); fino ad allora ogni serie incerta resta da confermare.
