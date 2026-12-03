#!/usr/bin/env bash
# Restaura en ESTE servidor un respaldo hecho con «python -m app.db.respaldo crear».
#
# Uso (desde la carpeta del proyecto, con tu usuario normal):
#   bash deploy/linux/restaurar_base.sh respaldos/vehiculo_iot_AAAAMMDD_HHMMSS.sql
#
# Detiene la API, REEMPLAZA la base del .env con el contenido del respaldo, comprueba
# tablas, filas y procedimientos, y vuelve a arrancar la API. Solo trabaja con un MySQL
# local (DB_HOST=127.0.0.1): nunca toca RDS.
set -euo pipefail

main() {
  local dir env_file archivo
  dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  env_file="$dir/.env"
  archivo="${1:-}"
  [ -n "$archivo" ] || { echo "Uso: bash deploy/linux/restaurar_base.sh respaldos/<archivo>.sql"; exit 1; }
  [ -f "$archivo" ] || { echo "No existe el archivo: $archivo"; exit 1; }
  [ -f "$env_file" ] || { echo "Falta $env_file"; exit 1; }
  head -n 1 "$archivo" | grep -q "^-- Respaldo de la base" ||
    { echo "$archivo no parece un respaldo de app.db.respaldo."; exit 1; }

  leer() { grep -E "^[[:space:]]*$1[[:space:]]*=" "$env_file" | tail -n 1 | cut -d= -f2- |
             sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/^"(.*)"$/\1/' || true; }
  local host puerto base usuario clave
  host="$(leer DB_HOST)"; puerto="$(leer DB_PORT)"; base="$(leer DB_NAME)"
  usuario="$(leer DB_USER)"; clave="$(leer DB_PASSWORD)"
  case "$host" in 127.0.0.1|localhost) ;; *)
    echo "DB_HOST=$host no es este servidor. Por seguridad solo se restaura en un MySQL local."; exit 1 ;;
  esac

  echo "Esto REEMPLAZA por completo la base «$base» de este servidor con:"
  echo "   $archivo"
  sed -n 's/^-- Respaldo de la base /   /p' "$archivo"
  read -rp "Escribe SI para continuar: " respuesta
  [ "$respuesta" = "SI" ] || { echo "Cancelado."; exit 1; }

  # Credenciales en un archivo temporal (no en la línea de comandos).
  local cred
  cred="$(mktemp)"; chmod 600 "$cred"
  trap 'rm -f "$cred"' EXIT
  printf '[client]\nuser=%s\npassword="%s"\nhost=%s\nport=%s\n' "$usuario" "$clave" "$host" "${puerto:-3306}" > "$cred"

  echo "== Deteniendo la API =="
  sudo systemctl stop vehiculo-api
  echo "== Restaurando (puede tardar un poco) =="
  if ! mysql --defaults-extra-file="$cred" --default-character-set=utf8mb4 "$base" < "$archivo"; then
    echo "La restauración falló. La API queda detenida; revisa el mensaje y vuelve a intentarlo."
    exit 1
  fi
  echo "== Comprobando =="
  if ! (cd "$dir" && .venv/bin/python -m app.db.respaldo verificar "$archivo"); then
    echo "!! La base no coincide con el respaldo: revisa el mensaje antes de seguir."
  fi
  (cd "$dir" && .venv/bin/python -m app.db.migrar estado | tail -n 5) || true
  echo "== Arrancando la API =="
  sudo systemctl start vehiculo-api
  local i
  for i in $(seq 1 30); do
    curl -fsS -o /dev/null http://127.0.0.1:8000/health && break
    sleep 1
  done
  curl -fsS http://127.0.0.1:8000/health/db && echo "  ← /health/db" ||
    echo "/health/db falló: revisa con journalctl -u vehiculo-api -n 50"
}

main "$@"
