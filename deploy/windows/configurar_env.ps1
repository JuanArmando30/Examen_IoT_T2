# Ajusta el .env del servidor NUEVO sin mostrar secretos en pantalla.
#
# Uso (PowerShell como Administrador, dentro del EC2):
#   powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\windows\configurar_env.ps1
#   powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\windows\configurar_env.ps1 -Nuevo   # solo si se perdió el .env viejo
#
# Normal: toma el .env copiado del servidor viejo y cambia SOLO la conexión al RDS nuevo
# (DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD y, si existen, DB_MIGRA_USER/DB_MIGRA_PASSWORD).
# Opcional: agrega o cambia GEMINI_API_KEY. TOKEN_SECRETO, CORS_ORIGINS y lo demás no se tocan.
#
# -Nuevo: crea el .env desde .env.example con TOKEN_SECRETO y claves NUEVAS. Consecuencias: se cierran
# todas las sesiones y la credencial de la ESP32 deja de valer (hay que emitir otra en Administración y
# cargarla en secretos.h). Úsalo solo si de verdad no existe copia del .env viejo.
#
# Las contraseñas se escriben a mano y no se muestran. Antes de cambiar, guarda una copia en .env.antes.
param(
    [string]$EnvFile = "C:\vehiculo_oit\.env",
    [switch]$Nuevo
)
$ErrorActionPreference = "Stop"
function Ok($t) { Write-Host "OK  $t" -ForegroundColor Green }
function Falla($t) { Write-Host "ERROR  $t" -ForegroundColor Red; exit 1 }
function Aleatorio([int]$bytes) {
    $b = New-Object byte[] $bytes
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
    return ([Convert]::ToBase64String($b)).Replace("+", "-").Replace("/", "_").TrimEnd("=")
}
function Plano([Security.SecureString]$s) {
    $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p) }
}
# Valores con caracteres especiales van entre comillas simples (python-dotenv los toma literales).
function Valor([string]$v) { if ($v -match "^[A-Za-z0-9_.\-]*$") { return $v } else { return "'" + $v + "'" } }

$dir = Split-Path $EnvFile
if ($Nuevo) {
    if (Test-Path $EnvFile) { Falla "Ya existe $EnvFile. -Nuevo no lo sobrescribe: si de verdad quieres empezar de cero, renómbralo primero." }
    $ejemplo = Join-Path $dir ".env.example"
    if (-not (Test-Path $ejemplo)) { Falla "No encuentro $ejemplo (¿clonaste el repositorio en $dir?)." }
    $lineas = [Collections.Generic.List[string]](Get-Content $ejemplo -Encoding UTF8)
    Write-Host "Se creará un .env NUEVO: habrá que emitir otra credencial para la ESP32." -ForegroundColor Yellow
} else {
    if (-not (Test-Path $EnvFile)) { Falla "Falta $EnvFile. Copia ahí el .env del servidor viejo (o usa -Nuevo si se perdió)." }
    Copy-Item $EnvFile "$EnvFile.antes" -Force
    $lineas = [Collections.Generic.List[string]](Get-Content $EnvFile -Encoding UTF8)
    Ok "Copia del .env original en $EnvFile.antes"
}

function Fijar([string]$nombre, [string]$valor, [switch]$SoloSiExiste) {
    $patron = "^\s*" + [regex]::Escape($nombre) + "\s*="
    for ($i = 0; $i -lt $lineas.Count; $i++) {
        if ($lineas[$i] -match $patron) { $lineas[$i] = "$nombre=$(Valor $valor)"; return $true }
    }
    if ($SoloSiExiste) { return $false }
    $lineas.Add("$nombre=$(Valor $valor)")
    return $true
}

Write-Host ""
Write-Host "Datos del RDS nuevo (Aurora and RDS -> Databases -> vehiculos-iot-db -> Connectivity & security)" -ForegroundColor Cyan
$dbHost = (Read-Host "Endpoint del RDS (termina en .rds.amazonaws.com)").Trim()
if ($dbHost -notmatch "^[A-Za-z0-9.\-]+$") { Falla "El endpoint no es válido." }
$dbName = (Read-Host "Nombre de la base [vehiculo_iot]").Trim(); if (-not $dbName) { $dbName = "vehiculo_iot" }
$dbUser = (Read-Host "Usuario maestro [admin]").Trim(); if (-not $dbUser) { $dbUser = "admin" }
$pw1 = Plano (Read-Host "Contraseña del RDS (no se muestra)" -AsSecureString)
$pw2 = Plano (Read-Host "Repítela" -AsSecureString)
if (-not $pw1) { Falla "La contraseña está vacía." }
if ($pw1 -ne $pw2) { Falla "Las contraseñas no coinciden. Vuelve a ejecutar el script." }

$null = Fijar "DB_HOST" $dbHost
$null = Fijar "DB_PORT" "3306"
$null = Fijar "DB_NAME" $dbName
$null = Fijar "DB_USER" $dbUser
$null = Fijar "DB_PASSWORD" $pw1
$migra = (Fijar "DB_MIGRA_USER" $dbUser -SoloSiExiste) -and (Fijar "DB_MIGRA_PASSWORD" $pw1 -SoloSiExiste)
Ok ("Conexión al RDS actualizada" + $(if ($migra) { " (también DB_MIGRA_USER/DB_MIGRA_PASSWORD)" } else { "" }))

if ($Nuevo) {
    $null = Fijar "TOKEN_SECRETO" (Aleatorio 48)
    $null = Fijar "API_KEY_OPERADOR" (Aleatorio 24)
    $null = Fijar "API_KEY_ADMIN" (Aleatorio 24)
    Ok "TOKEN_SECRETO y claves de API nuevos (generados aquí; no se muestran)"
}

Write-Host ""
$gem = Plano (Read-Host "Clave de Gemini para Voz con IA (Enter = dejar como está; no se muestra)" -AsSecureString)
if ($gem) { $null = Fijar "GEMINI_API_KEY" $gem.Trim(); Ok "GEMINI_API_KEY guardada" } else { Ok "GEMINI_API_KEY sin cambios" }

# UTF-8 SIN BOM (con BOM la primera variable no se lee).
[IO.File]::WriteAllLines($EnvFile, $lineas, (New-Object Text.UTF8Encoding($false)))
$pw1 = $pw2 = $gem = $null
Ok "Guardado $EnvFile"
Write-Host "Siguiente paso: powershell -ExecutionPolicy Bypass -File $dir\deploy\windows\instalar_servidor.ps1" -ForegroundColor Cyan
