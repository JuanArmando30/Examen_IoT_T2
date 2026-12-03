#!/usr/bin/env bash
# Instala la API en un servidor Ubuntu (pensado para Oracle Cloud Always Free).
#
# Uso (UNA vez, dentro del servidor, desde la carpeta del proyecto):
#   sudo bash deploy/linux/instalar_servidor.sh [dominio]
#   (dominio por defecto: vehiculos-juan.duckdns.org)
#
# Antes de ejecutarlo copia a la carpeta del proyecto el .env del servidor anterior:
# trae TOKEN_SECRETO, del que dependen la credencial del ESP32 y las sesiones.
#
# Qué hace (se puede volver a ejecutar sin romper nada):
#   1. Memoria de intercambio (swap) si la máquina tiene menos de 2 GB.
#   2. Paquetes: MySQL, Python, Caddy y git.
#   3. Abre 80 y 443 en el firewall de Ubuntu (las imágenes de Oracle traen todo cerrado).
#   4. MySQL igual que RDS (UTC, sql_mode NO_ENGINE_SUBSTITUTION) y solo en 127.0.0.1.
#   5. Crea la base y la cuenta «vehiculos» y pone sus datos en el .env
#      (guarda el .env original como .env.aws).
#   6. Entorno de Python (.venv) con requirements.txt.
#   7. Servicio systemd «vehiculo-api» (Uvicorn en 127.0.0.1:8000, un solo proceso).
#   8. Caddy con HTTPS/WSS automático para el dominio.
set -euo pipefail

DOMINIO="${1:-vehiculos-juan.duckdns.org}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
USUARIO="${SUDO_USER:-}"
SERVICIO="vehiculo-api"
CUENTA_DB="vehiculos"
ENV_FILE="$DIR/.env"

paso()  { printf '\n\033[1;36m== %s ==\033[0m\n' "$*"; }
ok()    { printf '\033[0;32mOK\033[0m  %s\n' "$*"; }
aviso() { printf '\033[0;33m!!\033[0m  %s\n' "$*"; }
falla() { printf '\033[0;31mERROR\033[0m %s\n' "$*" >&2; exit 1; }

leer_env() {   # valor de una variable del .env (sin comillas ni espacios)
  grep -E "^[[:space:]]*$1[[:space:]]*=" "$ENV_FILE" | tail -n 1 | cut -d= -f2- |
    sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/^"(.*)"$/\1/'"; s/^'(.*)'$/\1/" || true
}
fijar_env() {  # cambia (o agrega) una variable del .env; los valores no llevan | ni &
  if grep -qE "^[[:space:]]*$1[[:space:]]*=" "$ENV_FILE"; then
    sed -i -E "s|^[[:space:]]*$1[[:space:]]*=.*$|$1=$2|" "$ENV_FILE"
  else
    printf '%s=%s\n' "$1" "$2" >> "$ENV_FILE"
  fi
}

# --- 0. Requisitos -----------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || falla "Ejecútalo con sudo: sudo bash deploy/linux/instalar_servidor.sh"
{ [ -n "$USUARIO" ] && [ "$USUARIO" != "root" ]; } ||
  falla "Ejecútalo con sudo desde tu usuario normal (ubuntu), no desde una sesión de root."
[[ "$DIR" != *" "* ]] || falla "La carpeta del proyecto no debe tener espacios: $DIR"
{ [ -f "$DIR/requirements.txt" ] && [ -d "$DIR/app" ]; } || falla "No encuentro el proyecto en $DIR"
[ -f "$ENV_FILE" ] || falla "Falta $ENV_FILE. Copia ahí el .env del servidor anterior (mismo TOKEN_SECRETO)."
grep -qi ubuntu /etc/os-release || aviso "Este script está pensado para Ubuntu 22.04 o 24.04."
[[ "$DOMINIO" =~ ^[A-Za-z0-9.-]+$ ]] || falla "Dominio no válido: $DOMINIO"

# El .env puede venir de Windows: sin BOM y con saltos de línea de Linux.
sed -i -e '1s/^\xEF\xBB\xBF//' -e 's/\r$//' "$ENV_FILE"
[ -n "$(leer_env TOKEN_SECRETO)" ] || falla "El .env no tiene TOKEN_SECRETO. Usa el .env del servidor anterior."
DB_NAME="$(leer_env DB_NAME)"; DB_NAME="${DB_NAME:-vehiculo_iot}"
[[ "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]] || falla "DB_NAME no válido en el .env: $DB_NAME"
MEM_MB=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
export DEBIAN_FRONTEND=noninteractive

# --- 1. Swap ---------------------------------------------------------------------------
paso "1. Memoria (${MEM_MB} MB de RAM)"
if [ "$MEM_MB" -lt 2000 ] && ! swapon --show | grep -q .; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  ok "Swap de 2 GB creada (la máquina tiene poca RAM)"
else
  ok "No hace falta swap"
fi
timedatectl set-timezone Etc/UTC 2>/dev/null || true

# --- 2. Paquetes -------------------------------------------------------------------------
paso "2. Paquetes (MySQL, Python, Caddy, git)"
echo "iptables-persistent iptables-persistent/autosave_v4 boolean true" | debconf-set-selections
echo "iptables-persistent iptables-persistent/autosave_v6 boolean true" | debconf-set-selections
apt-get update -q
apt-get install -y -q git curl ca-certificates gnupg python3-venv python3-pip python3-dev \
  build-essential mysql-server iptables-persistent netfilter-persistent
if ! command -v caddy >/dev/null 2>&1; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' |
    gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' \
    > /etc/apt/sources.list.d/caddy-stable.list
  chmod o+r /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q
  apt-get install -y -q caddy
fi
ok "$(mysql --version | sed -E 's/^.*(Ver|Distrib) ([0-9.]+).*/MySQL \2/')"
ok "$(python3 --version)"
ok "Caddy $(caddy version | cut -d' ' -f1)"

# --- 3. Firewall de Ubuntu -------------------------------------------------------------
paso "3. Firewall: abrir 80 (HTTP) y 443 (HTTPS/WSS)"
abrir_puerto() {
  if iptables -C INPUT -p tcp -m state --state NEW --dport "$1" -j ACCEPT 2>/dev/null; then
    ok "Puerto $1 ya estaba abierto"; return
  fi
  # Las imágenes de Oracle terminan con una regla REJECT: la regla nueva va antes.
  local n
  n=$(iptables -L INPUT --line-numbers -n | awk '$2 == "REJECT" {print $1; exit}')
  if [ -n "$n" ]; then
    iptables -I INPUT "$n" -p tcp -m state --state NEW --dport "$1" -j ACCEPT
  else
    iptables -A INPUT -p tcp -m state --state NEW --dport "$1" -j ACCEPT
  fi
  ok "Puerto $1 abierto"
}
abrir_puerto 80
abrir_puerto 443
netfilter-persistent save >/dev/null 2>&1 || aviso "No se pudieron guardar las reglas (netfilter-persistent)"
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow 80/tcp >/dev/null && ufw allow 443/tcp >/dev/null && ok "ufw: 80 y 443 permitidos"
fi
aviso "Recuerda abrir también 80 y 443 en la Security List de Oracle (consola web)."

# --- 4. MySQL ---------------------------------------------------------------------------
paso "4. MySQL (igual que RDS: UTC y sql_mode NO_ENGINE_SUBSTITUTION)"
if [ "$MEM_MB" -lt 2000 ]; then POOL="128M"; PS="OFF"; else POOL="512M"; PS="ON"; fi
cat > /etc/mysql/mysql.conf.d/zz-vehiculos.cnf <<EOF
# Configuración para la API de vehículos IoT (la escribe deploy/linux/instalar_servidor.sh).
[mysqld]
# Solo la propia máquina: el puerto 3306 nunca queda expuesto a internet.
bind-address = 127.0.0.1
# Igual que la base en RDS
default-time-zone = '+00:00'
sql_mode = NO_ENGINE_SUBSTITUTION
character-set-server = utf8mb4
collation-server = utf8mb4_0900_ai_ci
# Sin registro binario (no hay réplicas): ahorra disco
skip-log-bin
innodb_buffer_pool_size = $POOL
performance_schema = $PS
max_connections = 80
EOF
systemctl enable mysql >/dev/null 2>&1
systemctl restart mysql
ok "MySQL configurado y en marcha"

# --- 5. Base, cuenta y .env ---------------------------------------------------------
paso "5. Base «$DB_NAME» y cuenta «$CUENTA_DB»"
if [ "$(leer_env DB_HOST)" = "127.0.0.1" ] && [ "$(leer_env DB_USER)" = "$CUENTA_DB" ] && [ -n "$(leer_env DB_PASSWORD)" ]; then
  CLAVE="$(leer_env DB_PASSWORD)"
  ok "El .env ya apunta a este servidor: se conserva la contraseña"
else
  [ -f "$DIR/.env.aws" ] || cp -p "$ENV_FILE" "$DIR/.env.aws"
  CLAVE="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32)"
  ok "Copia del .env original en .env.aws (datos de RDS, por si hay que volver)"
fi
DB_ESC="$(printf '%s' "$DB_NAME" | sed 's/_/\\_/g')"   # en GRANT, «_» es comodín: se escapa
mysql --protocol=socket -u root <<SQL
CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
CREATE USER IF NOT EXISTS '$CUENTA_DB'@'%' IDENTIFIED BY '$CLAVE';
ALTER USER '$CUENTA_DB'@'%' IDENTIFIED BY '$CLAVE';
GRANT ALL PRIVILEGES ON \`$DB_ESC\`.* TO '$CUENTA_DB'@'%';
GRANT ALL PRIVILEGES ON \`${DB_ESC}\_prueba\`.* TO '$CUENTA_DB'@'%';
FLUSH PRIVILEGES;
SQL
fijar_env DB_HOST "127.0.0.1"
fijar_env DB_PORT "3306"
fijar_env DB_NAME "$DB_NAME"
fijar_env DB_USER "$CUENTA_DB"
fijar_env DB_PASSWORD "$CLAVE"
# Una cuenta de migraciones de RDS ya no sirve aquí: las migraciones usan DB_USER.
sed -i -E 's/^([[:space:]]*DB_MIGRA_(USER|PASSWORD)[[:space:]]*=)/# (RDS) \1/' "$ENV_FILE"
chown "$USUARIO":"$USUARIO" "$ENV_FILE"; chmod 600 "$ENV_FILE"
[ -f "$DIR/.env.aws" ] && chown "$USUARIO":"$USUARIO" "$DIR/.env.aws" && chmod 600 "$DIR/.env.aws"
ok "Base y cuenta listas; .env apunta a 127.0.0.1 (el resto del .env no cambió)"

# --- 6. Python ----------------------------------------------------------------------
paso "6. Entorno de Python (.venv)"
sudo -u "$USUARIO" -H bash -c "cd '$DIR' && python3 -m venv .venv && .venv/bin/pip install -q --upgrade pip && .venv/bin/pip install -q -r requirements.txt"
ok "Dependencias instaladas"

# --- 7. Servicio de la API ----------------------------------------------------------
paso "7. Servicio $SERVICIO (systemd)"
sed -e "s|__USUARIO__|$USUARIO|g" -e "s|__DIR__|$DIR|g" "$DIR/deploy/linux/vehiculo-api.service" \
  > "/etc/systemd/system/$SERVICIO.service"
systemctl daemon-reload
systemctl enable "$SERVICIO" >/dev/null 2>&1
systemctl restart "$SERVICIO"
listo=""
for _ in $(seq 1 30); do
  if curl -fsS -o /dev/null http://127.0.0.1:8000/health; then listo="si"; break; fi
  sleep 1
done
[ -n "$listo" ] || { journalctl -u "$SERVICIO" -n 30 --no-pager; falla "La API no respondió en 127.0.0.1:8000"; }
ok "La API responde en 127.0.0.1:8000 (arranca sola con el servidor y se reinicia si falla)"

# --- 8. Caddy -----------------------------------------------------------------------
paso "8. Caddy (HTTPS/WSS para $DOMINIO)"
sed "s|__DOMINIO__|$DOMINIO|g" "$DIR/deploy/linux/Caddyfile" > /etc/caddy/Caddyfile
caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 || falla "Caddyfile no válido"
systemctl enable caddy >/dev/null 2>&1
systemctl reload caddy 2>/dev/null || systemctl restart caddy
ok "Caddy en marcha: pedirá el certificado cuando $DOMINIO apunte a esta máquina"

IP_PUBLICA="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || echo '¿?')"
cat <<EOF

$(printf '\033[1;32m')Instalación terminada.$(printf '\033[0m')
  IP pública de este servidor: $IP_PUBLICA
  La base «$DB_NAME» está VACÍA hasta que restaures el respaldo.

Siguientes pasos:
  1) Restaurar los datos:   bash deploy/linux/restaurar_base.sh respaldos/<archivo>.sql
  2) Apuntar el dominio:    sudo bash deploy/linux/duckdns.sh
  3) Probar:                curl https://$DOMINIO/health/db

Útiles:
  Registros de la API:  journalctl -u $SERVICIO -f
  Reiniciar la API:     sudo systemctl restart $SERVICIO
  Actualizar desde Git: bash deploy/linux/actualizar_servidor.sh
EOF
