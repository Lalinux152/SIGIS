"""Pruebas del planificador RED con una red chica, sin descargar el GTFS."""

from app.red import Parada, Recorrido, Red, RedError, envolver_opcion, planificar_puntos


def red_de_prueba() -> Red:
    paradas = {
        "A": Parada("A", "Origen", -33.45, -70.66, ""),
        "B": Parada("B", "Centro", -33.44, -70.64, "EST"),
        "B2": Parada("B2", "Centro andén 2", -33.4401, -70.6401, "EST"),
        "C": Parada("C", "Destino", -33.43, -70.62, ""),
    }
    recorridos = [
        Recorrido("210", "Maipú", "bus", ["A", "B"], []),
        Recorrido("L1", "Los Dominicos", "metro", ["B2", "C"], [(-70.6401, -33.4401), (-70.63, -33.435), (-70.62, -33.43)]),
    ]
    por_parada = {
        "A": [(0, 0)],
        "B": [(0, 1)],
        "B2": [(1, 0)],
        "C": [(1, 1)],
    }
    familia = {"A": ["A"], "B": ["B", "B2"], "B2": ["B", "B2"], "C": ["C"]}
    return Red(paradas, recorridos, por_parada, familia, "prueba")


def test_transbordo_entre_bus_y_metro():
    plan = planificar_puntos(red_de_prueba(), -33.4502, -70.6602, -33.4302, -70.6202)
    assert plan["ok"] is True
    texto = " ".join(paso["instruccion"] for paso in plan["pasos"])
    assert "210" in texto
    assert "L1" in texto
    assert len(plan["coordenadas"]) >= 2


def test_la_opcion_entra_en_el_mismo_formato():
    plan = planificar_puntos(red_de_prueba(), -33.4502, -70.6602, -33.4302, -70.6202)
    cuerpo = envolver_opcion(plan)
    assert cuerpo["ok"] is True
    assert cuerpo["perfil"] == "red"
    opcion = cuerpo["opciones"][0]
    assert opcion["rol"] == "red"
    assert opcion["etiqueta"] == "210 · L1"
    assert opcion["subtitulo"] == "Con transbordo"
    texto = " ".join(paso["instruccion"] for paso in opcion["pasos"])
    assert "bus 210" in texto
    assert "metro L1" in texto
    assert "transbordo" in texto.lower()
    assert opcion["tramos"][0]["nivel"] == "red"
    assert len(opcion["tramos"][0]["coordinates"]) >= 2


def test_fuera_de_la_red():
    try:
        planificar_puntos(red_de_prueba(), 0, 0, 1, 1)
    except RedError as exc:
        assert "RED" in str(exc)
    else:
        raise AssertionError("tendría que fallar lejos de Santiago")


if __name__ == "__main__":
    test_transbordo_entre_bus_y_metro()
    test_la_opcion_entra_en_el_mismo_formato()
    test_fuera_de_la_red()
    print("red ok")
