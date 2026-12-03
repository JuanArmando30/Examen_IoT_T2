"""Respaldo para mudar la base de servidor (app/db/respaldo.py): conversión de valores y DEFINER."""

import datetime as dt
import decimal

import pytest

from app.db.respaldo import _revisar_archivo, leer_encabezado, literal, sentencias, sin_definer


def test_literales_sql():
    assert literal(None) == "NULL"
    assert literal(True) == "1"
    assert literal(42) == "42"
    assert literal(decimal.Decimal("3.250")) == "3.250"
    assert literal(b"\x00\xff") == "X'00ff'"
    assert literal(b"") == "''"
    assert literal(dt.datetime(2026, 11, 30, 23, 59, 59, 123000)) == "'2026-11-30 23:59:59.123000'"
    assert literal(dt.date(2026, 12, 1)) == "'2026-12-01'"
    assert literal(dt.timedelta(hours=1, minutes=2, seconds=3)) == "'01:02:03'"
    assert literal({"b", "a"}) == "'a,b'"


def test_texto_escapa_comillas_barras_y_saltos():
    assert literal("O'Brien \\ \"x\"\n\r\0\x1a 🚜") == "'O\\'Brien \\\\ \"x\"\\n\\r\\0\\Z 🚜'"


def test_quita_definer_de_rds():
    assert sin_definer("CREATE DEFINER=`admin`@`%` PROCEDURE `sp_x`() BEGIN END") == \
        "CREATE PROCEDURE `sp_x`() BEGIN END"
    assert sin_definer("CREATE DEFINER=`a b`@`10.0.%` PROCEDURE p() SELECT 1") == "CREATE PROCEDURE p() SELECT 1"
    assert sin_definer("CREATE PROCEDURE p() SELECT 1") == "CREATE PROCEDURE p() SELECT 1"


def test_lee_el_encabezado(tmp_path):
    archivo = tmp_path / "r.sql"
    archivo.write_text("-- Respaldo de la base `x`\n-- conteo: vehiculos 3\n-- conteo: auditoria 120\n"
                       "-- procedimiento: sp_a\n\nSET NAMES utf8mb4;\n-- conteo: no_cuenta 9\n", encoding="utf-8")
    assert leer_encabezado(archivo) == ({"vehiculos": 3, "auditoria": 120}, ["sp_a"])


def test_parte_sentencias_respetando_delimiter():
    texto = (
        "-- Respaldo de la base `x`\n-- conteo: t 1\n\nSET NAMES utf8mb4;\n"
        "CREATE TABLE `t` (\n  `a` int NOT NULL,\n  `b` varchar(9)\n) ENGINE=InnoDB;\n"
        "INSERT INTO `t` (`a`,`b`) VALUES (1,'x;y'),(2,'fin;');\n"
        "DELIMITER ;;\nCREATE PROCEDURE p()\nBEGIN\n  -- comentario; dentro\n  SELECT 1;\n  SELECT 2;\nEND;;\n"
        "DELIMITER ;\nSET SESSION foreign_key_checks = 1;\n-- Fin del respaldo\n"
    )
    assert list(sentencias(texto.splitlines(keepends=True))) == [
        "SET NAMES utf8mb4",
        "CREATE TABLE `t` (\n  `a` int NOT NULL,\n  `b` varchar(9)\n) ENGINE=InnoDB",
        "INSERT INTO `t` (`a`,`b`) VALUES (1,'x;y'),(2,'fin;')",
        "CREATE PROCEDURE p()\nBEGIN\n  -- comentario; dentro\n  SELECT 1;\n  SELECT 2;\nEND",
        "SET SESSION foreign_key_checks = 1",
    ]


def test_archivo_cortado_no_se_restaura(tmp_path):
    with pytest.raises(ValueError):
        list(sentencias(["DELIMITER ;;\n", "CREATE PROCEDURE p()\n", "BEGIN\n"]))
    cortado = tmp_path / "cortado.sql"
    cortado.write_text("-- Respaldo de la base `x`\nSET NAMES utf8mb4;\nINSERT INTO t VALUES (1);\n", encoding="utf-8")
    assert "incompleto" in _revisar_archivo(cortado)
    ajeno = tmp_path / "ajeno.sql"
    ajeno.write_text("SELECT 1;\n-- Fin del respaldo\n", encoding="utf-8")
    assert "no es un respaldo" in _revisar_archivo(ajeno)
    completo = tmp_path / "ok.sql"
    completo.write_text("-- Respaldo de la base `x`\nSET NAMES utf8mb4;\n-- Fin del respaldo\n", encoding="utf-8")
    assert _revisar_archivo(completo) is None
