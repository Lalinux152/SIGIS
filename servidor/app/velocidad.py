"""Elige la calle cuyo límite de velocidad corresponde al GPS.

La red ya está recortada a la Región Metropolitana. Si hay varias calles
cerca, se prefiere la que coincide con el rumbo del viaje.
"""

from __future__ import annotations

RADIO_CALLE_M = 40
UMBRAL_RUMBO = 35.0


def normalizar_rumbo(valor: float | None) -> float | None:
    if valor is None:
        return None
    try:
        numero = float(valor)
    except (TypeError, ValueError):
        return None
    if numero != numero or numero in (float("inf"), float("-inf")):
        return None
    return numero % 360.0


def _delta(a: float, b: float) -> float:
    diferencia = abs(a - b) % 360.0
    if diferencia > 180.0:
        return 360.0 - diferencia
    return diferencia


def diferencia_rumbo(rumbo: float, azimut: float, oneway: str | None) -> float:
    """Grados entre el viaje y la calle. En doble sentido valen las dos puntas."""
    sentido = (oneway or "").strip().lower()
    directo = _delta(rumbo, azimut)
    if sentido in {"f", "yes", "1", "true"}:
        return directo
    opuesto = _delta(rumbo, (azimut + 180.0) % 360.0)
    if sentido in {"t", "-1", "reverse"}:
        return opuesto
    return min(directo, opuesto)


def elegir_calle(candidatos: list[dict], rumbo: float | None) -> dict | None:
    if not candidatos:
        return None
    rumbo = normalizar_rumbo(rumbo)
    if rumbo is None:
        return min(candidatos, key=lambda calle: calle["distancia_m"])

    alineadas: list[tuple[tuple[float, float], dict]] = []
    for calle in candidatos:
        azimut = calle.get("azimut")
        if azimut is None:
            continue
        diferencia = diferencia_rumbo(rumbo, float(azimut), calle.get("oneway"))
        if diferencia <= UMBRAL_RUMBO:
            alineadas.append(((diferencia, float(calle["distancia_m"])), calle))
    if alineadas:
        # Entre las que van en el mismo sentido, gana la más cercana.
        alineadas.sort(key=lambda item: (item[0][1], item[0][0]))
        return alineadas[0][1]
    return min(candidatos, key=lambda calle: calle["distancia_m"])
