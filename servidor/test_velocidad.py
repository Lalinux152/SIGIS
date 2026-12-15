"""Elige la calle correcta cuando el GPS queda entre dos vías."""

from app.velocidad import elegir_calle


def test_sin_rumbo_elige_la_mas_cercana():
    local = {"distancia_m": 8, "azimut": 90, "oneway": "B", "nombre": "local"}
    autopista = {"distancia_m": 20, "azimut": 0, "oneway": "F", "nombre": "autopista"}
    elegida = elegir_calle([autopista, local], None)
    assert elegida["nombre"] == "local"


def test_con_rumbo_prefiere_la_calle_alineada():
    local = {"distancia_m": 6, "azimut": 90, "oneway": "B", "nombre": "local"}
    autopista = {"distancia_m": 22, "azimut": 10, "oneway": "F", "nombre": "autopista"}
    elegida = elegir_calle([local, autopista], 0)
    assert elegida["nombre"] == "autopista"


def test_una_via_no_acepta_el_sentido_contrario():
    ida = {"distancia_m": 10, "azimut": 0, "oneway": "F", "nombre": "ida"}
    vuelta = {"distancia_m": 12, "azimut": 180, "oneway": "F", "nombre": "vuelta"}
    elegida = elegir_calle([ida, vuelta], 180)
    assert elegida["nombre"] == "vuelta"


def test_si_dos_calles_coinciden_con_el_rumbo_gana_la_mas_cercana():
    autopista = {"distancia_m": 2, "azimut": 214, "oneway": "F", "nombre": "autopista"}
    paralela = {"distancia_m": 10, "azimut": 221, "oneway": "F", "nombre": "paralela"}
    elegida = elegir_calle([paralela, autopista], 220)
    assert elegida["nombre"] == "autopista"


def test_rumbo_muy_cruzado_vuelve_a_la_mas_cercana():
    local = {"distancia_m": 5, "azimut": 90, "oneway": "B", "nombre": "local"}
    otra = {"distancia_m": 30, "azimut": 80, "oneway": "B", "nombre": "otra"}
    elegida = elegir_calle([otra, local], 0)
    assert elegida["nombre"] == "local"


if __name__ == "__main__":
    test_sin_rumbo_elige_la_mas_cercana()
    test_con_rumbo_prefiere_la_calle_alineada()
    test_si_dos_calles_coinciden_con_el_rumbo_gana_la_mas_cercana()
    test_una_via_no_acepta_el_sentido_contrario()
    test_rumbo_muy_cruzado_vuelve_a_la_mas_cercana()
    print("velocidad ok")
