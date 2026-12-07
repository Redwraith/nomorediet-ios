# Fa vedere l'iPhone via Wi-Fi a iTunes e Impactor (per il rinnovo automatico). Va lanciato come amministratore:
#   irm https://raw.githubusercontent.com/Redwraith/nomorediet-ios/main/scripts/windows/wifi-iphone.ps1 | iex
$ProgressPreference = "SilentlyContinue"
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host "Apri PowerShell con tasto destro -> Esegui come amministratore e rilancia." -ForegroundColor Red; return }
function T($t) { Write-Host "`n== $t" -ForegroundColor Cyan }

T "1. Servizi Apple"
foreach ($name in "Bonjour Service", "Apple Mobile Device Service") {
    $s = Get-Service -Name $name -ErrorAction SilentlyContinue
    if (-not $s) { Write-Host "  MANCA: $name (reinstalla iTunes classico da apple.com)" -ForegroundColor Red; continue }
    Set-Service -Name $name -StartupType Automatic
    if ($s.Status -ne "Running") { Start-Service -Name $name }
    Write-Host "  $name : $((Get-Service $name).Status)"
}

T "2. Firewall (rete di casa = Privata)"
Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match '(?i)bonjour|mdns' } | Set-NetFirewallRule -Profile Any -Enabled True
$programs = @(
    "C:\Program Files\Common Files\Apple\Mobile Device Support\AppleMobileDeviceService.exe",
    "C:\Program Files (x86)\Common Files\Apple\Mobile Device Support\AppleMobileDeviceService.exe",
    "C:\Program Files\Bonjour\mDNSResponder.exe",
    "C:\Program Files\iTunes\iTunes.exe"
) + @(Get-ChildItem "$env:LOCALAPPDATA\Programs", "C:\Program Files" -Filter "*mpactor*.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
foreach ($p in $programs | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique) {
    $rule = "iPhone Wi-Fi - " + (Split-Path $p -Leaf)
    Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName $rule -Direction Inbound -Program $p -Profile Any -Action Allow | Out-Null
    Write-Host "  consentito: $p"
}
Remove-NetFirewallRule -DisplayName "iPhone Wi-Fi - mDNS 5353" -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName "iPhone Wi-Fi - mDNS 5353" -Direction Inbound -Protocol UDP -LocalPort 5353 -Profile Any -Action Allow | Out-Null
Write-Host "  consentito: UDP 5353 (Bonjour)"

T "3. Riavvio dei servizi"
Restart-Service "Bonjour Service" -Force -ErrorAction SilentlyContinue
Restart-Service "Apple Mobile Device Service" -Force -ErrorAction SilentlyContinue
Write-Host "  fatto"

T "4. L'iPhone in rete"
$py = Get-Command py -ErrorAction SilentlyContinue
$ip = $null
if ($py) {
    $found = & py -3.12 -m pymobiledevice3 bonjour mobdev2 --timeout 8 2>$null | Out-String
    if ($found -match '"ip":\s*"([0-9.]+)"') { $ip = $Matches[1] }
}
if ($ip) {
    Write-Host "  iPhone trovato a $ip"
    $port = Test-NetConnection -ComputerName $ip -Port 62078 -WarningAction SilentlyContinue
    if ($port.TcpTestSucceeded) { Write-Host "  porta di sincronizzazione 62078 aperta: l'iPhone accetta il PC" -ForegroundColor Green }
    else { Write-Host "  porta 62078 chiusa: sull'iPhone la sincronizzazione Wi-Fi non e' attiva per questo PC (riattiva la spunta in iTunes col cavo)" -ForegroundColor Red }
} else { Write-Host "  iPhone non trovato in rete: deve essere sbloccato, sulla stessa Wi-Fi, senza VPN" -ForegroundColor Yellow }

T "5. Attendo 60 secondi che il servizio Apple lo agganci..."
Start-Sleep -Seconds 60
if ($py) {
    $list = & py -3.12 -m pymobiledevice3 usbmux list 2>$null | Out-String
    if ($list -match '(?i)"ConnectionType":\s*"Network"') { Write-Host "  OK: il PC vede l'iPhone via Wi-Fi. Impactor rinnovera' da solo." -ForegroundColor Green }
    elseif ($list -match '(?i)"ConnectionType":\s*"USB"') { Write-Host "  L'iPhone e' visto solo via cavo: stacca il cavo e rilancia lo script." -ForegroundColor Yellow }
    else { Write-Host "  Non ancora visto via Wi-Fi." -ForegroundColor Red }
    Write-Host $list
}
Write-Host "`nManda a Claude tutto quello che vedi qui sopra." -ForegroundColor Cyan
