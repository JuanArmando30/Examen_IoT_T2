"""Respaldo COMPLETO de la base (estructura, datos y procedimientos) en un archivo .sql.

Sirve para mudar la base de RDS a otro MySQL sin necesitar mysqldump en el servidor:
usa la misma conexión que la API (variables DB_* del .env).

Uso (desde la carpeta del proyecto):
  python -m app.db.respaldo crear [--salida archivo.sql]
      Escribe respaldos/<base>_<fecha>.sql con:
        - CREATE TABLE de cada tabla (con AUTO_INCREMENT incluido),
        - todas las filas (lectura consistente: una sola instantánea),
        - todos los procedimientos almacenados, cada uno con su sql_mode original
          y SIN la cláusula DEFINER (en la base nueva quedan a nombre de quien restaura).
  python -m app.db.respaldo restaurar archivo.sql [--reemplazar]
      Carga el archivo en la base del .env (por ejemplo, un RDS nuevo) SIN necesitar
      el cliente mysql. Pide escribir el nombre de la base para confirmar. Si la base
      ya tiene tablas se niega, salvo con --reemplazar. Al terminar, verifica.
  python -m app.db.respaldo verificar archivo.sql
      Compara la base del .env con el archivo: mismas tablas, mismo número de filas
      por tabla y mismos procedimientos. Úsalo después de restaurar.

También se puede restaurar con el cliente de MySQL (por ejemplo, en Linux):
  mysql -h 127.0.0.1 -u <DB_USER> -p <DB_NAME> < archivo.sql

⚠️ El archivo contiene TODOS los datos (hashes de contraseñas, credenciales de
dispositivo cifradas, bitácora). Es privado: la carpeta respaldos/ está en .gitignore.
El archivo empieza con DROP TABLE / DROP PROCEDURE: restaurarlo REEMPLAZA esa base.
"""

import argparse
import datetime as dt
import decimal
import re
import sys

from app.core.config import PROJECT_ROOT
from app.db.migrar import base_administrativa

CARPETA = PROJECT_ROOT / "respaldos"
FILAS_POR_INSERT = 200
PATRON_DEFINER = re.compile(r"^\s*CREATE\s+DEFINER\s*=\s*(?:`[^`]*`|'[^']*'|[^@\s]+)@(?:`[^`]*`|'[^']*'|\S+)\s+",
                            re.IGNORECASE)
PATRON_CONTEO = re.compile(r"^-- conteo: (\S+) (\d+)$")
PATRON_PROC = re.compile(r"^-- procedimiento: (\S+)$")
ENCABEZADO = "-- Respaldo de la base"
FIN = "-- Fin del respaldo"


def _id(nombre):
    return "`" + str(nombre).replace("`", "``") + "`"


def _texto(valor):
    reemplazos = {"\\": "\\\\", "'": "\\'", "\0": "\\0", "\n": "\\n", "\r": "\\r", "\x1a": "\\Z"}
    return "'" + "".join(reemplazos.get(c, c) for c in valor) + "'"


def literal(valor):
    """Valor de Python → literal SQL (el archivo fija sql_mode sin NO_BACKSLASH_ESCAPES)."""
    if valor is None:
        return "NULL"
    if isinstance(valor, bool):
        return "1" if valor else "0"
    if isinstance(valor, (int, decimal.Decimal)):
        return str(valor)
    if isinstance(valor, float):
        return repr(valor)
    if isinstance(valor, (bytes, bytearray)):
        return "X'" + bytes(valor).hex() + "'" if valor else "''"
    if isinstance(valor, dt.datetime):
        return "'" + valor.isoformat(sep=" ") + "'"
    if isinstance(valor, dt.date):
        return "'" + valor.isoformat() + "'"
    if isinstance(valor, dt.timedelta):          # columnas TIME
        signo = "-" if valor < dt.timedelta(0) else ""
        total = abs(valor)
        segundos = total.days * 86400 + total.seconds
        texto = f"{signo}{segundos // 3600:02d}:{segundos % 3600 // 60:02d}:{segundos % 60:02d}"
        return "'" + texto + (f".{total.microseconds:06d}" if total.microseconds else "") + "'"
    if isinstance(valor, (set, frozenset)):      # columnas SET
        return _texto(",".join(sorted(valor)))
    return _texto(str(valor))


def sin_definer(sentencia):
    nueva, n = PATRON_DEFINER.subn("CREATE ", sentencia, count=1)
    return nueva if n else sentencia


class Lector:
    def __init__(self, conexion):
        self.conexion = conexion

    def ejecutar(self, sql):
        cursor = self.conexion.cursor()
        try:
            cursor.execute(sql)
        finally:
            cursor.close()

    def filas(self, sql, params=()):
        cursor = self.conexion.cursor()
        try:
            cursor.execute(sql, params)
            return cursor.fetchall()
        finally:
            cursor.close()

    def objetos(self, base):
        tablas, vistas = [], []
        for nombre, tipo in self.filas("SELECT TABLE_NAME, TABLE_TYPE FROM information_schema.TABLES "
                                       "WHERE TABLE_SCHEMA=%s ORDER BY TABLE_NAME", (base,)):
            (vistas if tipo == "VIEW" else tablas).append(nombre)
        rutinas = self.filas("SELECT ROUTINE_NAME, ROUTINE_TYPE FROM information_schema.ROUTINES "
                             "WHERE ROUTINE_SCHEMA=%s ORDER BY ROUTINE_NAME", (base,))
        disparadores = [f[0] for f in self.filas(
            "SELECT TRIGGER_NAME FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=%s", (base,))]
        eventos = [f[0] for f in self.filas(
            "SELECT EVENT_NAME FROM information_schema.EVENTS WHERE EVENT_SCHEMA=%s", (base,))]
        procedimientos = [n for n, t in rutinas if t == "PROCEDURE"]
        otros = ([f"vista {v}" for v in vistas] + [f"función {n}" for n, t in rutinas if t != "PROCEDURE"]
                 + [f"trigger {d}" for d in disparadores] + [f"evento {e}" for e in eventos])
        return tablas, procedimientos, otros

    def columnas(self, base, tabla):
        """Columnas normales (las generadas las calcula MySQL al insertar)."""
        return [f[0] for f in self.filas(
            "SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA=%s AND TABLE_NAME=%s "
            "AND EXTRA NOT IN ('VIRTUAL GENERATED', 'STORED GENERATED') ORDER BY ORDINAL_POSITION",
            (base, tabla))]

    def conteos(self, base, tablas):
        return {t: self.filas(f"SELECT COUNT(*) FROM {_id(base)}.{_id(t)}")[0][0] for t in tablas}


def _delimitador(cuerpo):
    for d in (";;", "$$", "//"):
        if d not in cuerpo:
            return d
    raise RuntimeError("No hay delimitador libre para el procedimiento.")


def crear(args):
    db = base_administrativa()
    base = db.config.db_name
    conexion = db.get_connection()
    try:
        lector = Lector(conexion)
        lector.ejecutar("SET SESSION time_zone = '+00:00'")
        version = lector.filas("SELECT VERSION()")[0][0]
        tablas, procedimientos, otros = lector.objetos(base)
        if otros:
            print("✗ La base tiene objetos que este respaldo no copia:", ", ".join(otros))
            print("  Usa mysqldump para esta base.")
            return 1
        if not tablas:
            print(f"✗ La base «{base}» no tiene tablas.")
            return 1

        # Una sola instantánea: todas las tablas se leen en el mismo instante.
        conexion.rollback()                      # cierra la transacción implícita de las consultas previas
        conexion.start_transaction(consistent_snapshot=True, isolation_level="REPEATABLE READ", readonly=True)
        conteos = lector.conteos(base, tablas)

        ahora = dt.datetime.now(dt.timezone.utc)
        salida = args.salida or CARPETA / f"{base}_{ahora:%Y%m%d_%H%M%S}.sql"
        salida.parent.mkdir(parents=True, exist_ok=True)
        tmp = salida.with_name(salida.name + ".parcial")
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(f"{ENCABEZADO} `{base}` · {ahora:%Y-%m-%d %H:%M:%S} UTC · MySQL {version}\n")
            f.write("-- Generado con: python -m app.db.respaldo crear\n")
            f.write(f"-- Restaurar: mysql -h 127.0.0.1 -u <usuario> -p {base} < este_archivo.sql\n")
            f.write("-- ATENCIÓN: borra y vuelve a crear cada tabla y procedimiento de la base destino.\n")
            for t in tablas:
                f.write(f"-- conteo: {t} {conteos[t]}\n")
            for p in procedimientos:
                f.write(f"-- procedimiento: {p}\n")
            f.write("\nSET NAMES utf8mb4;\n"
                    "SET SESSION time_zone = '+00:00';\n"
                    "SET SESSION foreign_key_checks = 0;\n"
                    "SET SESSION unique_checks = 0;\n"
                    "SET SESSION sql_mode = 'NO_AUTO_VALUE_ON_ZERO,NO_ENGINE_SUBSTITUTION';\n")

            for t in tablas:
                ddl = lector.filas(f"SHOW CREATE TABLE {_id(base)}.{_id(t)}")[0][1]
                cols = lector.columnas(base, t)
                lista = ", ".join(_id(c) for c in cols)
                f.write(f"\n-- ---- Tabla {t} ({conteos[t]} filas)\n")
                f.write(f"DROP TABLE IF EXISTS {_id(t)};\n{ddl};\n")
                cursor = conexion.cursor()
                try:
                    cursor.execute(f"SELECT {lista} FROM {_id(base)}.{_id(t)}")
                    while True:
                        lote = cursor.fetchmany(FILAS_POR_INSERT)
                        if not lote:
                            break
                        valores = ",".join("(" + ",".join(literal(v) for v in fila) + ")" for fila in lote)
                        f.write(f"INSERT INTO {_id(t)} ({lista}) VALUES {valores};\n")
                finally:
                    cursor.close()

            f.write("\n-- ---- Procedimientos almacenados (sin DEFINER)\n")
            for p in procedimientos:
                nombre, modo, cuerpo = lector.filas(f"SHOW CREATE PROCEDURE {_id(base)}.{_id(p)}")[0][:3]
                if not cuerpo:
                    raise RuntimeError(f"No se puede leer el cuerpo de {nombre} "
                                       "(la cuenta necesita ser su DEFINER o tener SHOW_ROUTINE).")
                cuerpo = sin_definer(cuerpo)
                d = _delimitador(cuerpo)
                f.write(f"\nDROP PROCEDURE IF EXISTS {_id(nombre)};\n")
                f.write(f"SET SESSION sql_mode = {_texto(modo)};\n")
                f.write(f"DELIMITER {d}\n{cuerpo}{d}\nDELIMITER ;\n")

            f.write("\nSET SESSION foreign_key_checks = 1;\nSET SESSION unique_checks = 1;\n"
                    f"{FIN}\n")
        conexion.commit()
        tmp.replace(salida)
    finally:
        conexion.close()

    total = sum(conteos.values())
    print(f"✓ Respaldo listo: {salida}")
    print(f"  {len(tablas)} tablas · {total} filas · {len(procedimientos)} procedimientos · "
          f"{salida.stat().st_size / 1024:.0f} KB")
    for t in tablas:
        print(f"    {t:<32} {conteos[t]:>8}")
    print("  Es PRIVADO (contiene todos los datos): no lo subas a GitHub ni lo compartas.")
    return 0


def leer_encabezado(ruta):
    conteos, procedimientos = {}, []
    with open(ruta, encoding="utf-8") as f:
        for linea in f:
            if not linea.startswith("--"):
                if linea.strip():
                    break
                continue
            linea = linea.rstrip("\n")
            if m := PATRON_CONTEO.match(linea):
                conteos[m.group(1)] = int(m.group(2))
            elif m := PATRON_PROC.match(linea):
                procedimientos.append(m.group(1))
    return conteos, procedimientos


def sentencias(lineas):
    """Parte un respaldo en sentencias, respetando DELIMITER (como el cliente mysql).

    Fuera de una sentencia se saltan líneas vacías y comentarios «--». Cada INSERT ocupa
    una línea; los procedimientos van entre «DELIMITER ;;» y «DELIMITER ;».
    """
    delimitador, actual = ";", []
    for linea in lineas:
        linea = linea.rstrip("\r\n")
        if not actual:
            limpia = linea.strip()
            if not limpia or limpia == "--" or limpia.startswith("-- "):
                continue
            if limpia.upper().startswith("DELIMITER "):
                delimitador = limpia.split(None, 1)[1]
                continue
        actual.append(linea)
        if linea.rstrip().endswith(delimitador):
            texto = "\n".join(actual).rstrip()
            yield texto[: -len(delimitador)].rstrip()
            actual = []
    if "".join(actual).strip():
        raise ValueError("El archivo termina a la mitad de una sentencia (¿copia incompleta?).")


def _revisar_archivo(ruta):
    """Que sea un respaldo de este script y que esté completo (termina con la marca de fin)."""
    with open(ruta, encoding="utf-8") as f:
        primera = f.readline()
        ultima = ""
        for linea in f:
            if linea.strip():
                ultima = linea.strip()
    if not primera.startswith(ENCABEZADO):
        return f"{ruta} no es un respaldo de app.db.respaldo."
    if ultima != FIN:
        return f"{ruta} está incompleto (no termina con «{FIN}»). Vuelve a copiarlo."
    return None


def restaurar(args):
    problema = _revisar_archivo(args.archivo)
    if problema:
        print("✗", problema)
        return 1
    esperados, _ = leer_encabezado(args.archivo)
    db = base_administrativa()
    base, host = db.config.db_name, db.config.db_host
    conexion = db.get_connection()
    try:
        lector = Lector(conexion)
        tablas, procedimientos, _ = lector.objetos(base)
        print(f"Destino: base «{base}» en {host}")
        print(f"Respaldo: {args.archivo} ({len(esperados)} tablas, {sum(esperados.values())} filas)")
        if tablas and not args.reemplazar:
            print(f"✗ La base «{base}» ya tiene {len(tablas)} tablas y {len(procedimientos)} procedimientos.")
            print("  Si de verdad quieres reemplazarla por el respaldo, agrega --reemplazar.")
            return 1
        if tablas:
            print(f"⚠️  Se BORRARÁN y volverán a crear las tablas de «{base}» que estén en el respaldo.")
        if not args.si:
            if input(f"Escribe el nombre de la base ({base}) para continuar: ").strip() != base:
                print("Cancelado.")
                return 1

        conexion.autocommit = True
        n = 0
        with open(args.archivo, encoding="utf-8") as f:
            for n, sql in enumerate(sentencias(f), start=1):
                if sql.startswith("DROP TABLE IF EXISTS"):
                    print("   ·", sql.split("`")[1])
                cursor = conexion.cursor()
                try:
                    cursor.execute(sql)
                    if cursor.with_rows:
                        cursor.fetchall()
                except Exception as e:
                    print(f"✗ Falló la sentencia {n}: {sql[:160]}…")
                    print(f"  {e}")
                    print("  La base quedó a medias: corrige el problema y repite con --reemplazar.")
                    return 1
                finally:
                    cursor.close()
        print(f"✓ {n} sentencias aplicadas.")
    finally:
        conexion.close()
    return verificar(args)


def verificar(args):
    esperados, procs_esperados = leer_encabezado(args.archivo)
    if not esperados:
        print(f"✗ {args.archivo} no parece un respaldo de este script (no tiene líneas «-- conteo:»).")
        return 1
    db = base_administrativa()
    base = db.config.db_name
    conexion = db.get_connection()
    try:
        lector = Lector(conexion)
        tablas, procedimientos, _ = lector.objetos(base)
        reales = lector.conteos(base, [t for t in tablas if t in esperados])
    finally:
        conexion.close()

    errores = 0
    print(f"Base «{base}» comparada con {args.archivo}:")
    for t, n in esperados.items():
        real = reales.get(t)
        if real is None:
            print(f"  ✗ {t}: falta la tabla"); errores += 1
        elif real < n:
            print(f"  ✗ {t}: {real} filas (el respaldo tiene {n})"); errores += 1
        else:
            extra = f"  (+{real - n} nuevas desde el respaldo)" if real > n else ""
            print(f"  ✓ {t}: {real} filas{extra}")
    for t in sorted(set(tablas) - set(esperados)):
        print(f"  · {t}: tabla que no está en el respaldo")
    faltan = sorted(set(procs_esperados) - set(procedimientos))
    if faltan:
        print(f"  ✗ faltan {len(faltan)} procedimientos: {', '.join(faltan)}"); errores += 1
    else:
        print(f"  ✓ {len(procs_esperados)} procedimientos presentes")
    print("✓ Coincide con el respaldo." if not errores else f"✗ {errores} diferencias.")
    return 1 if errores else 0


def main(argv=None):
    from pathlib import Path

    parser = argparse.ArgumentParser(prog="python -m app.db.respaldo",
                                     description="Respaldo completo de la base (para mudarla de servidor).")
    sub = parser.add_subparsers(dest="orden", required=True)
    p_crear = sub.add_parser("crear", help="escribe el respaldo .sql")
    p_crear.add_argument("--salida", type=Path, help="ruta del archivo (por defecto respaldos/<base>_<fecha>.sql)")
    p_res = sub.add_parser("restaurar", help="carga un respaldo en la base del .env")
    p_res.add_argument("archivo", type=Path)
    p_res.add_argument("--reemplazar", action="store_true", help="permite restaurar sobre una base con tablas")
    p_res.add_argument("--si", action="store_true", help="no pedir confirmación (scripts)")
    p_ver = sub.add_parser("verificar", help="compara la base con un respaldo")
    p_ver.add_argument("archivo", type=Path)
    args = parser.parse_args(argv)
    return {"crear": crear, "restaurar": restaurar, "verificar": verificar}[args.orden](args)


if __name__ == "__main__":
    sys.exit(main())
