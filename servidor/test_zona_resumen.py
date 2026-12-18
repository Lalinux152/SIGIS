"""El panel de zona resume la misma cuadra que cuenta su título."""

from app.cuadras_pintadas import _SQL_PINTAR
from app.main import DISTANCIA_CUADRA_METROS, zona_resumen_sql


def test_con_cuadra_usa_la_cuadra_y_no_el_circulo():
    sql, params, alcance = zona_resumen_sql(4471, -70.6, -33.4, 350)
    assert alcance == "cuadra"
    assert "cuadras_rm" in sql
    assert params == (DISTANCIA_CUADRA_METROS, 4471)


def test_sin_cuadra_usa_el_circulo_alrededor_del_punto():
    sql, params, alcance = zona_resumen_sql(None, -70.6, -33.4, 350)
    assert alcance == "radio"
    assert "cuadras_rm" not in sql
    assert params == (-70.6, -33.4, 350)


def test_la_distancia_es_la_misma_con_la_que_se_pinta_la_cuadra():
    assert f"s.geom::geography, {DISTANCIA_CUADRA_METROS})" in _SQL_PINTAR
