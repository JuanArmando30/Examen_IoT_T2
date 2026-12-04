import asyncio

from fastapi import APIRouter, Request

from app.api.dependencies import ContenedorDep, ControlUnidad, IdVehiculo
from app.api.documentacion import TAG_VOZ_IA, VOZ_IA
from app.core.limite import ip_cliente
from app.models.schemas import VozInterpretacionOut, VozSolicitud

router = APIRouter(prefix="/vehiculos/{id_vehiculo}/voz", tags=[TAG_VOZ_IA])


@router.post(
    "/interpretar",
    summary="Interpretar una orden hablada con IA (Gemini)",
    response_model=VozInterpretacionOut,
    responses=VOZ_IA,
)
async def interpretar_voz(
    id_vehiculo: IdVehiculo, cuerpo: VozSolicitud, request: Request,
    contenedor: ContenedorDep, actor: ControlUnidad,
):
    """Convierte una orden LIBRE ("haz lo contrario de reversa", "avanza 3 segundos y
    toca el claxon") en un plan de comandos del catálogo de la unidad.

    **No mueve nada**: devuelve `accion` (`mover` | `detener` | `demo` | `nada`), los
    `pasos` validados (solo códigos activos de la unidad; para un invitado, solo los de
    su reserva; máx. 8 pasos y 10 s por paso) y una `respuesta` corta para mostrar.
    La página ejecuta cada paso por `POST /vehiculos/{id}/movimientos`.

    Misma autorización que mover la unidad. Límite: `VOZ_IA_POR_MINUTO` frases por
    minuto y persona (429). 503 si falta `GEMINI_API_KEY` o la IA no respondió: la
    página usa entonces su intérprete local. DETENER nunca pasa por aquí.
    """
    contenedor.invitados.exigir_control(id_vehiculo, actor, False)
    quien = (f"inv:{actor.id_sesion}" if actor.rol == "invitado"
             else f"u:{actor.id_usuario}" if actor.id_usuario else f"ip:{ip_cliente(request)}")
    contenedor.limite_voz_ia.registrar(quien)
    return await asyncio.to_thread(
        contenedor.voz_ia.interpretar, id_vehiculo, actor, cuerpo.texto, cuerpo.anterior,
    )
