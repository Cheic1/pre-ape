"""Controllo dei dati prima dell'export CENED (``GET /surveys/{id}/cened-check``).

Il file .zip per CENED+2.0 esce sempre (con valori di default dove serve), ma
alcuni dati mancanti fanno fallire l'import o la conversione in CENED, altri
vanno solo verificati. ``check_cened(survey)`` è pura e li divide in:

* ``errors`` – bloccano o rendono inutile l'import (comune non riconosciuto,
  quindi niente codice ISTAT; foglio/particella mancanti; nessuna unità
  climatizzata; stima non calcolata);
* ``warnings`` – valori di default scritti nel file e dati che CENED non riceve
  dal file (da inserire a mano).

``ready`` è vero quando non ci sono errori. È un aiuto al tecnico: la stima
resta preliminare e il calcolo dell'APE si fa in CENED.
"""
from __future__ import annotations

from typing import List, Literal, Optional

from pydantic import BaseModel

from app.core.cened.xml_export import build_calcolo_xml_20, build_cened_xml_12, _Data, _is_heated, _parse_units

LOMBARDIA = "Lombardia"


class CheckItem(BaseModel):
    field: Optional[str] = None
    message: str


class CenedCheck(BaseModel):
    ready: bool
    format: Literal["2.0", "1.2"]
    errors: List[CheckItem]
    warnings: List[CheckItem]


def check_cened(survey, format: Literal["2.0", "1.2"] = "1.2") -> CenedCheck:
    errors: List[CheckItem] = []
    warnings: List[CheckItem] = []

    data = _Data(survey)
    if data.comune is None:
        errors.append(CheckItem(
            field="comune",
            message="Comune non riconosciuto: CENED richiede il codice ISTAT per i dati "
                    "climatici. Indica il comune (e la provincia) nei dati generali o catastali."))
    elif data.comune.regione and data.comune.regione != LOMBARDIA:
        errors.append(CheckItem(
            field="comune",
            message=f"{data.comune.nome} ({data.comune.provincia}) non è in Lombardia: "
                    "CENED+2.0 certifica solo immobili lombardi."))

    units = _parse_units(getattr(survey, "cadastral", None))
    if not units or not any(u.foglio and u.particella for u in units):
        errors.append(CheckItem(
            field="cadastral",
            message="Dati catastali mancanti: servono almeno foglio e particella "
                    "(carica la visura o inseriscili a mano)."))
    else:
        if units and not any(_is_heated(u) for u in units):
            errors.append(CheckItem(
                field="cadastral",
                message="Nessuna unità climatizzata: le categorie catastali indicate non sono "
                        "residenziali (A/1…A/9, A/11), quindi non c'è nulla da esportare."))
        for u in units:
            if (u.foglio or u.particella) and not u.subalterno and _is_heated(u):
                errors.append(CheckItem(
                    field="cadastral",
                    message=f"Subalterno mancante per foglio {u.foglio or '?'} "
                            f"particella {u.particella or '?'}: CENED lo usa per la zona termica."))
        heated_area = sum(u.superficie_mq or 0 for u in units if _is_heated(u))
        surveyed = getattr(survey, "square_meters", None)
        if heated_area and not surveyed:
            warnings.append(CheckItem(
                field="square_meters",
                message=f"Superficie utile non rilevata: la stima usa l'85% della superficie "
                        f"catastale ({heated_area:g} m²). Misurala per un risultato affidabile."))
        elif heated_area and surveyed and abs(surveyed - heated_area) / heated_area > 0.2:
            warnings.append(CheckItem(
                field="square_meters",
                message=f"Superficie rilevata {surveyed:g} m² molto diversa da quella catastale "
                        f"delle unità climatizzate ({heated_area:g} m²): verificala."))

    if getattr(survey, "energy_result", None) is None:
        errors.append(CheckItem(
            field="energy_result",
            message="Stima non calcolata: salva il sopralluogo dopo aver compilato l'edificio."))

    if not (getattr(survey, "address", None) or "").strip() and not any(u.indirizzo for u in units):
        warnings.append(CheckItem(field="address", message="Indirizzo dell'immobile mancante."))

    b = data.b
    flat = b.tipologia in (None, "appartamento")
    if flat and b.piano in ("intermedio", "terra") and b.copertura:
        warnings.append(CheckItem(
            field="building",
            message=f"Tipo di copertura indicato ma l'alloggio è al piano {b.piano}: il tetto "
                    "non disperde verso l'esterno e il dato viene ignorato. Verifica il piano."))
    if flat and b.piano in ("intermedio", "ultimo") and b.pavimento:
        warnings.append(CheckItem(
            field="building",
            message=f"Tipo di pavimento indicato ma l'alloggio è al piano {b.piano}: il solaio "
                    "verso un altro alloggio non disperde e il dato viene ignorato. Se sotto c'è "
                    "una cantina o un portico, come posizione dell'alloggio scegli «Piano terra» o «Cielo-terra»."))
    result = getattr(survey, "energy_result", None) or {}
    for note in result.get("note") or []:
        if isinstance(note, str) and note.startswith(("Zona climatica", "Combustibile", "COP",
                                                      "Quota del secondo")):
            warnings.append(CheckItem(field="building", message=note))
    if flat and b.piano == "intermedio" and (b.isolamento_copertura_cm or 0) > 0:
        warnings.append(CheckItem(
            field="building",
            message="Piano intermedio con isolamento della copertura indicato: in un "
                    "appartamento intermedio il tetto non disperde, il dato viene ignorato. "
                    "Verifica il piano."))
    if flat and b.piano == "intermedio" and (b.isolamento_pavimento_cm or 0) > 0:
        warnings.append(CheckItem(
            field="building",
            message="Piano intermedio con isolamento del pavimento indicato: il solaio verso "
                    "un altro alloggio riscaldato non disperde, il dato viene ignorato."))

    build = build_calcolo_xml_20 if format == "2.0" else build_cened_xml_12
    xml = build(survey)
    seen = set()
    for text in xml.defaults:
        if text in seen or text.startswith(("Configurazione calcolo", "Proprietà/uso pubblico",
                                            "Comune/codice ISTAT", "Foglio/particella",
                                            "Numero proprietari", "Destinazione d'uso")):
            continue  # scelte fisse del formato o già fra gli errori
        seen.add(text)
        warnings.append(CheckItem(message=f"Valore di default nel file, da verificare: {text}"))
    for text in xml.missing:
        if text.startswith(("Rendimenti", "Unità catastale")):
            continue  # sempre calcolati da CENED / unità non riscaldate escluse di proposito
        if text not in seen:
            seen.add(text)
            warnings.append(CheckItem(message=f"Non esportato, da inserire in CENED: {text}"))

    # Il file è sempre uno schema da completare: lo diciamo per primo.
    warnings.insert(0, CheckItem(
        message="Il file contiene dati generali, catasto, zona e generatore. Strutture "
                "opache e serramenti vanno inseriti in CENED: usa la sezione «Involucro» della "
                "scheda CENED (superfici e trasmittanze stimate)."))
    warnings = [w for w in warnings if not w.message.startswith(
        "Non esportato, da inserire in CENED: Strutture opache")]
    return CenedCheck(ready=not errors, format=format, errors=errors, warnings=warnings)
