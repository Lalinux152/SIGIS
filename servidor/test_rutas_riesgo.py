import unittest
from datetime import datetime

from app.rutas_riesgo import (
    ahora_en_santiago,
    asignar_roles,
    desvio,
    filtrar_caminos,
    muestrear,
    pintar,
    siniestros_de_grupo,
    zona_de_muestra,
    resumir_muestras,
    ruta_con_vuelta,
    textos,
    ventana_temporal,
)


class RutasRiesgoTest(unittest.TestCase):
    def test_la_hora_es_la_de_santiago_y_no_la_del_servidor(self):
        ahora = ahora_en_santiago()
        self.assertEqual(str(ahora.tzinfo), "America/Santiago")
        self.assertIn(ahora.utcoffset().total_seconds() / 3600, (-3.0, -4.0))

    def test_ventana_laboral_de_tarde(self):
        tipo, franja = ventana_temporal(datetime(2026, 12, 9, 15, 0))
        self.assertEqual(tipo, "laboral")
        self.assertEqual(franja, "12_17")

    def test_asigna_tres_roles_distintos(self):
        rutas = asignar_roles(
            [
                {"duracion_segundos": 600, "riesgo": 0.8},
                {"duracion_segundos": 900, "riesgo": 0.2},
                {"duracion_segundos": 750, "riesgo": 0.45},
            ]
        )
        self.assertEqual([ruta["rol"] for ruta in rutas], ["segura", "mixta", "rapida"])
        self.assertEqual(rutas[0]["riesgo"], 0.2)
        self.assertEqual(rutas[2]["duracion_segundos"], 600)

    def test_solo_una_ruta_si_la_de_menor_riesgo_es_la_mas_corta(self):
        rutas = asignar_roles(
            [
                {
                    "distancia_metros": 800,
                    "duracion_segundos": 700,
                    "riesgo": 0.1,
                    "zonas_altas": 0,
                    "zonas_medias": 0,
                },
                {"distancia_metros": 1200, "duracion_segundos": 500, "riesgo": 0.4},
                {"distancia_metros": 1500, "duracion_segundos": 900, "riesgo": 0.7},
            ]
        )
        self.assertEqual(len(rutas), 1)
        self.assertEqual(rutas[0]["rol"], "optima")
        self.assertEqual(rutas[0]["distancia_metros"], 800)
        self.assertEqual(rutas[0]["riesgo"], 0.1)
        etiqueta, subtitulo, detalle = textos(rutas[0])
        self.assertEqual(etiqueta, "Menor riesgo histórico")
        self.assertEqual(subtitulo, "También es la más rápida")
        self.assertIn("Sin zonas", detalle)

    def test_si_la_mas_segura_no_es_la_mas_corta_muestra_opciones(self):
        rutas = asignar_roles(
            [
                {"distancia_metros": 900, "duracion_segundos": 800, "riesgo": 0.55},
                {"distancia_metros": 1400, "duracion_segundos": 500, "riesgo": 0.1},
                {"distancia_metros": 1800, "duracion_segundos": 900, "riesgo": 0.7},
            ]
        )
        self.assertGreaterEqual(len(rutas), 2)
        self.assertNotIn("optima", [ruta["rol"] for ruta in rutas])
        self.assertIn("segura", [ruta["rol"] for ruta in rutas])

    def test_una_sola_ruta_es_optima(self):
        rutas = asignar_roles([{"duracion_segundos": 400, "riesgo": 0.3}])
        self.assertEqual(rutas[0]["rol"], "optima")

    def test_un_tramo_recto_no_es_vuelta(self):
        self.assertFalse(
            ruta_con_vuelta([[-70.66, -33.45], [-70.65, -33.45], [-70.64, -33.45]])
        )

    def test_ida_y_vuelta_repite_la_ubicacion(self):
        self.assertTrue(
            ruta_con_vuelta(
                [
                    [-70.66, -33.45],
                    [-70.66, -33.446],
                    [-70.66, -33.45],
                    [-70.655, -33.45],
                ]
            )
        )

    def test_descarta_la_vuelta_y_la_ruta_alargada(self):
        recta = _camino(1000, [[-70.66, -33.45], [-70.65, -33.45]])
        vuelta = _camino(
            1400,
            [
                [-70.66, -33.45],
                [-70.66, -33.446],
                [-70.66, -33.45],
                [-70.655, -33.45],
            ],
        )
        alargada = _camino(2500, [[-70.66, -33.45], [-70.655, -33.45], [-70.65, -33.45]])
        medias = _camino(1500, [[-70.66, -33.45], [-70.652, -33.448], [-70.65, -33.45]])
        self.assertFalse(ruta_con_vuelta(medias["coordenadas"]))
        elegidas = filtrar_caminos([recta, vuelta, alargada, medias])
        distancias = sorted(camino["distancia_metros"] for camino in elegidas)
        self.assertEqual(distancias, [1000, 1500])

    def test_si_la_unica_ruta_da_una_vuelta_igual_se_conserva(self):
        vuelta = _camino(
            1400,
            [
                [-70.66, -33.45],
                [-70.66, -33.446],
                [-70.66, -33.45],
                [-70.655, -33.45],
            ],
        )
        self.assertEqual(filtrar_caminos([vuelta]), [vuelta])

    def test_textos_de_exposicion(self):
        etiqueta, subtitulo, detalle = textos(
            {"rol": "segura", "zonas_altas": 0, "zonas_medias": 0}
        )
        self.assertEqual(etiqueta, "Menor riesgo histórico")
        self.assertEqual(subtitulo, "Menor exposición")
        self.assertIn("0 zonas", detalle)
        _, _, directa = textos({"rol": "rapida", "zonas_altas": 2, "zonas_medias": 1})
        self.assertIn("2 zonas alta", directa)

    def test_pinta_el_tramo_rojo_en_el_medio(self):
        coordenadas = [[0, 0], [0.001, 0], [0.002, 0], [0.003, 0]]
        muestras = [
            {"s": 0, "color": "bajo"},
            {"s": 80, "color": "alto"},
            {"s": 240, "color": "bajo"},
        ]
        grupos = pintar(coordenadas, muestras)
        niveles = [grupo["nivel"] for grupo in grupos]
        self.assertIn("alto", niveles)
        self.assertGreaterEqual(len(grupos[0]["coordinates"]), 2)

    def test_cada_grupo_lleva_la_zona_mas_repetida(self):
        coordenadas = [[-70.65, -33.45], [-70.649, -33.45], [-70.648, -33.45], [-70.647, -33.45]]
        muestras = [
            {"s": 0, "color": "bajo", "zona": "urbana"},
            {"s": 100, "color": "alto", "zona": "autopista"},
            {"s": 190, "color": "alto", "zona": "autopista"},
            {"s": 280, "color": "alto", "zona": None},
        ]
        grupos = pintar(coordenadas, muestras)
        alto = next(grupo for grupo in grupos if grupo["nivel"] == "alto")
        self.assertEqual(alto["zona"], "autopista")
        self.assertEqual(grupos[0]["zona"], "urbana")

    def test_cada_grupo_lleva_el_tipo_de_siniestro_mas_repetido(self):
        coordenadas = [[-70.65, -33.45], [-70.649, -33.45], [-70.648, -33.45], [-70.647, -33.45]]
        muestras = [
            {"s": 0, "color": "bajo"},
            {"s": 100, "color": "alto", "tipo": "ATROPELLO"},
            {"s": 190, "color": "alto", "tipo": "ATROPELLO"},
            {"s": 280, "color": "alto", "tipo": "COLISION"},
        ]
        grupos = pintar(coordenadas, muestras)
        alto = next(grupo for grupo in grupos if grupo["nivel"] == "alto")
        self.assertEqual(alto["tipo"], "ATROPELLO")
        self.assertIsNone(grupos[0]["tipo"])

    def test_cada_grupo_suma_una_vez_los_siniestros_de_sus_tramos(self):
        coordenadas = [[-70.65, -33.45], [-70.649, -33.45], [-70.648, -33.45], [-70.647, -33.45]]
        muestras = [
            {"s": 0, "color": "bajo", "tramo_id": 1, "siniestros": 2},
            {"s": 100, "color": "alto", "tramo_id": 7, "siniestros": 12},
            {"s": 190, "color": "alto", "tramo_id": 7, "siniestros": 12},
            {"s": 280, "color": "alto", "tramo_id": 8, "siniestros": 5},
        ]
        grupos = pintar(coordenadas, muestras)
        alto = next(grupo for grupo in grupos if grupo["nivel"] == "alto")
        self.assertEqual(alto["siniestros"], 17)

    def test_sin_datos_de_tramo_no_hay_conteo(self):
        muestras = [{"s": 50, "color": "medio", "tramo_id": None, "siniestros": None}]
        self.assertIsNone(siniestros_de_grupo(muestras, "medio", 0, 100))

    def test_el_conteo_no_mezcla_tramos_de_otro_nivel(self):
        muestras = [
            {"s": 50, "color": "medio", "tramo_id": 3, "siniestros": 4},
            {"s": 90, "color": "alto", "tramo_id": 9, "siniestros": 30},
        ]
        self.assertEqual(siniestros_de_grupo(muestras, "medio", 0, 100), 4)

    def test_sin_zona_conocida_el_grupo_queda_urbano(self):
        grupos = pintar([[-70.65, -33.45], [-70.649, -33.45]], [{"s": 0, "color": "medio"}])
        self.assertEqual(grupos[0]["zona"], "urbana")

    def test_la_zona_viene_de_carabineros_y_no_de_la_clase_de_via(self):
        # La clase 'rural' de sql/004 es cualquier vía principal (la Alameda incluida).
        self.assertEqual(zona_de_muestra("rural", "urbana"), "urbana")
        self.assertEqual(zona_de_muestra("rural", None), "urbana")
        self.assertEqual(zona_de_muestra("urbana", "rural"), "rural")
        self.assertEqual(zona_de_muestra("autopista", "urbana"), "autopista")

    def test_resumen_cuenta_zonas_y_promedia_el_riesgo(self):
        resumen = resumir_muestras(
            [
                {"s": 0, "indice": 0.1, "color": "bajo", "tramo_id": 1, "distancia_m": 10},
                {"s": 100, "indice": 0.9, "color": "alto", "tramo_id": 2, "distancia_m": 10},
                {"s": 200, "indice": 0.9, "color": "alto", "tramo_id": 2, "distancia_m": 10},
            ]
        )
        self.assertEqual(resumen["zonas_altas"], 1)
        self.assertGreater(resumen["riesgo"], 0.1)

    def test_el_desvio_no_cae_sobre_la_recta(self):
        origen = (-70.67, -33.45)
        destino = (-70.60, -33.42)
        punto = desvio(origen, destino, 1, distancia_m=700)
        medio = ((origen[0] + destino[0]) / 2, (origen[1] + destino[1]) / 2)
        self.assertGreater(abs(punto[0] - medio[0]) + abs(punto[1] - medio[1]), 0.004)

    def test_muestreo_incluye_los_extremos(self):
        puntos = muestrear([[-70.65, -33.45], [-70.64, -33.45]], paso_m=50, max_puntos=20)
        self.assertGreaterEqual(len(puntos), 2)
        self.assertEqual(puntos[0]["lng"], -70.65)
        self.assertAlmostEqual(puntos[-1]["lng"], -70.64, places=5)


def _camino(distancia: float, coordenadas: list[list[float]]) -> dict:
    return {
        "distancia_metros": distancia,
        "duracion_segundos": distancia / 10,
        "coordenadas": coordenadas,
    }


if __name__ == "__main__":
    unittest.main()
