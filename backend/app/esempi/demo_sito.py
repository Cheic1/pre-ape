"""Dati della pagina /demo del sito (``site/demo-data.js``).

I numeri della demo pubblica escono dal motore di calcolo vero, sulle pratiche
inventate di :data:`app.esempi.PRATICHE`. Se il motore cambia, rigenerali::

    cd backend && python -m app.esempi.demo_sito

``tests/test_static.py`` fallisce quando il file non e' aggiornato.
"""
from __future__ import annotations

import json
from pathlib import Path

from app.core import energy
from app.core.energy.inputs import BuildingInputs
from app.esempi import PRATICHE

FILE = Path(__file__).resolve().parents[3] / "site" / "demo-data.js"

CASE = {
    "milano": ("Appartamento anni '60, Milano",
               "78 m\u00b2, terzo piano, caldaia del 1998, finestre a vetro singolo"),
    "seriate": ("Villetta 1985, Seriate",
                "145 m\u00b2 su due piani, caldaia a condensazione, sottotetto non isolato"),
    "brescia": ("Condominio con teleriscaldamento, Brescia",
                "92 m\u00b2 all'ultimo piano, anno 1975, acqua calda con boiler elettrico"),
}


def genera() -> str:
    out = []
    for chiave, (titolo, descrizione) in CASE.items():
        p = next(x for x in PRATICHE if x["title"].endswith(titolo))
        r = energy.compute(
            BuildingInputs(**p["building"]), square_meters=p["square_meters"],
            avg_height=p["avg_height"], address=p["address"],
            latitude=p["latitude"], longitude=p["longitude"])
        out.append({
            "id": chiave, "titolo": titolo, "descrizione": descrizione,
            "classe": r["classe"], "ep": r["ep"]["gl_nren"],
            "spesa": r["costo_annuo_eur"], "co2": r["co2_kg_anno"],
            "interventi": [{
                "nome": i["intervento"], "classe": i["classe"], "ep": i["ep_gl_nren"],
                "risparmio": i["risparmio_annuo_eur"], "costo": i["investimento_eur"],
                "incentivo": i["incentivo_eur"],
                "rientro": i["tempo_ritorno_netto_anni"] if i["incentivo_eur"]
                else i["tempo_ritorno_anni"],
            } for i in r["interventi"]],
        })
    return ("// Generato da `python -m app.esempi.demo_sito` (backend): non modificare a mano.\n"
            "window.PREAPE_DEMO = " + json.dumps(out, ensure_ascii=False, indent=1) + ";\n")


if __name__ == "__main__":
    FILE.write_text(genera(), encoding="utf-8")
    print(f"scritto {FILE}")
