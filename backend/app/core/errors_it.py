"""Messaggi di validazione in italiano (risposte 422 dell'API).

FastAPI restituisce gli errori di Pydantic in inglese («Input should be greater
than or equal to 1800»). L'handler in ``main.py`` mantiene la stessa forma
(``detail`` = lista con ``loc``/``type``/``msg``) ma riscrive ``msg`` in
italiano, con il nome del campo come appare nell'app.
"""
from __future__ import annotations

from typing import Any, Dict

FIELD_LABELS: Dict[str, str] = {
    "anno_costruzione": "Anno di costruzione",
    "anno_generatore": "Anno del generatore",
    "square_meters": "Superficie utile",
    "avg_height": "Altezza netta",
    "numero_piani": "Piani riscaldati",
    "lati_esposti": "Lati esposti",
    "superficie_finestrata": "Superficie finestrata",
    "potenza_kw": "Potenza del generatore",
    "fotovoltaico_kwp": "Fotovoltaico",
    "isolamento_pareti_cm": "Isolamento pareti",
    "isolamento_copertura_cm": "Isolamento copertura",
    "isolamento_pavimento_cm": "Isolamento pavimento",
    "comune": "Comune",
    "provincia": "Provincia",
    "foglio": "Foglio",
    "particella": "Particella",
    "subalterno": "Subalterno",
    "categoria": "Categoria catastale",
    "superficie_mq": "Superficie catastale",
    "rendita_euro": "Rendita",
    "email": "Email",
    "password": "Password",
    "accept_terms": "Accettazione dei termini",
    "message": "Messaggio",
    "text": "Testo dettato",
    "context": "Contesto (dove eri nell'app)",
    "logo": "Logo",
    "title": "Riferimento pratica",
    "client_name": "Cliente",
    "address": "Indirizzo",
    "notes": "Note",
    "photos": "Foto",
    "additional_photos": "Foto aggiuntive",
    "cop": "COP della pompa di calore",
}


def _label(loc: Any) -> str:
    parts = [p for p in (loc or []) if isinstance(p, str) and p not in ("body", "query", "path")]
    for part in reversed(parts):
        if part in FIELD_LABELS:
            return FIELD_LABELS[part]
    return parts[-1].replace("_", " ").capitalize() if parts else "Dato"


def italian_message(err: Dict[str, Any]) -> str:
    kind = err.get("type", "")
    ctx = err.get("ctx") or {}
    field = _label(err.get("loc"))
    if kind == "extra_forbidden":
        return f"{field}: campo non previsto"
    if kind == "missing":
        return f"{field}: obbligatorio"
    if kind in ("greater_than_equal", "greater_than"):
        return f"{field}: deve essere almeno {ctx.get('ge', ctx.get('gt'))}"
    if kind in ("less_than_equal", "less_than"):
        return f"{field}: deve essere al massimo {ctx.get('le', ctx.get('lt'))}"
    if kind == "string_too_long":
        return f"{field}: troppo lungo (massimo {ctx.get('max_length')} caratteri)"
    if kind == "string_too_short":
        return f"{field}: troppo corto (minimo {ctx.get('min_length')} caratteri)"
    if kind in ("int_parsing", "int_type", "int_from_float"):
        return f"{field}: serve un numero intero"
    if kind in ("float_parsing", "float_type"):
        return f"{field}: serve un numero (usa il punto per i decimali)"
    if kind in ("bool_parsing", "bool_type"):
        return f"{field}: serve sì o no"
    if kind in ("literal_error", "enum"):
        expected = ctx.get("expected")
        if isinstance(expected, str):
            expected = expected.replace(" or ", " o ")
        return f"{field}: valore non ammesso" + (f" (ammessi: {expected})" if expected else "")
    if kind == "too_long":
        return f"{field}: troppi elementi (massimo {ctx.get('max_length')})"
    if kind in ("uuid_parsing", "uuid_type"):
        return f"{field}: identificativo non valido"
    if kind == "value_error":
        return f"{field}: valore non valido"
    if kind == "json_invalid":
        return "Richiesta non leggibile (JSON non valido)"
    return f"{field}: valore non valido"
