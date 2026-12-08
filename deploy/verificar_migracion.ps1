# Comprueba desde CUALQUIER computadora (tu PC o el EC2) que el servidor publicado responde bien.
# No usa ni muestra secretos: solo hace peticiones públicas.
#
# Uso:
#   powershell -ExecutionPolicy Bypass -File deploy\verificar_migracion.ps1 -IpEsperada 3.85.10.20
#
# Comprueba:
#   1. El dominio resuelve a la IP esperada (la Elastic IP del laboratorio nuevo).
#   2. HTTPS con certificado válido y /health = ok.
#   3. /health/db = ok (la API llega al RDS).
#   4. La API publicada trae las rutas actuales (Voz con IA, invitados, WebSocket).
#   5. CORS permite a la página de GitHub Pages.
#   6. El WebSocket del vehículo acepta la conexión (sin ticket se espera que la cierre por falta de permiso).
param(
    [string]$Dominio = "vehiculos-juan.duckdns.org",
    [string]$IpEsperada = "",
    [string]$OrigenPagina = "https://juanarmando30.github.io",
    [int]$IdVehiculo = 1,
    [string]$Url = ""          # solo para pruebas locales (p. ej. http://127.0.0.1:8000); por defecto https://<Dominio>
)
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = "SilentlyContinue"
$base = if ($Url) { $Url.TrimEnd("/") } else { "https://$Dominio" }
$baseWs = $base -replace "^http", "ws"
$fallas = 0
function Ok($t) { Write-Host "OK     $t" -ForegroundColor Green }
function Mal($t) { Write-Host "FALLA  $t" -ForegroundColor Red; $script:fallas++ }
function Aviso($t) { Write-Host "AVISO  $t" -ForegroundColor Yellow }

# 1. DNS -------------------------------------------------------------------------
if ($Url) { Aviso "Prueba local ($base): se omite el DNS." } else {
try {
    $ips = @(Resolve-DnsName $Dominio -Type A -DnsOnly -ErrorAction Stop | Where-Object { $_.Type -eq "A" } | ForEach-Object { $_.IPAddress })
    if (-not $ips) { Mal "El dominio $Dominio no tiene registro A." }
    elseif ($IpEsperada -and ($ips -notcontains $IpEsperada)) { Mal "El dominio apunta a $($ips -join ', ') y no a $IpEsperada (actualiza DuckDNS o espera 1 a 5 min)." }
    else { Ok "DNS: $Dominio -> $($ips -join ', ')" }
} catch { Mal "No se pudo resolver $Dominio ($($_.Exception.Message))." }
}

# 2 y 3. HTTPS y salud --------------------------------------------------------------
foreach ($ruta in "/health", "/health/db") {
    try {
        $r = Invoke-RestMethod "$base$ruta" -TimeoutSec 15
        if ($r.estado -eq "ok") { Ok "$ruta = ok (HTTPS con certificado válido)" } else { Mal "$ruta respondió: $($r | ConvertTo-Json -Compress)" }
    } catch {
        $m = $_.Exception.Message
        if ($m -match "SSL|TLS|certific|confianza|trust") { Mal "$ruta : el certificado HTTPS no es válido todavía. Revisa C:\caddy\caddy.log en el EC2 ($m)" }
        else { Mal "$ruta no responde ($m)" }
    }
}

# 4. Versión de la API --------------------------------------------------------------
try {
    $api = Invoke-RestMethod "$base/openapi.json" -TimeoutSec 15
    $rutas = @($api.paths.PSObject.Properties.Name)
    $esperadas = @(
        "/vehiculos/{id_vehiculo}/voz/interpretar",
        "/invitado/reservar",
        "/vehiculos/{id_vehiculo}/movimientos",
        "/auth/login"
    )
    $faltan = @($esperadas | Where-Object { $rutas -notcontains $_ })
    if ($faltan) { Mal "La API publicada es vieja: faltan $($faltan -join ', '). Ejecuta deploy\actualizar_servidor.ps1 en el EC2." }
    else { Ok "API al día: $($rutas.Count) rutas, incluye Voz con IA" }
} catch { Mal "No se pudo leer $base/openapi.json ($($_.Exception.Message))" }

# 5. CORS -------------------------------------------------------------------------
try {
    $h = @{ "Origin" = $OrigenPagina; "Access-Control-Request-Method" = "POST"; "Access-Control-Request-Headers" = "content-type,authorization" }
    $r = Invoke-WebRequest "$base/auth/login" -Method Options -Headers $h -UseBasicParsing -TimeoutSec 15
    $permitido = $r.Headers["Access-Control-Allow-Origin"]
    if ($permitido -eq $OrigenPagina -or $permitido -eq "*") { Ok "CORS permite $OrigenPagina" }
    else { Mal "CORS no permite $OrigenPagina (respondió '$permitido'). Revisa CORS_ORIGINS en el .env del servidor." }
} catch { Mal "La comprobación de CORS falló ($($_.Exception.Message)). Revisa CORS_ORIGINS en el .env." }

# 6. WebSocket ------------------------------------------------------------------------
try {
    $ws = New-Object System.Net.WebSockets.ClientWebSocket
    $ws.Options.SetRequestHeader("Origin", $OrigenPagina)
    $cts = New-Object System.Threading.CancellationTokenSource 10000
    $ws.ConnectAsync([Uri]"$baseWs/ws/vehiculos/$IdVehiculo", $cts.Token).Wait()
    Ok "WSS: Caddy y la API aceptan WebSocket en $baseWs/ws/vehiculos/$IdVehiculo"
    $ws.Dispose()
} catch {
    $m = $_.Exception.GetBaseException().Message
    if ($m -match "403|401|1008|4401|4403") { Ok "WSS: el servidor responde y pide permiso (esperado sin sesión)" }
    else { Aviso "WSS: no se pudo comprobar automáticamente ($m). Compruébalo en la página: el indicador WSS debe quedar verde." }
}

Write-Host ""
if ($fallas -eq 0) { Write-Host "Todo bien: el servidor nuevo está listo." -ForegroundColor Green; exit 0 }
Write-Host "$fallas comprobación(es) fallaron." -ForegroundColor Red
exit 1
