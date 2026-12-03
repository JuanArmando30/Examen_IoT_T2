#!/usr/bin/env bash
# Actualiza la API en el servidor Linux desde GitHub (equivale a deploy/actualizar_servidor.ps1).
#
# Uso (con tu usuario normal, dentro del servidor):
#   bash ~/vehiculo_iot/deploy/linux/actualizar_servidor.sh [opciones]
# Opciones:
#   --control-abierto si|no   CONTROL_ABIERTO=true|false en el .env
#   --transicion cerrar       CLAVE_API_HABILITADA, CONTROL_ABIERTO, LECTURA_ABIERTA y WS_ABIERTO en false
#   --transicion abrir        las cuatro en true (vuelta atrás)
#
# Deja los archivos versionados idénticos a la rama main, reinstala dependencias solo si
# cambió requirements.txt, reinicia el servicio y comprueba /health y /health/db.
# No toca .env, .venv ni respaldos/.
set -euo pipefail

# Todo dentro de main: bash lee el script completo antes de que git lo reemplace.
main() {
  local dir rama="main" control="" transicion=""
  dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  while [ $# -gt 0 ]; do
    case "$1" in
      --control-abierto) control="${2:-}"; shift 2 ;;
      --transicion) transicion="${2:-}"; shift 2 ;;
      *) echo "Opción desconocida: $1"; exit 1 ;;
    esac
  done
  case "$control" in ""|si|no) ;; *) echo "--control-abierto si|no"; exit 1 ;; esac
  case "$transicion" in ""|cerrar|abrir) ;; *) echo "--transicion cerrar|abrir"; exit 1 ;; esac
  [ "$(id -u)" -ne 0 ] || { echo "Ejecútalo con tu usuario normal (sin sudo)."; exit 1; }
  cd "$dir"
  local env_file="$dir/.env"
  [ -f "$env_file" ] || { echo "Falta $env_file"; exit 1; }

  fijar() {
    if grep -qE "^[[:space:]]*$1[[:space:]]*=" "$env_file"; then
      sed -i -E "s|^[[:space:]]*$1[[:space:]]*=.*$|$1=$2|" "$env_file"
    else
      printf '%s=%s\n' "$1" "$2" >> "$env_file"
    fi
  }
  valor() { grep -E "^[[:space:]]*$1[[:space:]]*=" "$env_file" | tail -n 1 | cut -d= -f2- | tr -d '[:space:]' || true; }

  echo "== 1. Descargar cambios de GitHub ($rama) =="
  local req_antes antes
  req_antes="$(sha256sum requirements.txt | cut -d' ' -f1)"
  antes="$(git rev-parse --verify -q HEAD || true)"
  git fetch -q origin "$rama"
  git reset -q --hard "origin/$rama"
  if [ -n "$antes" ] && [ "$antes" != "$(git rev-parse HEAD)" ]; then
    git log --oneline "$antes..HEAD" | sed 's/^/   /'
  else
    echo "   Ya estaba al día"
  fi
  echo "   Versión actual: $(git log --oneline -1)"

  echo "== 2. Dependencias =="
  if [ ! -x .venv/bin/python ]; then
    python3 -m venv .venv; req_antes="forzar"
  fi
  if [ "$(sha256sum requirements.txt | cut -d' ' -f1)" != "$req_antes" ]; then
    .venv/bin/pip install -q -r requirements.txt && echo "   Dependencias instaladas"
  else
    echo "   requirements.txt sin cambios"
  fi

  echo "== 3. Ajustes del .env =="
  if [ -n "$control" ]; then
    fijar CONTROL_ABIERTO "$([ "$control" = si ] && echo true || echo false)"
  fi
  if [ -n "$transicion" ]; then
    local v; v="$([ "$transicion" = abrir ] && echo true || echo false)"
    for n in CLAVE_API_HABILITADA CONTROL_ABIERTO LECTURA_ABIERTA WS_ABIERTO; do fijar "$n" "$v"; done
  fi
  for n in CLAVE_API_HABILITADA CONTROL_ABIERTO LECTURA_ABIERTA WS_ABIERTO; do
    echo "   $n = $(valor "$n" | grep . || echo 'no definido (= false)')"
  done

  echo "== 4. Reiniciar la API =="
  sudo systemctl restart vehiculo-api
  local i listo=""
  for i in $(seq 1 30); do
    if curl -fsS -o /dev/null http://127.0.0.1:8000/health; then listo="si"; break; fi
    sleep 1
  done
  if [ -z "$listo" ]; then
    echo "La API no responde. Últimas líneas del registro:"
    journalctl -u vehiculo-api -n 30 --no-pager
    exit 1
  fi
  echo "   OK /health"
  curl -fsS -o /dev/null --max-time 8 http://127.0.0.1:8000/health/db && echo "   OK /health/db (MySQL)" ||
    echo "   !! /health/db falló: revisa MySQL (sudo systemctl status mysql)"
  echo "Listo."
}

main "$@"
