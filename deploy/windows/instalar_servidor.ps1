# Instala la API en un servidor Windows NUEVO (EC2) y deja todo arrancando solo.
#
# Uso (PowerShell como Administrador, dentro del servidor):
#   powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\windows\instalar_servidor.ps1
#
# Antes: Python (para todos los usuarios y en el PATH) y Git instalados, el repositorio
# clonado en C:\vehiculo_oit y el .env copiado ahí con DB_HOST apuntando al RDS nuevo.
#
# Qué hace (se puede volver a ejecutar sin romper nada):
#   1. Revisa Python, el .env y la carpeta del proyecto.
#   2. Crea .venv e instala requirements.txt.
#   3. Prueba la conexión a la base (RDS).
#   4. Descarga Caddy en C:\caddy y escribe su Caddyfile para el dominio.
#   5. Abre 80 y 443 en el Firewall de Windows.
#   6. Registra las tareas programadas VehiculoAPI y VehiculoCaddy (arrancan con
#      Windows, como SYSTEM, y se reinician solas si fallan) y las inicia.
#   7. Comprueba /health y /health/db.
param(
    [string]$ProyectoDir = "C:\vehiculo_oit",
    [string]$Dominio = "vehiculos-juan.duckdns.org",
    [string]$CaddyDir = "C:\caddy"
)
$ErrorActionPreference = "Stop"
function Paso($t) { Write-Host ""; Write-Host "== $t ==" -ForegroundColor Cyan }
function Ok($t) { Write-Host "OK  $t" -ForegroundColor Green }
function Aviso($t) { Write-Host "!!  $t" -ForegroundColor Yellow }
function Falla($t) { Write-Host "ERROR  $t" -ForegroundColor Red; exit 1 }

# --- 1. Requisitos ---------------------------------------------------------------
Paso "1. Requisitos"
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Falla "Abre PowerShell como Administrador y vuelve a ejecutar este script." }
if (-not (Test-Path "$ProyectoDir\requirements.txt")) { Falla "No encuentro el proyecto en $ProyectoDir (clona el repositorio ahí)." }
$envFile = Join-Path $ProyectoDir ".env"
if (-not (Test-Path $envFile)) { Falla "Falta $envFile. Copia el .env del servidor anterior y cambia DB_HOST y DB_PASSWORD por los del RDS nuevo." }

# El .env debe quedar en UTF-8 sin BOM (algunos editores agregan BOM y la primera variable no se lee).
$bytes = [IO.File]::ReadAllBytes($envFile)
if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
    [IO.File]::WriteAllBytes($envFile, $bytes[3..($bytes.Length - 1)])
    Ok ".env: se quitó la marca BOM"
}
$faltan = @()
foreach ($n in "DB_HOST", "DB_NAME", "DB_USER", "DB_PASSWORD", "TOKEN_SECRETO", "CORS_ORIGINS") {
    $linea = Select-String -Path $envFile -Pattern "^\s*$n\s*=\s*\S" | Select-Object -First 1
    if (-not $linea) { $faltan += $n }
}
if ($faltan) { Falla ("Al .env le faltan valores: " + ($faltan -join ", ")) }
$dbHost = ((Select-String -Path $envFile -Pattern '^\s*DB_HOST\s*=\s*(.+)$' | Select-Object -First 1).Matches[0].Groups[1].Value).Trim()
if ($dbHost -notlike "*.rds.amazonaws.com") { Aviso "DB_HOST no parece un endpoint de RDS ($dbHost)." } else { Ok "DB_HOST apunta a RDS: $dbHost" }

$pyBase = Get-Command python -ErrorAction SilentlyContinue
if (-not $pyBase -or $pyBase.Source -like "*WindowsApps*") {
    Falla "Python no está instalado (o solo está el acceso directo de la Tienda). Instálalo desde python.org marcando 'Add python.exe to PATH' y 'Install for all users'; luego abre otra ventana de PowerShell como Administrador."
}
$verPy = & python -c "import sys; print('%d.%d' % sys.version_info[:2])"
if ([version]$verPy -lt [version]"3.10") { Falla "Se necesita Python 3.10 o más nuevo (tienes $verPy)." }
Ok "Python $verPy"
if (Get-Command git -ErrorAction SilentlyContinue) { Ok (git --version) } else { Aviso "Git no está instalado: actualizar_servidor.ps1 lo necesitará." }

# --- 2. Entorno de Python ----------------------------------------------------------
Paso "2. Entorno de Python (.venv)"
Set-Location $ProyectoDir
$python = Join-Path $ProyectoDir ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) { & python -m venv .venv; if ($LASTEXITCODE -ne 0) { Falla "No se pudo crear .venv" } }
& $python -m pip install -q --upgrade pip
& $python -m pip install -q -r requirements.txt
if ($LASTEXITCODE -ne 0) { Falla "pip no pudo instalar requirements.txt" }
Ok "Dependencias instaladas"

# --- 3. Conexión a la base -----------------------------------------------------------
Paso "3. Conexión a la base de datos"
$prueba = & $python -c "from app.db.database import Database; Database().verificar(); print('ok')" 2>&1
if ("$prueba" -match "ok$") {
    Ok "La base responde"
} else {
    Aviso "No se pudo conectar a la base:"
    $prueba | Select-Object -Last 3 | ForEach-Object { "    $_" }
    Aviso "Revisa el grupo de seguridad del RDS (MySQL 3306 desde el grupo de seguridad del EC2), DB_HOST, DB_USER y DB_PASSWORD. La instalación continúa."
}

# --- 4. Caddy ------------------------------------------------------------------------
Paso "4. Caddy (HTTPS/WSS para $Dominio)"
New-Item -ItemType Directory -Force $CaddyDir | Out-Null
$caddy = Join-Path $CaddyDir "caddy.exe"
if (-not (Test-Path $caddy)) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = "SilentlyContinue"
    Invoke-WebRequest "https://caddyserver.com/api/download?os=windows&arch=amd64" -OutFile $caddy -UseBasicParsing
    Ok "Caddy descargado en $caddy"
} else { Ok "Caddy ya estaba en $caddy" }
$caddyfile = Join-Path $CaddyDir "Caddyfile"
$plantilla = Get-Content (Join-Path $ProyectoDir "deploy\windows\Caddyfile") -Raw
[IO.File]::WriteAllText($caddyfile, $plantilla.Replace("__DOMINIO__", $Dominio), (New-Object Text.UTF8Encoding($false)))
# Caddy escribe su log (nivel info) en stderr: en Windows PowerShell 5.1, con "Stop", eso se vuelve
# un error fatal (NativeCommandError). Solo aquí se usa "Continue" y se juzga por el código de salida.
$eapAntes = $ErrorActionPreference; $ErrorActionPreference = "Continue"
& $caddy validate --config $caddyfile --adapter caddyfile 2>$null | Out-Null
$codigoCaddy = $LASTEXITCODE; $ErrorActionPreference = $eapAntes
if ($codigoCaddy -ne 0) { Falla "El Caddyfile no es válido ($caddyfile)" }
Ok ("Caddyfile listo · " + (& $caddy version).Split(" ")[0])

# --- 5. Firewall de Windows ----------------------------------------------------------
Paso "5. Firewall de Windows (80 y 443)"
if (-not (Get-NetFirewallRule -DisplayName "Vehiculo IoT - Caddy 80/443" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName "Vehiculo IoT - Caddy 80/443" -Direction Inbound -Protocol TCP -LocalPort 80, 443 -Action Allow | Out-Null
}
Ok "Entrada permitida en 80 y 443 (8000 sigue cerrado: Uvicorn solo escucha en 127.0.0.1)"

# --- 6. Tareas programadas -----------------------------------------------------------
Paso "6. Tareas programadas VehiculoAPI y VehiculoCaddy"
foreach ($t in "VehiculoAPI", "VehiculoCaddy") { Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue }
Get-CimInstance Win32_Process -Filter "Name like 'python%' or Name = 'caddy.exe'" |
    Where-Object { $_.CommandLine -like "*uvicorn*app.main*" -or $_.ExecutablePath -eq $caddy } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$trigger = New-ScheduledTaskTrigger -AtStartup
$ajustes = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew

# Un solo proceso de Uvicorn: reservas de invitado, DEMO y WebSocket viven en memoria.
$argsApi = "/c `"`"$python`" -m uvicorn app.main:app --host 127.0.0.1 --port 8000 >> `"$ProyectoDir\api.log`" 2>&1`""
$accionApi = New-ScheduledTaskAction -Execute "cmd.exe" -Argument $argsApi -WorkingDirectory $ProyectoDir
Register-ScheduledTask -TaskName "VehiculoAPI" -Action $accionApi -Trigger $trigger -Principal $principal -Settings $ajustes -Force | Out-Null

$argsCaddy = "/c `"`"$caddy`" run --config `"$caddyfile`" --adapter caddyfile >> `"$CaddyDir\caddy.log`" 2>&1`""
$accionCaddy = New-ScheduledTaskAction -Execute "cmd.exe" -Argument $argsCaddy -WorkingDirectory $CaddyDir
Register-ScheduledTask -TaskName "VehiculoCaddy" -Action $accionCaddy -Trigger $trigger -Principal $principal -Settings $ajustes -Force | Out-Null
Ok "Tareas registradas (arrancan con Windows y se reinician cada minuto si fallan)"

Start-ScheduledTask -TaskName "VehiculoAPI"
Start-ScheduledTask -TaskName "VehiculoCaddy"

# --- 7. Comprobación ---------------------------------------------------------------
Paso "7. Comprobación"
$listo = $false
for ($i = 0; $i -lt 30 -and -not $listo; $i++) {
    Start-Sleep -Seconds 1
    try { $null = Invoke-RestMethod http://127.0.0.1:8000/health -TimeoutSec 3; $listo = $true } catch { }
}
if (-not $listo) {
    Write-Host "La API no responde. Últimas líneas de api.log:" -ForegroundColor Red
    if (Test-Path "$ProyectoDir\api.log") { Get-Content "$ProyectoDir\api.log" -Tail 25 }
    exit 1
}
Ok "/health responde"
try { $null = Invoke-RestMethod http://127.0.0.1:8000/health/db -TimeoutSec 8; Ok "/health/db: la base responde" } catch { Aviso "/health/db falla: revisa la conexión al RDS (paso 3)" }
if (Get-NetTCPConnection -State Listen -LocalPort 443 -ErrorAction SilentlyContinue) { Ok "Caddy escucha en 443" } else { Aviso "Caddy aún no escucha en 443: revisa $CaddyDir\caddy.log" }

$ip = try { (Invoke-RestMethod https://checkip.amazonaws.com -TimeoutSec 5).ToString().Trim() } catch { "?" }
Write-Host ""
Write-Host "Instalación terminada. IP pública de este servidor: $ip" -ForegroundColor Green
Write-Host "Siguientes pasos:"
Write-Host "  1) Restaurar los datos:  .\.venv\Scripts\python.exe -m app.db.respaldo restaurar respaldos\<archivo>.sql"
Write-Host "  2) En duckdns.org, poner la IP $ip a '$($Dominio.Split('.')[0])' (debe ser la IP elástica)"
Write-Host "  3) Probar:  https://$Dominio/health/db"
