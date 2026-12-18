"""Mapa de cuadras de la RM pintado una vez al iniciar el servidor.

El cruce con los siniestros queda guardado en `cuadras_rm_pintadas` y en
memoria. Cada vista del cliente solo recorta ese resultado.
"""

from __future__ import annotations

import json
import math
import threading
import time

import psycopg
from psycopg.rows import dict_row

# Por encima de esto el GeoJSON no entra en el canal de Android.
MAX_CUADRAS_VISTA = 1800
_AREA_MIN_M2 = 80
_AREA_MAX_M2 = 2_000_000
_CELDA = 0.02

_candado = threading.Lock()
_mapa: MapaCuadras | None = None
_error: str | None = None
_pintando = False

_SQL_PINTAR = """
CREATE TABLE cuadras_rm_pintadas_nueva AS
WITH cruces AS (
  SELECT
    c.id,
    COUNT(s.fid)::int AS cantidad,
    COUNT(s.fid) FILTER (WHERE COALESCE(s.fallecidos, 0) > 0)::int AS con_muertos,
    COALESCE(SUM(COALESCE(s.fallecidos, 0)), 0)::int AS fallecidos
  FROM siniestros s
  JOIN cuadras_rm c
    ON c.area_m2 > %s
   AND c.area_m2 <= %s
   AND GeometryType(c.geom) IN ('POLYGON', 'MULTIPOLYGON')
   AND c.geom && ST_Expand(s.geom, 0.00028)
   AND ST_DWithin(c.geom::geography, s.geom::geography, 22)
  GROUP BY c.id
),
simples AS (
  SELECT
    c.id,
    c.area_m2,
    ST_SimplifyPreserveTopology(c.geom, 0.00002) AS geom,
    COALESCE(x.cantidad, 0)::int AS cantidad,
    COALESCE(x.con_muertos, 0)::int AS con_muertos,
    COALESCE(x.fallecidos, 0)::int AS fallecidos
  FROM cuadras_rm c
  LEFT JOIN cruces x ON x.id = c.id
  WHERE c.area_m2 > %s
    AND c.area_m2 <= %s
    AND GeometryType(c.geom) IN ('POLYGON', 'MULTIPOLYGON')
)
SELECT
  id,
  area_m2,
  geom,
  cantidad,
  con_muertos,
  fallecidos,
  ST_X(ST_PointOnSurface(geom))::float8 AS lng,
  ST_Y(ST_PointOnSurface(geom))::float8 AS lat,
  ST_XMin(geom)::float8 AS min_lng,
  ST_YMin(geom)::float8 AS min_lat,
  ST_XMax(geom)::float8 AS max_lng,
  ST_YMax(geom)::float8 AS max_lat,
  ST_AsGeoJSON(geom, 5) AS geom_json
FROM simples
WHERE geom IS NOT NULL
  AND NOT ST_IsEmpty(geom)
  AND ST_IsValid(geom)
  AND GeometryType(geom) IN ('POLYGON', 'MULTIPOLYGON')
"""


class MapaCuadras:
    """Cuadras ya coloreadas, listas para recortar por la vista del mapa."""

    def __init__(self, total_siniestros: int) -> None:
        self.total_siniestros = total_siniestros
        self._features: list[dict] = []
        self._cajas: list[tuple[float, float, float, float]] = []
        self._grilla: dict[tuple[int, int], list[int]] = {}

    def __len__(self) -> int:
        return len(self._features)

    def agregar(
        self,
        feature: dict,
        xmin: float,
        ymin: float,
        xmax: float,
        ymax: float,
    ) -> None:
        indice = len(self._features)
        self._features.append(feature)
        self._cajas.append((xmin, ymin, xmax, ymax))
        for celda in _celdas(xmin, ymin, xmax, ymax):
            self._grilla.setdefault(celda, []).append(indice)

    def vista(self, cajas: list[tuple[float, float, float, float]]) -> dict:
        indices = self._indices(cajas)
        en_vista = len(indices)
        if en_vista > MAX_CUADRAS_VISTA:
            return _cuerpo(
                paso="zoom",
                detalle="Hay demasiadas cuadras en esta vista.",
                aviso="Acerca el mapa para pintar las cuadras.",
                total=self.total_siniestros,
                en_vista=en_vista,
                features=[],
            )
        return _cuerpo(
            paso="listo",
            detalle="Cuadras ya pintadas de la Región Metropolitana.",
            aviso=None,
            total=self.total_siniestros,
            en_vista=en_vista,
            features=[self._features[i] for i in indices],
        )

    def _indices(self, cajas: list[tuple[float, float, float, float]]) -> list[int]:
        vistos: set[int] = set()
        orden: list[int] = []
        for oeste, sur, este, norte in cajas:
            for celda in _celdas(oeste, sur, este, norte):
                for indice in self._grilla.get(celda, ()):
                    if indice in vistos:
                        continue
                    if not _toca(self._cajas[indice], oeste, sur, este, norte):
                        continue
                    vistos.add(indice)
                    orden.append(indice)
        return orden


def feature_cuadra(
    *,
    cantidad: int,
    fallecidos: int,
    con_muertos: int,
    area_m2: float,
    lng: float,
    lat: float,
    geometria: dict,
    cuadra_id: int | None = None,
) -> dict:
    nivel, rotulo = _nivel(fallecidos, cantidad)
    achurado = cantidad > 0 and con_muertos / cantidad > 0.70
    radio = max(120, min(1500, int(area_m2 ** 0.5)))
    parte = (
        f"{con_muertos} de {cantidad} siniestros con fallecidos"
        if cantidad
        else "Sin siniestros"
    )
    return {
        "type": "Feature",
        "geometry": geometria,
        "properties": {
            "agrupado": True,
            "cuadra_id": cuadra_id,
            "cantidad": cantidad,
            "fallecidos": fallecidos,
            "con_muertos": con_muertos,
            "nivel_zona": nivel,
            "etiqueta_zona": rotulo,
            "achurado": achurado,
            "rotular": False,
            "lng": lng,
            "lat": lat,
            "radio": radio,
            "titulo": (
                f"Cuadra · {cantidad} siniestros"
                if cantidad
                else "Cuadra sin siniestros"
            ),
            "detalle": f"{parte}. La cuadra llega hasta las calles que la rodean.",
        },
    }


def responder_vista(cajas: list[tuple[float, float, float, float]]) -> dict:
    with _candado:
        mapa = _mapa
        error = _error
    if mapa is not None:
        return mapa.vista(cajas)
    if error:
        return {"ok": False, "paso": "cuadras", "detalle": error}
    return _cuerpo(
        paso="pintando",
        detalle="Las cuadras de la Región Metropolitana se pintan al iniciar el servidor.",
        aviso="El mapa de la RM se está pintando. En un momento se puede recorrer.",
        total=0,
        en_vista=0,
        features=[],
    )


def precargar_cuadras(conninfo: str) -> None:
    """Calcula y guarda el mapa pintado. Se llama una vez al arrancar."""
    global _mapa, _error, _pintando
    with _candado:
        if _pintando:
            return
        _pintando = True
        _error = None
    try:
        guardado = _cargar_guardado(conninfo)
    except Exception:
        guardado = None
    if guardado is not None and len(guardado) > 0:
        with _candado:
            _mapa = guardado
        print(
            f"SIGIS: {len(guardado)} cuadras listas desde el mapa guardado.",
            flush=True,
        )
    inicio = time.perf_counter()
    print("SIGIS: pintando las cuadras de la Región Metropolitana...", flush=True)
    try:
        mapa = _calcular(conninfo)
    except psycopg.errors.UndefinedTable as exc:
        texto = str(exc)
        if "siniestros" in texto:
            mensaje = (
                "Falta la tabla siniestros. Ejecuta servidor/sql/002_siniestros.sql "
                "y servidor/scripts/cargar_siniestros.py."
            )
        else:
            mensaje = (
                "Todavía no están listas las cuadras. Se están armando a partir de las calles."
            )
        _publicar_error(mensaje)
        return
    except Exception as exc:
        _publicar_error(f"No pude pintar las cuadras de la RM. {exc}")
        return
    with _candado:
        _mapa = mapa
        _error = None
        _pintando = False
    segundos = time.perf_counter() - inicio
    print(
        f"SIGIS: {len(mapa)} cuadras guardadas en {segundos:.0f} s.",
        flush=True,
    )


def _publicar_error(mensaje: str) -> None:
    global _error, _pintando
    print(f"SIGIS: {mensaje}", flush=True)
    with _candado:
        _error = mensaje
        _pintando = False


def _calcular(conninfo: str) -> MapaCuadras:
    with psycopg.connect(conninfo) as conn:
        conn.execute("SET statement_timeout = 0")
        conn.execute("SET jit = off")
        with conn.cursor() as cur:
            cur.execute("DROP TABLE IF EXISTS cuadras_rm_pintadas_nueva")
            limites = (_AREA_MIN_M2, _AREA_MAX_M2)
            cur.execute(_SQL_PINTAR, (*limites, *limites))
            cur.execute(
                """
                CREATE INDEX cuadras_rm_pintadas_nueva_geom_gix
                ON cuadras_rm_pintadas_nueva USING GIST (geom)
                """
            )
            cur.execute("ANALYZE cuadras_rm_pintadas_nueva")
            cur.execute("SELECT COUNT(*)::int AS total FROM siniestros")
            total = int(cur.fetchone()[0])
        conn.commit()
        mapa = _leer(conn, total, "cuadras_rm_pintadas_nueva")
        with conn.cursor() as cur:
            cur.execute("DROP TABLE IF EXISTS cuadras_rm_pintadas")
            cur.execute(
                "ALTER TABLE cuadras_rm_pintadas_nueva RENAME TO cuadras_rm_pintadas"
            )
            cur.execute(
                """
                ALTER INDEX cuadras_rm_pintadas_nueva_geom_gix
                RENAME TO cuadras_rm_pintadas_geom_gix
                """
            )
        conn.commit()
    if len(mapa) == 0:
        raise RuntimeError("La pintura no dejó cuadras para mostrar.")
    return mapa


def _cargar_guardado(conninfo: str) -> MapaCuadras | None:
    with psycopg.connect(conninfo) as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT to_regclass('public.cuadras_rm_pintadas')")
            if cur.fetchone()[0] is None:
                return None
            cur.execute("SELECT COUNT(*)::int AS total FROM siniestros")
            total = int(cur.fetchone()[0])
        return _leer(conn, total, "cuadras_rm_pintadas")


def _leer(conn: psycopg.Connection, total: int, tabla: str) -> MapaCuadras:
    if tabla not in {"cuadras_rm_pintadas", "cuadras_rm_pintadas_nueva"}:
        raise RuntimeError("Tabla de cuadras desconocida.")
    mapa = MapaCuadras(total)
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            f"""
            SELECT id, cantidad, con_muertos, fallecidos, area_m2, lng, lat,
                   min_lng, min_lat, max_lng, max_lat, geom_json
            FROM {tabla}
            WHERE geom_json IS NOT NULL
              AND lng IS NOT NULL
              AND lat IS NOT NULL
              AND min_lng IS NOT NULL
              AND min_lat IS NOT NULL
              AND max_lng IS NOT NULL
              AND max_lat IS NOT NULL
            """
        )
        for fila in cur:
            geometria = _geometria(fila["geom_json"])
            if geometria is None:
                continue
            feature = feature_cuadra(
                cantidad=int(fila["cantidad"]),
                fallecidos=int(fila["fallecidos"]),
                con_muertos=int(fila["con_muertos"]),
                area_m2=float(fila["area_m2"] or 0),
                lng=float(fila["lng"]),
                lat=float(fila["lat"]),
                geometria=geometria,
                cuadra_id=int(fila["id"]),
            )
            mapa.agregar(
                feature,
                float(fila["min_lng"]),
                float(fila["min_lat"]),
                float(fila["max_lng"]),
                float(fila["max_lat"]),
            )
    return mapa


def _geometria(crudo: object) -> dict | None:
    if isinstance(crudo, dict):
        return crudo
    if not isinstance(crudo, str) or not crudo:
        return None
    try:
        geometria = json.loads(crudo)
    except json.JSONDecodeError:
        return None
    if not isinstance(geometria, dict):
        return None
    return geometria


def _cuerpo(
    *,
    paso: str,
    detalle: str,
    aviso: str | None,
    total: int,
    en_vista: int,
    features: list[dict],
) -> dict:
    cuerpo = {
        "ok": True,
        "paso": paso,
        "detalle": detalle,
        "total": total,
        "en_vista": en_vista,
        "devueltos": len(features),
        "agrupados": True,
        "recorte": False,
        "geojson": {"type": "FeatureCollection", "features": features},
    }
    if aviso:
        cuerpo["aviso"] = aviso
    return cuerpo


def _nivel(fallecidos: int, cantidad: int) -> tuple[str, str]:
    if fallecidos > 0:
        return "alto", "Alto"
    if cantidad > 0:
        return "medio", "Medio"
    return "bajo", ""


def _celdas(xmin: float, ymin: float, xmax: float, ymax: float):
    if xmax < xmin or ymax < ymin:
        return
    x0 = math.floor(xmin / _CELDA)
    x1 = math.floor(xmax / _CELDA)
    y0 = math.floor(ymin / _CELDA)
    y1 = math.floor(ymax / _CELDA)
    for x in range(x0, x1 + 1):
        for y in range(y0, y1 + 1):
            yield x, y


def _toca(
    caja: tuple[float, float, float, float],
    oeste: float,
    sur: float,
    este: float,
    norte: float,
) -> bool:
    xmin, ymin, xmax, ymax = caja
    return xmax >= oeste and xmin <= este and ymax >= sur and ymin <= norte
