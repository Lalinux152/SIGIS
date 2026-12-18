"""El mapa pintado se recorta por la vista y no se vuelve a calcular."""

from app.cuadras_pintadas import MAX_CUADRAS_VISTA, MapaCuadras, feature_cuadra


def _cuadrado(lng: float, lat: float, lado: float = 0.001) -> dict:
    return {
        "type": "Polygon",
        "coordinates": [[
            [lng, lat],
            [lng + lado, lat],
            [lng + lado, lat + lado],
            [lng, lat + lado],
            [lng, lat],
        ]],
    }


def _mapa_con(*origenes: tuple[float, float]) -> MapaCuadras:
    mapa = MapaCuadras(total_siniestros=10)
    for lng, lat in origenes:
        mapa.agregar(
            feature_cuadra(
                cantidad=0,
                fallecidos=0,
                con_muertos=0,
                area_m2=10_000,
                lng=lng,
                lat=lat,
                geometria=_cuadrado(lng, lat),
            ),
            lng,
            lat,
            lng + 0.001,
            lat + 0.001,
        )
    return mapa


def test_sin_siniestros_queda_en_verde():
    feature = feature_cuadra(
        cantidad=0,
        fallecidos=0,
        con_muertos=0,
        area_m2=10_000,
        lng=-70.6,
        lat=-33.4,
        geometria=_cuadrado(-70.6, -33.4),
    )
    assert feature["properties"]["nivel_zona"] == "bajo"
    assert feature["properties"]["achurado"] is False
    assert feature["properties"]["titulo"] == "Cuadra sin siniestros"


def test_mayoria_de_fallecidos_achura_la_cuadra():
    feature = feature_cuadra(
        cantidad=10,
        fallecidos=8,
        con_muertos=8,
        area_m2=40_000,
        lng=-70.6,
        lat=-33.4,
        geometria=_cuadrado(-70.6, -33.4),
    )
    assert feature["properties"]["nivel_zona"] == "alto"
    assert feature["properties"]["achurado"] is True
    assert feature["properties"]["radio"] == 200


def test_la_vista_devuelve_solo_las_cuadras_de_ese_recorte():
    mapa = _mapa_con((-70.60, -33.40), (-70.20, -33.10))
    cuerpo = mapa.vista([(-70.61, -33.41, -70.59, -33.39)])
    assert cuerpo["devueltos"] == 1
    assert cuerpo["paso"] == "listo"
    assert cuerpo["geojson"]["features"][0]["properties"]["lng"] == -70.60
    assert cuerpo["total"] == 10


def test_una_vista_amplia_no_manda_el_geojson():
    mapa = MapaCuadras(total_siniestros=3)
    for i in range(MAX_CUADRAS_VISTA + 1):
        lng = -71.0 + (i % 50) * 0.001
        lat = -34.0 + (i // 50) * 0.001
        mapa.agregar(
            feature_cuadra(
                cantidad=1,
                fallecidos=0,
                con_muertos=0,
                area_m2=10_000,
                lng=lng,
                lat=lat,
                geometria=_cuadrado(lng, lat, 0.0004),
            ),
            lng,
            lat,
            lng + 0.0004,
            lat + 0.0004,
        )
    cuerpo = mapa.vista([(-71.1, -34.1, -70.0, -33.0)])
    assert cuerpo["paso"] == "zoom"
    assert cuerpo["devueltos"] == 0
    assert cuerpo["geojson"]["features"] == []
    assert cuerpo["en_vista"] == MAX_CUADRAS_VISTA + 1
    assert "Acercá el mapa" in cuerpo["aviso"]


def test_la_cuadra_lleva_su_id_para_pedir_el_resumen():
    feature = feature_cuadra(
        cantidad=3,
        fallecidos=0,
        con_muertos=0,
        area_m2=10_000,
        lng=-70.6,
        lat=-33.4,
        geometria=_cuadrado(-70.6, -33.4),
        cuadra_id=4471,
    )
    assert feature["properties"]["cuadra_id"] == 4471
