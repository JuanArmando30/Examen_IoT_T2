"""Modo Voz con IA (Gemini): la IA se sustituye por un cliente falso; aquí se prueba
lo que hace el servidor con su respuesta (validación, respaldo, límites, permisos)."""

import json
from types import SimpleNamespace

import pytest

from app.core.config import VozIASettings
from app.services.administracion import Actor
from app.services.voz_ia_service import ErrorGemini, IANoDisponible, VozIAService
from tests.conftest import OPERADOR, construir_cliente

COMANDOS = [("AVANZAR", 1), ("RETROCEDER", 2), ("GIRAR_IZQUIERDA", 3), ("GIRAR_DERECHA", 4),
            ("SUBIR_BRAZO", 5), ("BAJAR_BRAZO", 6), ("GIRAR_PALA_IZQUIERDA", 7), ("GIRAR_PALA_DERECHA", 8),
            ("DETENER", 9), ("LUZ", 10), ("SONIDO", 11), ("ENCENDER_APAGAR", 12)]
CONFIG = VozIASettings(api_key="clave-falsa", modelo="principal", modelo_respaldo="respaldo")


def respuesta(plan, pensamiento=True):
    partes = [{"text": "pensando...", "thought": True}] if pensamiento else []
    texto = plan if isinstance(plan, str) else json.dumps(plan)
    return {"candidates": [{"content": {"parts": partes + [{"text": texto}]}, "finishReason": "STOP"}]}


class GeminiFalso:
    """Devuelve (o lanza) lo programado en orden y guarda cada petición."""

    def __init__(self, *salidas):
        self.salidas = list(salidas)
        self.peticiones = []

    def __call__(self, url, cuerpo, clave, timeout_s):
        self.peticiones.append({"url": url, "cuerpo": cuerpo, "clave": clave})
        salida = self.salidas.pop(0)
        if isinstance(salida, Exception):
            raise salida
        return salida


class ComandosFalsos:
    def __init__(self, inactivos=()):
        self.filas = [{"id_comando": c, "nombre": n, "codigo": c, "activo": c not in inactivos} for n, c in COMANDOS]

    def listar(self, id_vehiculo):
        return self.filas


def servicio(gemini, comandos=None, invitados=None, config=CONFIG):
    return VozIAService(config, comandos or ComandosFalsos(), invitados, cliente=gemini)


DUENO = Actor(id_usuario=7, rol="usuario", via="token")


def test_contrario_de_reversa_es_avanzar_y_el_prompt_lleva_el_catalogo():
    g = GeminiFalso(respuesta({"accion": "mover", "pasos": [{"codigo": 1, "segundos": 0}],
                               "respuesta": "Avanzo: lo contrario de reversa es adelante."}))
    r = servicio(g).interpretar(1, DUENO, "haz el movimiento contrario a reversa")
    assert r["accion"] == "mover"
    assert r["pasos"] == [{"codigo": 1, "nombre": "AVANZAR", "segundos": None}]
    assert r["modelo"] == "principal" and "adelante" in r["respuesta"]
    pet = g.peticiones[0]
    assert pet["url"].endswith("/models/principal:generateContent") and pet["clave"] == "clave-falsa"
    sistema = pet["cuerpo"]["systemInstruction"]["parts"][0]["text"]
    assert "codigo 2: RETROCEDER" in sistema and "DETENER" not in sistema.split("Reglas:")[0]
    usuario = pet["cuerpo"]["contents"][0]["parts"][0]["text"]
    assert "contrario a reversa" in usuario
    cfg = pet["cuerpo"]["generationConfig"]
    assert cfg["responseMimeType"] == "application/json" and "responseJsonSchema" in cfg
    assert cfg["thinkingConfig"] == {"thinkingLevel": "low"}


def test_valida_codigos_duraciones_accesorios_y_tope_de_pasos():
    pasos = [{"codigo": 99, "segundos": 0}, {"codigo": 9, "segundos": 0},          # fuera / DETENER: se descartan
             {"codigo": 1, "segundos": 25}, {"codigo": 2, "segundos": 0.05},         # se recortan a 10 y 0.3
             {"codigo": 10, "segundos": 4}, {"codigo": "x"}] + [{"codigo": 5, "segundos": 0}] * 10
    g = GeminiFalso(respuesta({"accion": "mover", "pasos": pasos, "respuesta": "ok"}))
    r = servicio(g).interpretar(1, DUENO, "algo largo")
    assert [p["codigo"] for p in r["pasos"]][:3] == [1, 2, 10]
    assert r["pasos"][0]["segundos"] == 10 and r["pasos"][1]["segundos"] == 0.3
    assert r["pasos"][2]["segundos"] is None                                       # accesorio: sin duración
    assert len(r["pasos"]) == 8


def test_comando_inactivo_no_se_puede_usar():
    g = GeminiFalso(respuesta({"accion": "mover", "pasos": [{"codigo": 3, "segundos": 0}], "respuesta": "Giro"}))
    r = servicio(g, ComandosFalsos(inactivos={3})).interpretar(1, DUENO, "gira a la izquierda")
    assert r["accion"] == "nada" and r["pasos"] == [] and "no está disponible" in r["respuesta"]


@pytest.mark.parametrize("accion", ["detener", "demo", "nada"])
def test_acciones_sin_pasos(accion):
    g = GeminiFalso(respuesta({"accion": accion, "pasos": [{"codigo": 1, "segundos": 0}], "respuesta": ""}))
    r = servicio(g).interpretar(1, DUENO, "lo que sea")
    assert r["accion"] == accion and r["pasos"] == [] and r["respuesta"]


def test_json_entre_cercas_y_accion_desconocida():
    g = GeminiFalso(respuesta('```json\n{"accion": "volar", "pasos": [], "respuesta": "No vuelo"}\n```', False))
    r = servicio(g).interpretar(1, DUENO, "vuela")
    assert r["accion"] == "nada" and r["respuesta"] == "No vuelo"


def test_respuesta_bloqueada_por_seguridad():
    g = GeminiFalso({"promptFeedback": {"blockReason": "SAFETY"}})
    r = servicio(g).interpretar(1, DUENO, "...")
    assert r["accion"] == "nada" and r["pasos"] == []


def test_400_reintenta_minimo_y_429_pasa_al_respaldo():
    ok = respuesta({"accion": "mover", "pasos": [{"codigo": 2, "segundos": 0}], "respuesta": "Reversa"})
    g = GeminiFalso(ErrorGemini(400, "schema"), ErrorGemini(429, "cuota"), ok)
    r = servicio(g).interpretar(1, DUENO, "patrás")
    assert r["modelo"] == "respaldo" and r["pasos"][0]["codigo"] == 2
    cfgs = [p["cuerpo"]["generationConfig"] for p in g.peticiones]
    assert "responseJsonSchema" in cfgs[0] and "responseJsonSchema" not in cfgs[1]
    assert "thinkingConfig" not in cfgs[1]
    assert [p["url"].split("/models/")[1] for p in g.peticiones] == [
        "principal:generateContent", "principal:generateContent", "respaldo:generateContent"]


def test_todo_falla_da_503_y_clave_invalida_no_reintenta():
    g = GeminiFalso(ErrorGemini(429), ErrorGemini(503))
    with pytest.raises(IANoDisponible) as e:
        servicio(g).interpretar(1, DUENO, "avanza")
    assert e.value.codigo_http == 503
    g = GeminiFalso(ErrorGemini(403, "API key not valid"))
    with pytest.raises(IANoDisponible) as e:
        servicio(g).interpretar(1, DUENO, "avanza")
    assert "GEMINI_API_KEY" in e.value.mensaje and len(g.peticiones) == 1
    g = GeminiFalso(respuesta("no es json"))
    with pytest.raises(IANoDisponible):
        servicio(g).interpretar(1, DUENO, "avanza")


def test_invitado_solo_ve_los_comandos_de_su_reserva_y_anterior_se_filtra():
    reserva = SimpleNamespace(comandos={1: {"codigo": 1, "nombre": "AVANZAR"}, 9: {"codigo": 9, "nombre": "DETENER"},
                                        10: {"codigo": 10, "nombre": "LUZ"}})
    invitados = SimpleNamespace(reserva_de=lambda v: reserva)
    g = GeminiFalso(respuesta({"accion": "mover", "pasos": [{"codigo": 5, "segundos": 0}, {"codigo": 10, "segundos": 0}],
                               "respuesta": "ok"}))
    inv = Actor(id_usuario=None, rol="invitado", via="invitado", id_sesion=3)
    r = servicio(g, invitados=invitados).interpretar(1, inv, "sube el brazo y prende la luz", anterior=[1, 5])
    assert [p["codigo"] for p in r["pasos"]] == [10]                                 # 5 no es de su reserva
    usuario = g.peticiones[0]["cuerpo"]["contents"][0]["parts"][0]["text"]
    assert "PLAN ANTERIOR: 1 (AVANZAR)" in usuario and "SUBIR" not in usuario


def test_sin_clave_responde_503_no_configurado():
    with pytest.raises(Exception) as e:
        servicio(GeminiFalso(), config=VozIASettings()).interpretar(1, DUENO, "avanza")
    assert e.value.codigo_http == 503 and "GEMINI_API_KEY" in e.value.mensaje


def test_config_desde_env(monkeypatch):
    monkeypatch.setenv("GEMINI_API_KEY", "abc")
    monkeypatch.setenv("GEMINI_PENSAMIENTO", "HIGH")
    monkeypatch.delenv("GEMINI_MODELO", raising=False)
    c = VozIASettings.from_env()
    assert c.configurado and c.pensamiento == "high" and c.modelo == "gemini-4-hydrogen"
    assert "abc" not in repr(c)
    monkeypatch.setenv("GEMINI_PENSAMIENTO", "maximo")
    with pytest.raises(ValueError):
        VozIASettings.from_env()
    monkeypatch.setenv("GEMINI_PENSAMIENTO", "low")
    monkeypatch.setenv("GEMINI_MODELO", "modelo/../raro")
    with pytest.raises(ValueError):
        VozIASettings.from_env()


# ------------------------------ Ruta ------------------------------ #
@pytest.fixture
def cliente_voz(repo):
    repo.comandos[1] = [{"id_comando": c, "id_vehiculo": 1, "nombre": n, "codigo": c, "descripcion": None,
                         "activo": True} for n, c in COMANDOS]
    with construir_cliente(repo) as c:
        cont = c.app.state.contenedor
        cont.voz_ia.config = CONFIG
        cont.limite_voz_ia.maximo = 3
        cont.limite_voz_ia.reiniciar()
        yield c, cont


def test_ruta_interpreta_sin_registrar_movimientos(cliente_voz, repo):
    c, cont = cliente_voz
    cont.voz_ia.cliente = GeminiFalso(respuesta({"accion": "mover", "pasos": [
        {"codigo": 1, "segundos": 3}, {"codigo": 11, "segundos": 0}], "respuesta": "Avanzo y pito"}))
    historial_antes = len(repo.historial[1])
    r = c.post("/vehiculos/1/voz/interpretar", json={"texto": "avanza 3 segundos y pita"}, headers=OPERADOR)
    assert r.status_code == 200, r.text
    assert r.json()["pasos"] == [{"codigo": 1, "nombre": "AVANZAR", "segundos": 3.0},
                                 {"codigo": 11, "nombre": "SONIDO", "segundos": None}]
    assert len(repo.historial[1]) == historial_antes                                  # la IA no mueve nada


def test_ruta_exige_autorizacion_valida_cuerpo_y_limita(cliente_voz):
    c, cont = cliente_voz
    assert c.post("/vehiculos/1/voz/interpretar", json={"texto": "avanza"}).status_code == 401
    assert c.post("/vehiculos/1/voz/interpretar", json={"texto": ""}, headers=OPERADOR).status_code == 422
    assert c.post("/vehiculos/1/voz/interpretar", json={"texto": "x" * 301}, headers=OPERADOR).status_code == 422
    plan = respuesta({"accion": "nada", "pasos": [], "respuesta": "Hola"})
    cont.voz_ia.cliente = GeminiFalso(plan, plan, plan)
    codigos = [c.post("/vehiculos/1/voz/interpretar", json={"texto": "hola"}, headers=OPERADOR).status_code
               for _ in range(4)]
    assert codigos == [200, 200, 200, 429]


def test_ruta_sin_gemini_configurado_da_503(cliente_voz):
    c, cont = cliente_voz
    cont.voz_ia.config = VozIASettings()
    r = c.post("/vehiculos/1/voz/interpretar", json={"texto": "avanza"}, headers=OPERADOR)
    assert r.status_code == 503 and "GEMINI_API_KEY" in r.json()["detail"]


def test_ruta_vehiculo_inexistente(cliente_voz):
    c, cont = cliente_voz
    r = c.post("/vehiculos/999/voz/interpretar", json={"texto": "avanza"}, headers=OPERADOR)
    assert r.status_code in (401, 403, 404)
