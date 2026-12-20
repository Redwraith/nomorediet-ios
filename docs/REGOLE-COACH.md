# Regole del coach di Tempra

Aggiornato il 20/12/2026 (versione 5.6), dal documento «Aggiornamento del coach: metodo Marcon + nuove regole».
Il coach è un motore a regole: stesso ingresso, stessa risposta, senza AI e senza rete. L'AI (Claude Haiku) capisce i
pasti, la voce e le richieste in chat; non decide calorie né numero di serie.

Chi cambia una regola aggiorna insieme questo file, il codice e il test. Ogni regola ha una fonte con DOI verificato
oppure la scritta «opinione esperta». I codici non compaiono mai nell'app.

## Regole decise da Simone (vincono sulle altre)
| Regola | Dove |
|---|---|
| Jump set A: 3 serie la prima settimana, poi 4, poi 5, poi si riparte da 3 | `SetWave`, `SessionRules` |
| Altri jump set: al massimo 3 serie da 12–15, dropset all'ultima (−25% e cedimento) | `SessionRules` |
| La serie di un jump set è fatta quando sono fatti entrambi gli esercizi | `SessionBlockCard` |
| Niente squat, affondi, hip thrust, polpacci, addominali | `Preferences` |
| Le modifiche sono proposte: si accettano, si rifiutano, si annullano | `ReviewStore` |

## Carico tra le serie e tra le sedute (EBT-28)
- Serie sotto il minimo del range → la serie dopo ha carico ×0,925, arrotondato per difetto all'incremento disponibile
  (1 kg sotto i 10 kg, 2 kg con i manubri, 2,5 kg altrimenti). Se è ancora sotto, si scende di nuovo.
- Il carico non sale mai durante la seduta: sale dalla seduta dopo, con la doppia progressione.
- Seduta dopo: prima serie nel range e calo solo alla fine → stesso carico della prima serie, senza aumento. Due sedute
  di fila così → carico più basso usato nell'ultima. Prima serie già sotto il range → carico più basso usato (se non si
  era mai scesi e anche l'ultima serie era corta, un incremento in meno).
- Aumento: contano le serie previste oggi. Dopo la settimana da 5 serie decidono le prime 3: le ultime sono stanchezza.
- Un esercizio presente in due sedute con range diversi (6–10 e 12–15) segue in ogni seduta solo lo storico di quella
  seduta; la prima volta il carico viene dal massimale stimato.
- Fonte: opinione esperta. Codice: `AutoProgress`, `WorkoutPlan.history`. Test: `LoadBetweenSetsTests`.

## Volume (EBT-86, EBT-87)
- Conteggio per gruppo: serie dirette 1, indirette 0,5 (opinione esperta). Media del ciclo con il jump set A a 4 serie.
- Limiti: 7 serie dirette per gruppo a seduta, 21 a settimana, 18 in deficit calorico, mai sotto 8 quando si toglie.
- Alla fine del ciclo, per ogni gruppo si guarda il massimale stimato (Epley) di ogni esercizio: ultime 2 sedute contro
  prime 2, oppure ultima contro prima quando le sedute sono 2 o 3 (in 3 settimane un esercizio settimanale ne ha 3).
  - Meno di metà fermi (sotto +1%) → fino a +2 serie a settimana; nessuna serie in più se il gruppo fa male.
  - Almeno metà fermi, nessun segnale di fatica → stesse serie, si propone di cambiare l'esercizio più fermo.
  - Almeno metà fermi e segnali di fatica → fino a −2 serie a settimana.
- Segnali di fatica: energia ≤ 2/5 nell'ultimo check-in, sonno sceso di 2 punti rispetto alle 3 settimane prima, dolori
  negli ultimi 14 giorni, forza in calo (≤ −2,5%) su almeno 2 multiarticolari.
- Come si toglie: prima i jump set dopo A (da 3 a 2 serie), poi A, che fa l'onda una serie più in basso (2-3-4).
- Fonti: Schoenfeld 2017, doi:10.1080/02640414.2016.1210197; Pelland 2026, doi:10.1007/s40279-025-02344-w; Barsuhn 2025,
  doi:10.1152/japplphysiol.00476.2024 (campione piccolo, 8 settimane). Soglie: opinione esperta.
- Codice: `PlanVolume`, `CycleReview`. Test: `PlanVolumeTests`, `CycleReviewTests`.

## Costruzione della scheda
- Mai due esercizi per lo stesso muscolo nello stesso jump set; ogni gruppo ha almeno un esercizio in allungamento.
- Recuperi dopo la coppia: 120 s nel jump set A, 90 e 75 s negli altri.
- Quando l'AI cambia la scheda su richiesta, l'app avvisa se una di queste regole salta. Decide l'utente.
- Fonti: Wolf 2025, doi:10.7717/peerj.18904 (allungamento); il resto è opinione esperta.
- Codice: `PlanCheck`. Test: `PlanVolumeTests.testTempraPlanFollowsItsOwnRules`.

## Revisione delle calorie (una volta per ciclo)
- Finestra: le 3 settimane complete prima del ciclo. Ritmo: pendenza delle medie settimanali, in % del peso medio.
- Giorno di diario valido: almeno metà delle calorie del piano. Diario sotto il 70% o meno di 3 pesate in una
  settimana → due settimane segnando tutto, calorie invariate.
- Dimagrire: oltre 1% a settimana → +100 o +200 kcal; 0,25–1% → si continua; sotto 0,25% con diario oltre l'80% →
  −100 kcal, −200 kcal o 2.000 passi in più, a scelta; mai sotto il metabolismo basale (Mifflin) né sotto 1.500 kcal.
- Forza in calo: se il peso scende in fretta → più calorie; altrimenti recupero, calorie invariate.
- Dopo 8 settimane di cut → proposta di una settimana a mantenimento. «Chiudi il cut»: 2 settimane a mantenimento, 4 se
  è durato almeno 12 settimane, poi proposta di massa con +200, +300 o +400 kcal.
- Massa: oltre 1 kg al mese → −100 kcal; sotto 0,25 kg al mese → +100 kcal.
- Le calorie accettate restano fisse fino alla revisione dopo. «Usa il calcolo» in Profilo torna al calcolo automatico.
- L'inizio del cut si conta da quando l'app 5.6 vede l'obiettivo «Dimagrire»: le settimane prima non le conosce.
- Fonte: opinione esperta. Codice: `PhaseReview`, `ReviewStore`. Test: `PhaseReviewTests`, `CoachProposalTests`.

## Calorie della settimana
- Conta la settimana, non il singolo pasto: Oggi mostra quante calorie restano fino a domenica e, se un giorno si è
  esagerato, quante toglierne al giorno da carboidrati e grassi, a proteine uguali. Mai sotto il minimo.
- Un giorno passato segnato solo in parte vale come «in linea»: una cena dimenticata non è un risparmio.
- Fonte: opinione esperta. Codice: `WeekBudget`. Test: `WeekBudgetTests`.

## Non applicato, da decidere
- **6–11 serie a settimana per gruppo** (schema attuale di Marcon): non imposto. Il volume si adatta con le regole sopra.
- **Schema ABC full body** con un esercizio per muscolo a seduta: non proposto, la scheda resta Upper/Lower in 4 sedute.
- **Pausa di 45–60 s tra i due esercizi** di un jump set: oggi il recupero parte dopo la coppia.
- **Dropset a cedimento su ogni jump set**: li ha chiesti Simone; il documento dice «cedimento solo occasionale».
- **Matter curl**: è nel catalogo con la sola indicazione della panca a 60°. Non ho trovato una descrizione pubblica
  della tecnica.
- Esclusi per scelta: cheat reps, pre-affaticamento, reverse diet da 10 settimane, peak week.
