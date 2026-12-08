# Prompt: test e analisi di Tempra sull'iPhone

Incollalo in Claude Code aperto nella cartella `nomorediet-ios`, con l'iPhone sulla stessa Wi-Fi del PC.

---

Usa la skill `iphone-control` e prova Tempra sul mio iPhone via Wi-Fi, poi analizzala e proponi modifiche.

**Preparazione**
1. `python scripts/iphone/wda.py up`. Se stampa BLOCKED fermati e dimmi il motivo (codice di sblocco, WebDriverAgent scaduto da reinstallare con Sideloadly, Wi-Fi).
2. `launch tempra`, poi `app` per confermare che Tempra è in primo piano.
3. Salva ogni screenshot in `iphone-runs/<data>-test-tempra/`, con nomi numerati e parlanti.

**Giro di prova (solo lettura, non salvare niente)**
Per ogni tab (`tab-oggi`, `tab-progressi`, `tab-allenamento`, `tab-coach`, `tab-profilo`):
- `tap-el`, poi `shot`, poi `els`. Scorri fino in fondo con `swipe` e fai uno screenshot per ogni schermata.
- Annota: tempo percepito di apertura, testi tagliati o sovrapposti, contrasto, pulsanti senza nome di accessibilità, numeri incoerenti (calorie, macro, peso, serie), stati vuoti poco chiari.

**Flussi da provare, fermandoti prima di salvare**
1. Oggi: scrivi in `say-meal-text` "80 g di pasta al pomodoro e una mela" e tocca `say-meal-send`. Controlla alimenti, grammi e kcal. Poi tocca "Annulla l'ultimo inserimento".
2. Allenamento: scrivi in `say-workout-text` "panca 60 kg 4x8, lat machine 45 kg 3 serie da 12" e tocca `say-workout-send`. Verifica che "Ho capito:" mostri 2 esercizi con i numeri giusti, poi tocca **Annulla** (non Salva).
3. Allenamento: prova anche una frase libera ("ho fatto quattro serie di squat con ottanta chili da sei") e una sbagliata ("ciao come va"). La seconda non deve proporre serie.
4. Allenamento: `workout-start`, guarda una scheda esercizio, avvia e ferma il timer di recupero.
5. Coach: fai una domanda e leggi la risposta. Non inviare dati personali.

**Regole**
- Mai toccare Salva, Elimina, Condividi, Esci o i permessi di Salute senza il mio sì in chat.
- Mai inserire codici o password.
- Un exit code 0 non è una prova: dopo ogni passo importante guarda lo screenshot.
- Alla fine lascia l'app sulla tab Oggi.

**Analisi e proposte**
Leggi il codice in `ios/Piatto` solo per le schermate dove hai trovato un problema. Poi scrivimi:
1. **Bug** trovati, ognuno con lo screenshot di prova, il passo per riprodurlo e il file:riga probabile.
2. **Problemi di usabilità** in ordine di impatto (quante volte al giorno li incontro).
3. **5–10 modifiche proposte**, ognuna con: cosa cambia, perché, sforzo (S/M/L), file coinvolti.
4. Cosa non hai potuto verificare e perché.

Non modificare il codice: aspetta che io scelga le modifiche.
