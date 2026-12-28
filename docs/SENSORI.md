# Sensori: come sono fatti

Cosa è possibile: [SENSORI-FATTIBILITA.md](SENSORI-FATTIBILITA.md). Come si provano: [SENSORI-CALIBRAZIONE.md](SENSORI-CALIBRAZIONE.md).

## Il giro di una serie
`MotionSource` (anello, iPhone, simulato) → `RepEngine` (trova la serie e la conta) → `AutoSets` (capisce quale serie della scheda è) → `SetLog` nella scheda + `DetectedSet` con certezza, recupero, tempo sotto tensione → un tocco per correggere → `SetCorrection`, che corregge i conteggi successivi.

La serie compare circa 12 secondi dopo l'ultima ripetizione: prima non si può sapere che è finita. Il recupero parte comunque dalla fine vera.

| File | Cosa |
|---|---|
| `ios/Piatto/RepEngine.swift` | motore, uguale a `conteggio.py` (stessi numeri, verificati da un test) |
| `ios/Piatto/SensorSources.swift` | sorgenti, esercizi supportati, simulatore, registratore CSV |
| `ios/Piatto/ColmiRing.swift` | protocollo e Bluetooth dell'anello |
| `ios/Piatto/AutoSets.swift`, `AutoSetsView.swift` | dalla serie alla scheda, correzioni |
| `ios/Piatto/MealInbox.swift` | foto dei pasti: importazione, coda, diario |
| `ios/Piatto/SensorModels.swift` | dati |
| `ios/Piatto/SensorsView.swift` | Profilo → Anello e occhiali |
| `tools/sensori/` | motore e misure in Python, protocolli, strumenti per anello e occhiali veri |

## Dati
I modelli nuovi stanno in un archivio a parte, `sensori.store`, con schema versionato (`SensorSchemaV1`). Quello con diario, peso e serie non cambia, quindi non c'è niente da migrare: un test lo riapre accanto al nuovo. Se `sensori.store` non si apre, l'app parte lo stesso.

`SensorDevice`, `SensorSession`, `DetectedSet` (con le singole ripetizioni), `SetCorrection`, `SetPlan` (cosa era previsto), `HealthReading`, `MealPhoto`. Il segnale grezzo sta in file CSV, non nel database. Niente lascia l'iPhone, tranne le foto dei pasti inviate all'AI scelta in Profilo.

## Regole
- Le ripetizioni previste dalla scheda non entrano mai nel conteggio.
- Si conferma da sola solo una serie con certezza alta, in un esercizio già misurato. Le altre hanno il "?".
- Un conteggio incerto non abbassa il peso della serie dopo.
- L'esercizio lo dice la scheda; nei jump set lo corregge l'orientamento della mano, confrontato con le serie già fatte oggi. Toccando il nome della serie la si sposta.
- Se premi "Serie fatta" prima del sensore, la serie resta una.
- Due dispositivi sulla stessa serie: numeri uguali alzano la certezza, diversi la abbassano.
- Dropset: quello che riparte entro 20 secondi dall'ultima serie è la sua coda, non la serie dell'esercizio dopo.
- Nessun comando che scriva il firmware dell'anello o riporti gli occhiali alle impostazioni di fabbrica.

## Limiti di iOS
- **Anello:** con `bluetooth-central` i dati arrivano a schermo bloccato. Se chiudi l'app con lo swipe, si ferma.
- **iPhone come sensore:** solo a schermo acceso.
- **Occhiali DPVR G6:** parlano il protocollo HeyCyan (verificato dal PC il 28/12/2026, non ancora dall'iPhone): `GlassesLink.swift` chiede lo scatto e riceve via Bluetooth una JPEG 384 × 288. Da vedere cosa mandano quando si preme il loro pulsante (gli avvisi sconosciuti finiscono nella diagnostica). Le foto grandi passano ancora dall'app DPVR e dalla libreria.

## Non ancora fatto
- App per Apple Watch: prima va verificato che si installi con un Apple ID gratuito.
- Riconoscere un esercizio di un altro blocco: se salti un blocco intero, la prima serie va spostata a mano; le successive seguono.
