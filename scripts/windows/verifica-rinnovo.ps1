# Controlla che Impactor rinnovi da solo le app sull'iPhone (solo lettura: non cambia niente).
#   irm https://raw.githubusercontent.com/Redwraith/nomorediet-ios/main/scripts/windows/verifica-rinnovo.ps1 | iex
$ProgressPreference = "SilentlyContinue"
$ok = 0; $ko = 0
function Bene($t) { Write-Host "  OK  $t" -ForegroundColor Green; $script:ok++ }
function Male($t, $come) { Write-Host "  NO  $t" -ForegroundColor Red; Write-Host "      -> $come" -ForegroundColor Yellow; $script:ko++ }

Write-Host "`n1. Driver Apple (iTunes)" -ForegroundColor Cyan
$svc = Get-Service -Name "Apple Mobile Device Service" -ErrorAction SilentlyContinue
$store = Get-AppxPackage -Name "*AppleInc.iTunes*" -ErrorAction SilentlyContinue
$amd = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^AppleMobileDevice' }
if ($svc -and $svc.Status -eq "Running") { Bene "Apple Mobile Device Service attivo (iTunes classico)" }
elseif ($store -or $amd) { Bene "Driver Apple attivi (iTunes del Microsoft Store)" }
elseif ($svc) { Male "Apple Mobile Device Service installato ma fermo" "Riavvia il PC, oppure apri services.msc e avvialo" }
else { Male "Driver Apple non trovati" "Installa iTunes dal Microsoft Store (o: winget install --id Apple.iTunes -e)" }

Write-Host "`n2. Impactor in esecuzione" -ForegroundColor Cyan
$proc = Get-Process | Where-Object { $_.ProcessName -match '(?i)impactor' } | Select-Object -First 1
if ($proc) { Bene "Impactor e' aperto ($($proc.ProcessName))" } else { Male "Impactor non e' aperto" "Aprilo: senza Impactor acceso non rinnova" }

Write-Host "`n3. Impactor si avvia con Windows" -ForegroundColor Cyan
$run = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -ErrorAction SilentlyContinue
$entry = $run.PSObject.Properties | Where-Object { $_.Value -is [string] -and $_.Value -match '(?i)impactor' } | Select-Object -First 1
if ($entry) { Bene "Avvio automatico attivo ($($entry.Name))" } else { Male "Avvio automatico spento" "Impactor -> ingranaggio -> attiva 'Lancia all'avvio'" }

Write-Host "`n4. App con rinnovo automatico" -ForegroundColor Cyan
$file = Join-Path $env:APPDATA "PlumeImpactor\accounts.json"
if (-not (Test-Path $file)) { Male "Nessun dato di Impactor in $file" "Installa l'app da Impactor con 'Auto Refresh [BETA]' attivo" }
else {
    # legge solo i rinnovi programmati: account e token non vengono mostrati
    $store = Get-Content $file -Raw | ConvertFrom-Json
    $devices = @($store.refreshes.PSObject.Properties)
    if ($devices.Count -eq 0) { Male "Nessuna app programmata per il rinnovo" "Reinstalla Tempra da Impactor con 'Auto Refresh [BETA]' spuntato" }
    foreach ($d in $devices) {
        $dev = $d.Value
        Write-Host "  iPhone: $($dev.name)"
        foreach ($app in @($dev.apps)) {
            $when = ([datetime]$app.scheduled_refresh).ToLocalTime()
            $name = if ($app.name) { $app.name } else { Split-Path $app.path -Leaf }
            $days = [math]::Round(($when - (Get-Date)).TotalDays, 1)
            if (-not (Test-Path $app.path)) { Male "$name ($($app.bundle_id)): manca la copia firmata $($app.path)" "Reinstalla l'app da Impactor con Auto Refresh" }
            elseif ($days -lt 0) { Male "$name ($($app.bundle_id)): rinnovo previsto il $($when.ToString('dd/MM HH:mm')), gia' passato" "Collega l'iPhone (cavo o stessa Wi-Fi) con Impactor aperto: parte entro 3 minuti" }
            else { Bene "$name ($($app.bundle_id)): prossimo rinnovo il $($when.ToString('dd/MM HH:mm')) (tra $days giorni)" }
        }
    }
}

Write-Host "`n5. iPhone sulla rete di casa" -ForegroundColor Cyan
# la stessa domanda che fa Impactor: quali dispositivi vede il servizio sulla porta 27015
function Dispositivi {
    $body = [Text.Encoding]::UTF8.GetBytes('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>MessageType</key><string>ListDevices</string><key>ClientVersionString</key><string>tempra</string><key>ProgName</key><string>tempra</string></dict></plist>')
    $client = New-Object Net.Sockets.TcpClient
    try {
        $client.Connect("127.0.0.1", 27015)
        $stream = $client.GetStream(); $stream.ReadTimeout = 5000
        $head = New-Object byte[] 16
        [BitConverter]::GetBytes([uint32](16 + $body.Length)).CopyTo($head, 0)
        [BitConverter]::GetBytes([uint32]1).CopyTo($head, 4)
        [BitConverter]::GetBytes([uint32]8).CopyTo($head, 8)
        [BitConverter]::GetBytes([uint32]1).CopyTo($head, 12)
        $stream.Write($head, 0, 16); $stream.Write($body, 0, $body.Length)
        $all = New-Object IO.MemoryStream; $buffer = New-Object byte[] 8192; $size = 16
        while ($all.Length -lt $size) {
            $n = $stream.Read($buffer, 0, $buffer.Length)
            if ($n -le 0) { break }
            $all.Write($buffer, 0, $n)
            if ($all.Length -ge 4) { $size = [BitConverter]::ToUInt32($all.ToArray(), 0) }
        }
        return [Text.Encoding]::UTF8.GetString($all.ToArray())
    } finally { $client.Close() }
}
$path = (Get-CimInstance Win32_Service -Filter "Name='Apple Mobile Device Service'" -ErrorAction SilentlyContinue).PathName
if ($path -match 'netmuxd') { Bene "netmuxd e' al posto del servizio Apple" }
else { Male "Il servizio e' tornato quello di Apple (succede dopo un aggiornamento di iTunes)" "Come amministratore: irm https://raw.githubusercontent.com/Redwraith/nomorediet-ios/main/scripts/windows/aggancia-iphone.ps1 | iex" }
try {
    $seen = Dispositivi
    if ($seen -match '<string>Network</string>') { Bene "iPhone visto in Wi-Fi: Impactor lo puo' rinnovare" }
    elseif ($seen -match '<string>USB</string>') { Male "iPhone visto solo col cavo" "Stacca il cavo, tienilo sbloccato sulla stessa Wi-Fi e senza VPN, aspetta un minuto e rilancia" }
    else { Male "iPhone non visto" "Sbloccalo, stessa Wi-Fi del PC, VPN spenta, aspetta un minuto e rilancia" }
} catch { Male "Il servizio sulla porta 27015 non risponde" "Riavvia il PC e rilancia" }

Write-Host "`nRisultato: $ok ok, $ko da sistemare." -ForegroundColor $(if ($ko -eq 0) { "Green" } else { "Yellow" })
