# Aggancia l'iPhone via Wi-Fi per Impactor con netmuxd (github.com/jkcoxson/netmuxd, LGPL), al posto del servizio
# Apple che su questo PC non lo vede in rete. Va lanciato come amministratore:
#   irm https://raw.githubusercontent.com/Redwraith/nomorediet-ios/main/scripts/windows/aggancia-iphone.ps1 | iex
# Per tornare al servizio Apple originale:
#   & "C:\Program Files\netmuxd\netmuxd.exe" uninstall-service; Restart-Service "Apple Mobile Device Service"
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Write-Host "Apri PowerShell con tasto destro -> Esegui come amministratore e rilancia." -ForegroundColor Red; return }
function T($t) { Write-Host "`n== $t" -ForegroundColor Cyan }

# Elenco dei dispositivi da un servizio usbmux (protocollo plist): stampa "Network <UDID>" / "USB <UDID>".
$check = @'
import plistlib, socket, struct, sys
port = int(sys.argv[1])
try:
    s = socket.create_connection(("127.0.0.1", port), timeout=5)
except OSError as e:
    print("ERRORE", e); sys.exit(0)
body = plistlib.dumps({"MessageType": "ListDevices", "ClientVersionString": "tempra", "ProgName": "tempra"})
s.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, 1) + body)
head = b""
while len(head) < 16:
    chunk = s.recv(16 - len(head))
    if not chunk: break
    head += chunk
size = struct.unpack("<I", head[:4])[0] - 16
data = b""
while len(data) < size:
    chunk = s.recv(size - len(data))
    if not chunk: break
    data += chunk
devices = plistlib.loads(data).get("DeviceList", [])
for d in devices:
    p = d.get("Properties", {})
    print(p.get("ConnectionType", "?"), p.get("SerialNumber", "?"))
if not devices: print("NESSUNO")
'@
$checkFile = Join-Path $env:TEMP "usbmux-check.py"
Set-Content -Path $checkFile -Value $check -Encoding UTF8
function Devices($port) { (& py -3.12 -I $checkFile $port 2>&1 | Out-String).Trim() }

T "1. Scarico netmuxd"
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "aarch64" } elseif ([Environment]::Is64BitOperatingSystem) { "x86_64" } else { "i686" }
$rel = Invoke-RestMethod -Uri "https://api.github.com/repos/jkcoxson/netmuxd/releases/latest" -Headers @{ "User-Agent" = "tempra" }
$asset = $rel.assets | Where-Object { $_.name -like "netmuxd-$arch-pc-windows-msvc*.zip" } | Select-Object -First 1
if (-not $asset) { throw "Non trovo netmuxd per Windows $arch in $($rel.html_url)" }
$dir = "C:\Program Files\netmuxd"
$zip = Join-Path $env:TEMP $asset.name
Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zip
$wasService = (Get-CimInstance Win32_Service -Filter "Name='Apple Mobile Device Service'").PathName -match "netmuxd"
if ($wasService) { Stop-Service "Apple Mobile Device Service" -Force -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Expand-Archive -Path $zip -DestinationPath $dir -Force
$exe = Get-ChildItem $dir -Filter netmuxd.exe -Recurse | Select-Object -First 1 -ExpandProperty FullName
Unblock-File $exe
New-NetFirewallRule -DisplayName "iPhone Wi-Fi - netmuxd" -Direction Inbound -Program $exe -Profile Any -Action Allow -ErrorAction SilentlyContinue | Out-Null
Write-Host "  $exe ($($rel.tag_name))"
if ($wasService) { Start-Service "Apple Mobile Device Service"; Write-Host "  netmuxd era gia' installato come servizio: aggiornato." }

# da qui gli strumenti scrivono anche su stderr: non deve fermare lo script
$ErrorActionPreference = "Continue"

T "2. Prova senza toccare niente (porta 27016, solo Wi-Fi)"
Write-Host "  L'iPhone deve essere sbloccato, sulla stessa Wi-Fi, senza VPN. Attendo 30 secondi..."
$log = Join-Path $env:TEMP "netmuxd-test.log"
$test = Start-Process -FilePath $exe -ArgumentList "--disable-usb", "--host", "127.0.0.1", "--port", "27016" -PassThru -NoNewWindow -RedirectStandardError $log
Start-Sleep -Seconds 30
$found = Devices 27016
Stop-Process -Id $test.Id -Force -ErrorAction SilentlyContinue
Write-Host "  netmuxd vede: $found"
if ($found -notmatch "Network") {
    Write-Host "  netmuxd non trova l'iPhone in rete. Log:" -ForegroundColor Red
    if (Test-Path $log) { Get-Content $log -Tail 25 }
    Write-Host "`nManda a Claude tutto quello che vedi qui sopra." -ForegroundColor Cyan
    return
}
Write-Host "  Funziona: netmuxd aggancia l'iPhone via Wi-Fi." -ForegroundColor Green

T "3. Impactor usa sempre il servizio Apple (porta 27015): lo affido a netmuxd"
Write-Host "  netmuxd prende il posto di 'Apple Mobile Device Service' (USB e Wi-Fi, iTunes continua a funzionare)."
Write-Host "  Si torna indietro quando vuoi con il comando scritto in cima a questo script."
$ok = Read-Host "  Procedo? (s/n)"
if ($ok -notmatch '^[sSyY]') { Write-Host "  Nessuna modifica fatta."; return }
Stop-Service "Apple Mobile Device Service" -Force -ErrorAction SilentlyContinue
& $exe install-service
Set-Service "Apple Mobile Device Service" -StartupType Automatic
Start-Service "Apple Mobile Device Service"
Write-Host "  Attendo 30 secondi..."
Start-Sleep -Seconds 30
$final = Devices 27015
Write-Host "  Il servizio ora vede: $final"
if ($final -match "Network") {
    Write-Host "`nFatto: Impactor vede l'iPhone via Wi-Fi e lo rinnova da solo. Riapri Impactor e controlla il menu in alto." -ForegroundColor Green
} else {
    Write-Host "`nNon ancora visto sul servizio. Log: $env:ProgramData\netmuxd\netmuxd.log" -ForegroundColor Yellow
    if (Test-Path "$env:ProgramData\netmuxd\netmuxd.log") { Get-Content "$env:ProgramData\netmuxd\netmuxd.log" -Tail 25 }
}
Write-Host "`nManda a Claude tutto quello che vedi qui sopra." -ForegroundColor Cyan
