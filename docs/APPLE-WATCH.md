# Tempra per Apple Watch

L'orologio mostra la scheda di oggi, conta le ripetizioni, fa partire il recupero e scrive le serie nel diario dell'iPhone.

## Come si usa

1. Apri Tempra sull'orologio e premi **Inizia** (oppure "Conta con l'Apple Watch" nella seduta sull'iPhone).
2. Fai la serie. Il numero grande sale da solo dalla quarta ripetizione circa. Premi **Fatta**, oppure non premere niente: circa 12 secondi dopo l'ultima ripetizione la serie si scrive da sola, con una vibrazione.
3. Nel jump set passa subito all'altro esercizio; finito il giro parte il recupero, con una vibrazione alla fine.
4. Peso e ripetizioni si cambiano con la corona, dopo aver toccato il numero. L'ultima serie si corregge toccandola: le correzioni insegnano il conteggio.
5. Verso destra: "Cambia esercizio" e "Fine allenamento".

Leg press, leg curl, leg extension, adductor, abductor e calf: le mani stanno ferme e dal polso non si vede niente. Le ripetizioni si scrivono con la corona. I numeri sulla precisione sono in [SENSORI-FATTIBILITA.md](SENSORI-FATTIBILITA.md).

Se l'iPhone è nell'armadietto le serie restano sull'orologio e arrivano dopo, in ordine e una volta sola.

## Come si installa

L'app per l'orologio non è dentro l'ipa di Impactor, che non sa firmarla. Il file completo è `Tempra-con-Watch.ipa`, nella release [`tempra-watch`](https://github.com/Redwraith/nomorediet-ios/releases/tag/tempra-watch).

| Strada | Costo | Rinnovo | Note |
|---|---|---|---|
| [WatchBridge](https://github.com/AdminZachary/WatchBridge) su Windows | gratis | ogni 7 giorni, dal PC | Progetto della comunità, eseguibile non firmato. Firma l'orologio senza HealthKit: niente battito, calorie e anelli, il conteggio usa la sessione prolungata (fino a un'ora) |
| Xcode su un Mac | gratis | ogni 7 giorni | Completa |
| Apple Developer + TestFlight | 99 € l'anno | ogni 90 giorni una nuova build | Completa. Il codice dell'account cambia: per l'iPhone è un'altra app, i dati vanno trasferiti |

WatchBridge usa lo stesso identificativo di Impactor (`app.piatto.ios.<TEAM>`), quindi aggiorna l'app che c'è già. Da quel momento va rinnovata con WatchBridge: Impactor rimetterebbe la versione senza orologio.

## Com'è fatta

- `ios/WatchShared`: i dati che viaggiano (`WatchPlan`, `WatchSet`) e la seduta (`WatchWorkout`), senza sensori né schermo, quindi provata dai test.
- `ios/Watch`: schermo, accelerometro, allenamento di Salute, collegamento.
- `ios/Piatto/WatchLink.swift` e `AutoSets.add(watch:)`: l'iPhone. La scheda, l'onda e i carichi si decidono solo qui.
- `ios/project-watch.yml`: aggiunge l'orologio a `project.yml`.
