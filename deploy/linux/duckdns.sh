#!/usr/bin/env bash
# Mantiene el dominio de DuckDNS apuntando a la IP pública de ESTE servidor.
#
# Uso:
#   sudo bash deploy/linux/duckdns.sh [subdominio]
#       La primera vez pide el token de DuckDNS (no se muestra al escribirlo), lo guarda
#       en /etc/vehiculo-duckdns.conf (solo root), programa una actualización cada
#       5 minutos y actualiza AHORA. Subdominio por defecto: vehiculos-juan
#   sudo vehiculo-duckdns actualizar
#       Solo actualiza (es lo que ejecuta cron cada 5 minutos).
#
# El token está en https://www.duckdns.org (arriba, al iniciar sesión). Nunca lo subas a GitHub.
set -euo pipefail

CONF="/etc/vehiculo-duckdns.conf"
DESTINO="/usr/local/bin/vehiculo-duckdns"
CRON="/etc/cron.d/vehiculo-duckdns"

actualizar() {
  # shellcheck source=/dev/null
  . "$CONF"
  # La URL (con el token) va por la entrada estándar, no en la línea de comandos.
  local respuesta
  respuesta="$(printf 'url = "https://www.duckdns.org/update?domains=%s&token=%s&ip=&verbose=true"\n' \
    "$SUBDOMINIO" "$TOKEN" | curl -fsS --max-time 15 -K -)" || { echo "DuckDNS no respondió"; return 1; }
  if [ "$(printf '%s\n' "$respuesta" | head -n 1)" = "OK" ]; then
    echo "OK  $SUBDOMINIO.duckdns.org → $(printf '%s\n' "$respuesta" | sed -n 2p) ($(printf '%s\n' "$respuesta" | sed -n 4p))"
  else
    echo "DuckDNS respondió KO: revisa el subdominio y el token en $CONF"
    return 1
  fi
}

[ "$(id -u)" -eq 0 ] || { echo "Ejecútalo con sudo."; exit 1; }

if [ "${1:-}" = "actualizar" ]; then
  [ -f "$CONF" ] || { echo "Falta $CONF: ejecuta primero sudo bash deploy/linux/duckdns.sh"; exit 1; }
  actualizar
  exit $?
fi

SUBDOMINIO="${1:-vehiculos-juan}"
SUBDOMINIO="${SUBDOMINIO%.duckdns.org}"
[[ "$SUBDOMINIO" =~ ^[a-z0-9-]+$ ]] || { echo "Subdominio no válido: $SUBDOMINIO"; exit 1; }
if [ -f "$CONF" ] && grep -q "^TOKEN=" "$CONF"; then
  echo "Ya hay un token guardado en $CONF (se reutiliza)."
  TOKEN="$(sed -n 's/^TOKEN=//p' "$CONF")"
else
  read -rsp "Token de DuckDNS (no se verá al escribirlo): " TOKEN; echo
fi
[[ "$TOKEN" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo "El token debe tener 36 caracteres (formato xxxxxxxx-xxxx-...)."; exit 1; }

umask 077
printf 'SUBDOMINIO=%s\nTOKEN=%s\n' "$SUBDOMINIO" "$TOKEN" > "$CONF"
chmod 600 "$CONF"
install -m 755 "${BASH_SOURCE[0]}" "$DESTINO"
printf '# Actualiza la IP de %s.duckdns.org cada 5 minutos\n*/5 * * * * root %s actualizar >/dev/null 2>&1\n' \
  "$SUBDOMINIO" "$DESTINO" > "$CRON"
chmod 644 "$CRON"
echo "Programado cada 5 minutos ($CRON)."
actualizar
echo "Los cambios de DuckDNS tardan de 1 a 5 minutos en verse. Caddy pedirá el certificado solo."
