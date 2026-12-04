import os
from dataclasses import dataclass, field
from pathlib import Path

from dotenv import load_dotenv


# Ruta de la carpeta raíz del proyecto
PROJECT_ROOT = Path(__file__).resolve().parents[2]

# Cargar las variables del archivo .env
load_dotenv(PROJECT_ROOT / ".env")

LONGITUD_MINIMA_CLAVE_API = 12
LONGITUD_MINIMA_SECRETO = 32
VERDADERO = {"1", "true", "si", "sí", "yes", "on"}

# Origen del frontend publicado en GitHub Pages (solo esquema + dominio, sin ruta).
ORIGEN_CORS_POR_DEFECTO = "https://juanarmando30.github.io"


def origenes_cors():
    """Orígenes autorizados para llamar a la API desde el navegador (CORS).

    Se leen de CORS_ORIGINS (separados por comas). CORS no autentica a nadie:
    solo indica al navegador qué páginas pueden leer las respuestas. La
    protección de escrituras sigue siendo la cabecera X-API-Key.
    """

    valor = os.getenv("CORS_ORIGINS", ORIGEN_CORS_POR_DEFECTO)
    origenes = [o.strip().rstrip("/") for o in valor.split(",") if o.strip()]

    for origen in origenes:
        if origen == "*" or not origen.startswith(("https://", "http://localhost", "http://127.0.0.1")):
            raise ValueError(f"Origen CORS no permitido: {origen!r}")

    return origenes


@dataclass(frozen=True)
class Settings:
    """Configuración de la conexión a MySQL (Amazon RDS)."""

    db_host: str
    db_port: int
    db_name: str
    db_user: str
    # repr=False evita que la contraseña aparezca en logs o en print().
    db_password: str = field(repr=False)

    @classmethod
    def from_env(cls):
        """Leer y validar la configuración de MySQL."""

        required_vars = {
            "DB_HOST": os.getenv("DB_HOST"),
            "DB_NAME": os.getenv("DB_NAME"),
            "DB_USER": os.getenv("DB_USER"),
            "DB_PASSWORD": os.getenv("DB_PASSWORD"),
        }

        missing = [
            name
            for name, value in required_vars.items()
            if not value
        ]

        if missing:
            raise ValueError(
                "Faltan variables en el archivo .env: "
                + ", ".join(missing)
            )

        try:
            db_port = int(os.getenv("DB_PORT", "3306"))
        except ValueError as error:
            raise ValueError(
                "DB_PORT debe ser un número entero."
            ) from error

        if not 1 <= db_port <= 65535:
            raise ValueError(
                "DB_PORT debe estar entre 1 y 65535."
            )

        return cls(
            db_host=required_vars["DB_HOST"],
            db_port=db_port,
            db_name=required_vars["DB_NAME"],
            db_user=required_vars["DB_USER"],
            db_password=required_vars["DB_PASSWORD"],
        )


@dataclass(frozen=True)
class SeguridadSettings:
    """Claves de acceso a la API (cabecera X-API-Key) — mecanismo de TRANSICIÓN.

    Etapa 9: la autenticación es con sesión (tokens). La clave queda
    RETIRADA por defecto y solo se acepta con CLAVE_API_HABILITADA=true
    (para volver atrás si hiciera falta).

    - CLAVE_API_HABILITADA (por defecto false): con true se aceptan
      API_KEY_OPERADOR (escrituras y control) y API_KEY_ADMIN (además
      eliminar), y entonces ambas son obligatorias.
    - CONTROL_ABIERTO (por defecto false): con true, mover e iniciar o
      cancelar DEMO se aceptan sin credencial (transición).
    """

    api_key_operador: str = field(repr=False)
    api_key_admin: str = field(repr=False)
    control_abierto: bool = False
    clave_habilitada: bool = True

    @classmethod
    def from_env(cls):
        operador = os.getenv("API_KEY_OPERADOR", "")
        admin = os.getenv("API_KEY_ADMIN", "")
        habilitada = os.getenv("CLAVE_API_HABILITADA", "false").strip().lower() in VERDADERO
        control_abierto = os.getenv("CONTROL_ABIERTO", "false").strip().lower() in VERDADERO
        if not habilitada:
            # Retirada: las claves ya no hacen falta (si siguen en el .env, se ignoran).
            return cls(api_key_operador=operador, api_key_admin=admin,
                       control_abierto=control_abierto, clave_habilitada=False)

        faltantes = [
            nombre
            for nombre, valor in (
                ("API_KEY_OPERADOR", operador),
                ("API_KEY_ADMIN", admin),
            )
            if not valor
        ]

        if faltantes:
            raise ValueError(
                "Faltan variables en el archivo .env: "
                + ", ".join(faltantes)
            )

        for nombre, valor in (
            ("API_KEY_OPERADOR", operador),
            ("API_KEY_ADMIN", admin),
        ):
            if len(valor) < LONGITUD_MINIMA_CLAVE_API:
                raise ValueError(
                    f"{nombre} debe tener al menos "
                    f"{LONGITUD_MINIMA_CLAVE_API} caracteres."
                )

        if operador == admin:
            raise ValueError(
                "API_KEY_OPERADOR y API_KEY_ADMIN deben ser distintas."
            )

        return cls(
            api_key_operador=operador,
            api_key_admin=admin,
            control_abierto=control_abierto,
            clave_habilitada=True,
        )


def _entero(nombre, defecto, minimo, maximo):
    try:
        valor = int(os.getenv(nombre, str(defecto)))
    except ValueError as error:
        raise ValueError(f"{nombre} debe ser un número entero.") from error
    if not minimo <= valor <= maximo:
        raise ValueError(f"{nombre} debe estar entre {minimo} y {maximo}.")
    return valor


@dataclass(frozen=True)
class AuthSettings:
    """Inicio de sesión (Etapa 4).

    - TOKEN_SECRETO: firma los tokens de acceso (JWT HS256) y es la llave del
      HMAC con que se guardan tokens de renovación y códigos. Si falta, las
      rutas de sesión responden 503 y el resto de la API sigue funcionando.
    - LECTURA_ABIERTA (transición; por defecto FALSE desde la Etapa 9):
      con true, estado, historial y DEMO se leen sin sesión. Con false exigen
      dueño, administrador (unidades no vendidas) o soporte autorizado.
    - WS_ABIERTO (transición; por defecto FALSE desde la Etapa 9): con true
      el WebSocket acepta conexiones sin ticket ni credencial. Con false:
      navegadores con ticket de un solo uso y el ESP32 con su credencial.
    """

    secreto: str = field(repr=False, default="")
    acceso_min: int = 10
    renovacion_dias: int = 3
    codigo_min: int = 30
    max_intentos_login: int = 5
    bloqueo_min: int = 15
    max_intentos_codigo: int = 5
    lectura_abierta: bool = True
    ws_abierto: bool = True

    @property
    def configurado(self):
        return len(self.secreto) >= LONGITUD_MINIMA_SECRETO

    @classmethod
    def from_env(cls):
        secreto = os.getenv("TOKEN_SECRETO", "").strip()
        claves = {os.getenv("API_KEY_OPERADOR", ""), os.getenv("API_KEY_ADMIN", "")} - {""}
        if secreto and (len(secreto) < LONGITUD_MINIMA_SECRETO or secreto in claves):
            raise ValueError(
                f"TOKEN_SECRETO debe tener al menos {LONGITUD_MINIMA_SECRETO} caracteres "
                "y ser distinto de las claves de la API."
            )
        return cls(
            secreto=secreto,
            acceso_min=_entero("TOKEN_ACCESO_MIN", 10, 1, 60),
            renovacion_dias=_entero("TOKEN_RENOVACION_DIAS", 3, 1, 30),
            lectura_abierta=os.getenv("LECTURA_ABIERTA", "false").strip().lower() in VERDADERO,
            ws_abierto=os.getenv("WS_ABIERTO", "false").strip().lower() in VERDADERO,
        )


PENSAMIENTOS_GEMINI = {"minimal", "low", "medium", "high"}


@dataclass(frozen=True)
class VozIASettings:
    """Modo Voz con IA (Google Gemini). La clave vive SOLO aquí (.env del servidor),
    nunca en el frontend. Sin GEMINI_API_KEY la ruta responde 503 y la página usa
    su intérprete local.

    - GEMINI_MODELO / GEMINI_MODELO_RESPALDO: el respaldo se usa si el principal
      no responde, se queda sin cuota (429) o no existe (404).
    - GEMINI_PENSAMIENTO: minimal | low | medium | high. Más pensamiento = más
      listo pero más lento; para voz conviene low.
    - GEMINI_TIMEOUT_S: tiempo máximo por intento.
    - VOZ_IA_POR_MINUTO: frases por minuto y por persona (cuida la cuota gratuita).
    """

    api_key: str = field(repr=False, default="")
    modelo: str = "gemini-4-hydrogen"
    modelo_respaldo: str = "gemini-3.5-flash-lite"
    pensamiento: str = "low"
    timeout_s: int = 12
    por_minuto: int = 15

    @property
    def configurado(self):
        return bool(self.api_key)

    @classmethod
    def from_env(cls):
        pensamiento = os.getenv("GEMINI_PENSAMIENTO", "low").strip().lower()
        if pensamiento not in PENSAMIENTOS_GEMINI:
            raise ValueError("GEMINI_PENSAMIENTO debe ser minimal, low, medium o high.")
        modelo = os.getenv("GEMINI_MODELO", "").strip() or cls.modelo
        respaldo = os.getenv("GEMINI_MODELO_RESPALDO", "").strip() or cls.modelo_respaldo
        for nombre, valor in (("GEMINI_MODELO", modelo), ("GEMINI_MODELO_RESPALDO", respaldo)):
            if not all(c.isalnum() or c in "-._" for c in valor):
                raise ValueError(f"{nombre} no es un nombre de modelo válido.")
        return cls(
            api_key=os.getenv("GEMINI_API_KEY", "").strip(),
            modelo=modelo,
            modelo_respaldo=respaldo,
            pensamiento=pensamiento,
            timeout_s=_entero("GEMINI_TIMEOUT_S", 12, 3, 60),
            por_minuto=_entero("VOZ_IA_POR_MINUTO", 15, 1, 120),
        )
