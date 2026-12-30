# Prove con i dispositivi veri

## 1. Oggi, con il solo iPhone (10 minuti)
1. Profilo → Anello e occhiali → **Prova senza dispositivi**: vedi il giro completo con un polso simulato. Non scrive niente nella scheda vera.
> Dalla 6.5 conta solo l'Apple Watch: "Prova una serie" e il conteggio con iPhone e anello non sono più nell'app.

2. **Prova una serie** → Dispositivo iPhone, telefono in una fascia sull'avambraccio o in mano. Premi Inizia, fermo 5 secondi, fai la serie contando a voce, fermo 5 secondi, Fine.

## 2. Quando arriva l'anello
1. Scollegalo da QRing (o togli il Bluetooth a QRing): parla con un solo dispositivo alla volta.
2. Dal PC, nella cartella `tools/sensori`, dopo `pip install -r requirements.txt`:
   - `python -m tempra_sensori.prova_anello cerca`
   - `python -m tempra_sensori.prova_anello sonda` → scrivi versione hardware, firmware e **campioni al secondo**.
3. Decidi dal numero: 8 o più bene, 4,5–8 sufficiente, 3–4,5 al limite, meno di 3 non usarlo per contare.
4. Dall'app: Cerca l'anello → sceglilo → "Conta con l'anello".
5. Non installare firmware modificati: prima serve la versione hardware esatta, e un errore non si ripara.

Niente anello con bilanciere, manubri pesanti, sbarra e maniglie strette: si prova con curl leggeri, alzate, cavi. Se stringe o fa male, si toglie.

## 3. Le serie di prova
Per ogni esercizio, 12 serie con le ripetizioni contate a voce:

| | 5 | 8 | 10 | 15 |
|---|---|---|---|---|
| normale | ✓ | ✓ | ✓ | ✓ |
| lento (4–5 s) | ✓ | ✓ | ✓ | ✓ |
| con pause (2 s a metà) | ✓ | ✓ | ✓ | ✓ |

Si comincia da curl, alzate laterali ed estensioni (i più facili), poi lat machine, row, chest press, stacco rumeno. Poi due allenamenti interi con il conteggio automatico, correggendo ogni serie sbagliata: lì si vedono le serie perse e quelle inventate.

Servono 20 serie per esercizio per dirlo affidabile: le 12 di prova più quelle corrette in allenamento.

## 4. Cosa imparano le correzioni
Il motore guarda lo scarto fra contate e vere nelle ultime 5 serie corrette dello stesso esercizio. Una correzione da sola non cambia niente, tre concordi spostano il conteggio di 1 (massimo 2). Sul dataset, dopo tre correzioni le serie esatte passano dal 62% al 65% (dal 57% al 63% alla frequenza dell'anello); una regola più veloce le peggiorava.

## 5. Analizzare le registrazioni
"Esporta le registrazioni" crea un CSV per prova (t, x, y, z) con accanto le etichette. Sul PC:
`python -m tempra_sensori.prova_anello conta registrazioni/FILE.csv`.
Le registrazioni sono dati personali: la cartella `registrazioni/` è esclusa da git e il repository è pubblico, non aggiungerle a mano.

## 6. Quando arrivano gli occhiali
1. `python -m tempra_sensori.prova_occhiali` a occhiali accesi e poi spenti: la riga che sparisce è la loro. Poi con `--indirizzo`: dice la famiglia.
2. Nell'app: "Scegli l'album delle foto" e indica l'album creato dalla loro app.
3. Cinque pasti: confronta piatto, grammi e calorie con quello che avresti scritto tu.
