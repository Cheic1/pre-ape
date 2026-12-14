"""Dettatura del sopralluogo: testo libero (parlato o scritto) → campi del wizard.

Il geometra detta, ad esempio, «villetta del 1975 su due piani, muri in mattoni
forati da 30 centimetri, caldaia a metano del 2008 da 24 kW, termosifoni con
valvole termostatiche, infissi in PVC doppio vetro». Due strade:

- **regole** (sempre disponibili): espressioni regolari sul testo italiano;
- **LLM** (se ``LLM_BASE_URL``/``LLM_MODEL`` sono configurati): un modello
  compatibile OpenAI legge il testo e restituisce JSON; i valori passano dalla
  stessa validazione di ``BuildingInputs``, quindi un valore non ammesso viene
  scartato e non arriva mai al motore.

Il risultato è solo una **proposta**: l'app la mostra e il tecnico sceglie cosa
applicare. Al modello si manda solo il testo dettato (nessun dato dell'account).
"""
from __future__ import annotations

import json
import logging
import re
import unicodedata
import urllib.request
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Tuple, get_args

from pydantic import ValidationError

from app.core.energy.inputs import BuildingInputs

logger = logging.getLogger(__name__)

MAX_TEXT = 4000

# Campi del sopralluogo fuori dal blocco building
SURVEY_FIELDS = {"square_meters", "avg_height"}

LABELS: Dict[str, str] = {
    "comune": "Comune", "provincia": "Provincia", "tipologia": "Tipologia",
    "anno_costruzione": "Anno di costruzione", "piano": "Posizione dell'alloggio",
    "numero_piani": "Piani riscaldati", "lati_esposti": "Lati esposti",
    "orientamento": "Orientamento", "abitazione_principale": "Abitazione principale",
    "muratura": "Muratura", "spessore_muri": "Spessore muri",
    "isolamento_pareti_cm": "Isolamento pareti (cm)", "copertura": "Copertura",
    "isolamento_copertura_cm": "Isolamento copertura (cm)", "pavimento": "Pavimento",
    "isolamento_pavimento_cm": "Isolamento pavimento (cm)", "telaio": "Telaio infissi",
    "vetro": "Vetro", "generatore": "Generatore", "combustibile": "Combustibile",
    "cop": "COP", "generatore_integrazione": "Secondo generatore",
    "quota_integrazione_pct": "Quota secondo generatore (%)",
    "anno_generatore": "Anno generatore", "potenza_kw": "Potenza (kW)",
    "impianto": "Impianto", "terminali": "Terminali", "regolazione": "Regolazione",
    "acs": "Acqua calda sanitaria", "solare_termico": "Solare termico",
    "raffrescamento": "Raffrescamento", "fotovoltaico_kwp": "Fotovoltaico (kWp)",
    "vmc": "Ventilazione", "square_meters": "Superficie utile (m²)",
    "avg_height": "Altezza netta (m)",
}

_WORDS = {"un": 1, "uno": 1, "una": 1, "due": 2, "tre": 3, "quattro": 4, "cinque": 5,
          "sei": 6, "sette": 7, "otto": 8, "nove": 9, "dieci": 10, "dodici": 12,
          "quindici": 15, "venti": 20}
_ORD = {"primo": 1, "secondo": 2, "terzo": 3, "quarto": 4, "quinto": 5, "sesto": 6}
NUM = r"(\d+(?:[.,]\d+)?|" + "|".join(sorted(_WORDS, key=len, reverse=True)) + r")"


@dataclass
class Proposal:
    building: Dict[str, Any] = field(default_factory=dict)
    survey: Dict[str, Any] = field(default_factory=dict)
    evidence: Dict[str, str] = field(default_factory=dict)  # campo → frase riconosciuta


def _norm(text: str) -> str:
    t = unicodedata.normalize("NFKD", text.lower())
    t = "".join(c for c in t if not unicodedata.combining(c))
    t = t.replace("’", "'").replace("°", " ")
    return re.sub(r"\s+", " ", t)


def _num(s: str) -> float:
    s = s.strip()
    if s in _WORDS:
        return float(_WORDS[s])
    return float(s.replace(",", "."))


def _set(p: Proposal, key: str, value: Any, m: Optional[re.Match]) -> None:
    if key in p.building or key in p.survey:
        return  # vale la prima menzione
    target = p.survey if key in SURVEY_FIELDS else p.building
    target[key] = value
    if m is not None:
        p.evidence[key] = m.group(0).strip()


def _first(p: Proposal, t: str, key: str, rules: List[Tuple[str, Any]]) -> None:
    for pattern, value in rules:
        m = re.search(pattern, t)
        if m:
            _set(p, key, value(m) if callable(value) else value, m)
            return


_PLACE = re.compile(
    r"\b(?:nel comune di|in comune di|comune di|a|ad|in)\s+([A-ZÀ-Ý][\wÀ-ÿ'’-]*(?:\s+[\wÀ-ÿ'’-]+){0,3})")


def _comune(p: Proposal, text: str) -> None:
    """Comune citato («a Mortara», «comune di Gavirate (VA)»): solo se è nella
    tabella climatica, così non si scambia una parola qualunque per un comune."""
    from app.core.energy import climate

    for m in _PLACE.finditer(text or ""):
        words = re.split(r"\s+", m.group(1).strip(" ,.;"))
        prov = None
        after = text[m.end():m.end() + 6]
        pm = re.match(r"\s*\(([A-Za-z]{2})\)", after)
        if pm:
            prov = pm.group(1).upper()
        for n in range(len(words), 0, -1):
            cand = " ".join(words[:n])
            found = climate.find(cand, prov)
            if found is not None:
                p.building["comune"] = found.nome
                p.building["provincia"] = found.provincia
                p.evidence["comune"] = m.group(0)[: m.group(0).find(words[0])] + cand
                return


def parse_rules(text: str) -> Proposal:
    """Riconoscimento a regole: prudente, prende solo frasi esplicite."""
    t = _norm(text)
    p = Proposal()
    _comune(p, text)

    # --- superficie, altezza
    m = re.search(NUM + r" ?(?:mq|m2|m²|metri quadr[ai]ti?|metri quadri)", t)
    if m:
        _set(p, "square_meters", _num(m.group(1)), m)
    m = re.search(r"(?:altezza|h)(?: netta| interna| dei locali)?(?: di| da)? (\d[.,]\d{1,2})(?: ?m(?:etri)?)?", t)
    if m and 2.0 <= _num(m.group(1)) <= 5.0:
        _set(p, "avg_height", _num(m.group(1)), m)

    # --- edificio
    _first(p, t, "tipologia", [
        (r"\bvillett[ae]\b|\bvilla\b|casa singola|casa indipendente", "villetta"),
        (r"\bbifamiliare\b", "bifamiliare"),
        (r"\ba schiera\b|\bschiera\b", "schiera"),
        (r"\bappartament[oi]\b|\bcondomini", "appartamento"),
    ])
    _first(p, t, "anno_costruzione", [
        (r"(?:costruit[aoie]|edificat[aoie]|realizzat[aoie]|anno di costruzione|risale al)(?: nel| al| intorno al)? (1[89]\d\d|20[0-3]\d)",
         lambda m: int(m.group(1))),
        (r"(?:villett[ae]|villa|casa|palazzin[ae]|condominio|edificio|appartamento|bifamiliare|schiera) (?:degli |del |dei )?(?:anni )?(1[89]\d\d|20[0-3]\d)\b",
         lambda m: int(m.group(1))),
        (r"anni '?([2-9]0)\b", lambda m: 1900 + int(m.group(1)) + 5),
    ])
    _first(p, t, "piano", [
        (r"cielo[- ]terra", "unico"),
        (r"piano terra|piano rialzato|al pian terreno", "terra"),
        (r"ultimo piano|sottotetto abitato|mansarda", "ultimo"),
        (r"piano intermedio|(?:primo|secondo|terzo|quarto|quinto|\d+) piano", "intermedio"),
    ])
    m = re.search(r"su " + NUM + r" piani", t)
    if m and 1 <= _num(m.group(1)) <= 6:
        _set(p, "numero_piani", int(_num(m.group(1))), m)
    m = re.search(NUM + r" lati (?:esposti|liberi|verso l'esterno|disperdenti)", t)
    if m and 1 <= _num(m.group(1)) <= 4:
        _set(p, "lati_esposti", int(_num(m.group(1))), m)
    _first(p, t, "orientamento", [
        (r"est[- ]ovest", "est_ovest"),
        (r"(?:esposto|esposta|affacci\w*|orientat\w*) (?:a |verso )?sud", "sud"),
        (r"(?:esposto|esposta|affacci\w*|orientat\w*) (?:a |verso )?nord", "nord"),
    ])
    _first(p, t, "abitazione_principale", [
        (r"seconda casa|casa vacanze|non e (?:la )?(?:prima casa|abitazione principale)", False),
        (r"prima casa|abitazione principale", True),
    ])

    # --- involucro
    _first(p, t, "muratura", [
        (r"cemento armato|prefabbricat|pannelli in c\.?a", "cemento_armato"),
        (r"(?:mattoni|laterizi) forati|cassa vuota|doppio muro", "mattoni_forati"),
        (r"mattoni pieni|muratura piena", "mattoni_pieni"),
        (r"alveolat|poroton", "laterizio_alveolato"),
        (r"blocchi(?: di)? cemento|blocchetti", "blocchi_cemento"),
        (r"(?:muri|muratura|muratur\w*) (?:in |di )?pietra|in sasso|\bin pietra\b", "pietra"),
        (r"(?:casa|struttura|muri) in legno|x-?lam", "legno"),
    ])
    m = re.search(r"(?:muri|muro|muratura|pareti)[^.;]{0,40}?(\d{2}) ?(?:cm|centimetri)", t)
    if m and re.search(r"cappotto|isolat", m.group(0)):
        m = None
    if m:
        cm = int(m.group(1))
        _set(p, "spessore_muri", "<30cm" if cm < 30 else "30-40cm" if cm <= 40 else ">40cm", m)
    _first(p, t, "isolamento_pareti_cm", [
        (r"cappotto (?:da |di )?(\d{1,2}) ?(?:cm|centimetri)", lambda m: int(m.group(1))),
        (r"(?:pareti|muri) isolat\w* (?:con |da |di )?(\d{1,2}) ?(?:cm|centimetri)", lambda m: int(m.group(1))),
        (r"(?:pareti|muri|muratura)[^.;]{0,50}(?:non isolat\w*|senza isolamento)|senza cappotto|nessun isolamento", 0),
    ])
    _first(p, t, "copertura", [
        (r"tetto piano|terrazzo|lastrico", "terrazzo"),
        (r"mansarda|falda abitata|sottotetto abitato", "falda_abitata"),
        (r"sottotetto", "sottotetto"),
    ])
    _first(p, t, "isolamento_copertura_cm", [
        (r"(?:tetto|copertura|sottotetto) isolat\w* (?:con |da |di )?(\d{1,2}) ?(?:cm|centimetri)",
         lambda m: int(m.group(1))),
        (r"(?:tetto|copertura) (?:non isolat\w*|senza isolamento)", 0),
    ])
    _first(p, t, "pavimento", [
        (r"(?:sopra|su) (?:la |una |il |un )?(?:cantin\w*|garage|box|locale non riscaldato)", "cantina"),
        (r"contro ?terra|su terreno|sul terreno|vespaio", "terreno"),
        (r"(?:sopra|su) (?:un |il )?(?:portico|pilotis|passaggio)", "esterno"),
    ])
    _first(p, t, "isolamento_pavimento_cm", [
        (r"(?:pavimento|solaio) isolat\w* (?:con |da |di )?(\d{1,2}) ?(?:cm|centimetri)",
         lambda m: int(m.group(1))),
    ])
    win = r"(?:infissi|serramenti|finestre|telai?)"
    _first(p, t, "telaio", [
        (win + r"[^.;]{0,25}taglio termico|alluminio a taglio termico", "Alluminio TT"),
        (win + r"[^.;]{0,15}\b(?:in )?pvc\b|\bpvc\b", "PVC"),
        (win + r"[^.;]{0,15}\b(?:in )?legno\b", "Legno"),
        (win + r"[^.;]{0,15}\b(?:in )?alluminio\b", "Alluminio"),
        (win + r"[^.;]{0,15}\b(?:in )?ferro\b", "Ferro"),
    ])
    _first(p, t, "vetro", [
        (r"basso ?emissiv", "Doppio basso emissivo"),
        (r"triplo vetro|vetro triplo|tripla camera", "Triplo"),
        (r"doppio vetro|vetro doppio|vetrocamera", "Doppio"),
        (r"vetro (?:singolo|semplice)|vetri singoli|singolo vetro", "Singolo"),
    ])

    # --- impianti
    _first(p, t, "generatore", [
        (r"caldaia (?:a )?condensazione", "caldaia_condensazione"),
        (r"pompa di calore geotermica|geotermi", "pompa_calore_geotermica"),
        (r"caldaia a (?:pellet|biomassa|legna|cippato)", "caldaia_biomassa"),
        (r"pompa di calore", "pompa_calore_aria_acqua"),
        (r"stufa a pellet", "stufa_pellet"),
        (r"stufa a legna|camino|termocamino", "stufa_legna"),
        (r"teleriscaldamento", "teleriscaldamento"),
        (r"radiatori elettrici|stufette elettriche|termoconvettori elettrici", "radiatori_elettrici"),
        (r"riscalda\w* (?:solo )?con (?:gli )?split|solo split|climatizzatori? per (?:il )?riscaldamento", "split_aria_aria"),
        (r"caldaia(?: tradizionale| vecchia| standard| a gas| a metano| murale| a basamento)?", "caldaia_tradizionale"),
    ])
    _first(p, t, "combustibile", [
        (r"\bgpl\b", "gpl"),
        (r"gasolio|nafta", "gasolio"),
        (r"\bpellet\b", "pellet"),
        (r"\blegna\b", "legna"),
        (r"metano|a gas\b", "metano"),
    ])
    _first(p, t, "anno_generatore", [
        (r"(?:caldaia|pompa di calore|generatore|stufa)[^.;]{0,30}(?:del|installat\w* nel|anno|dal) (19[5-9]\d|20\d\d)",
         lambda m: int(m.group(1))),
    ])
    m = re.search(r"(\d+(?:[.,]\d+)?) ?(?:kw|kilowatt)\b(?!p| di picco)", t)
    if m and not re.search(r"fotovolt\w*[^.;]{0,20}$", t[:m.start()]):
        _set(p, "potenza_kw", _num(m.group(1)), m)
    m = re.search(r"\bcop (?:di |pari a |nominale )?(\d[.,]\d)", t)
    if m and 1.5 <= _num(m.group(1)) <= 8:
        _set(p, "cop", _num(m.group(1)), m)
    _first(p, t, "impianto", [
        (r"centralizzat", "centralizzato"),
        (r"autonom", "autonomo"),
    ])
    _first(p, t, "terminali", [
        (r"(?:riscaldamento|pannelli|impianto) (?:radiante )?a pavimento|pavimento radiante", "pavimento"),
        (r"ventilconvettori|fan ?coil", "ventilconvettori"),
        (r"termosifoni|radiatori(?! elettrici)", "radiatori"),
    ])
    _first(p, t, "regolazione", [
        (r"sonda esterna|climatica", "climatica_valvole"),
        (r"valvole termostatiche|teste termostatiche", "valvole_termostatiche"),
        (r"cronotermostato|termostato", "termostato_ambiente"),
        (r"nessuna regolazione|senza termostato", "nessuna"),
    ])
    _first(p, t, "acs", [
        (r"(?:boiler|scaldabagno|scaldacqua) elettric", "boiler_elettrico"),
        (r"(?:scaldabagno|scaldino|boiler) a gas", "scaldabagno_gas"),
        (r"pompa di calore (?:per|dedicata a)(?: l')? ?acqua calda|scaldacqua a pompa di calore", "pompa_calore_acs"),
        (r"acqua calda[^.;]{0,25}(?:caldaia|combinat|stesso generatore|pompa di calore)|caldaia combinata", "combinata"),
    ])
    _first(p, t, "solare_termico", [
        (r"senza solare termico|niente solare", False),
        (r"solare termico|pannelli solari (?:per|dell)'? ?acqua", True),
    ])
    _first(p, t, "raffrescamento", [
        (r"(?:condizionator\w*|climatizzator\w*|split)[^.;]{0,20}(?:estate|estiv|raffresc)|raffrescamento con (?:gli )?split|aria condizionata", "split"),
        (r"senza (?:aria condizionata|condizionatori|raffrescamento)", "nessuno"),
    ])
    _first(p, t, "fotovoltaico_kwp", [
        (r"senza fotovoltaico|niente fotovoltaico|nessun (?:impianto )?fotovoltaico", 0.0),
        (r"(\d+(?:[.,]\d+)?) ?kwp", lambda m: _num(m.group(1))),
        (r"fotovoltaico (?:da |di )?(\d+(?:[.,]\d+)?) ?(?:kw|kilowatt)", lambda m: _num(m.group(1))),
    ])
    _first(p, t, "vmc", [
        (r"(?:vmc|ventilazione meccanica)[^.;]{0,25}recupero", "recupero"),
        (r"\bvmc\b|ventilazione meccanica", "semplice"),
    ])

    # Se la pompa di calore è indicata come generatore, il «combustibile» non serve
    if p.building.get("generatore") in ("pompa_calore_aria_acqua", "pompa_calore_geotermica"):
        p.building.pop("combustibile", None)
        p.evidence.pop("combustibile", None)
    return p


# --- LLM -------------------------------------------------------------------

def _schema_text() -> str:
    lines = []
    for name, f in BuildingInputs.model_fields.items():
        ann = f.annotation
        args = [a for a in get_args(ann) if a is not type(None)]
        choices = get_args(args[0]) if args else ()
        if choices and all(isinstance(c, str) for c in choices):
            lines.append(f'- {name}: uno di {", ".join(choices)}')
        else:
            kind = getattr(args[0], "__name__", "valore") if args else "valore"
            lines.append(f"- {name}: {kind}")
    lines.append("- square_meters: numero (superficie utile in m²)")
    lines.append("- avg_height: numero (altezza netta in metri)")
    return "\n".join(lines)


PROMPT = """Sei un geometra italiano che compila un sopralluogo energetico.
Dal testo dettato estrai SOLO i dati detti esplicitamente. Rispondi SOLO con un
oggetto JSON (niente testo attorno) con queste chiavi possibili, ometti le altre:
{schema}
Non inventare valori. Anni a 4 cifre, centimetri come interi, decimali col punto.
Testo dettato:
\"\"\"{text}\"\"\""""


def _llm_chat(settings, text: str) -> str:
    url = settings.LLM_BASE_URL.rstrip("/") + "/chat/completions"
    body = {"model": settings.LLM_MODEL, "temperature": 0,
            "messages": [{"role": "user",
                          "content": PROMPT.format(schema=_schema_text(), text=text)}]}
    headers = {"Content-Type": "application/json"}
    if settings.LLM_API_KEY:
        headers["Authorization"] = f"Bearer {settings.LLM_API_KEY}"
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers=headers)
    with urllib.request.urlopen(req, timeout=settings.LLM_TIMEOUT_S) as resp:  # noqa: S310
        payload = json.loads(resp.read().decode("utf-8"))
    content = payload["choices"][0]["message"]["content"]
    if isinstance(content, list):
        content = "".join(part.get("text", "") for part in content if isinstance(part, dict))
    return str(content)


def parse_llm_json(raw: str) -> Proposal:
    """JSON del modello → proposta con i soli valori validi (uno per uno)."""
    match = re.search(r"\{.*\}", raw or "", re.DOTALL)
    if not match:
        raise ValueError("risposta senza JSON")
    data = json.loads(match.group(0))
    if not isinstance(data, dict):
        raise ValueError("JSON non è un oggetto")
    p = Proposal()
    for key, value in data.items():
        if value is None or value == "":
            continue
        if key in SURVEY_FIELDS:
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                ok = 1 <= value <= 100_000 if key == "square_meters" else 2.0 <= value <= 5.0
                if ok:
                    p.survey[key] = float(value)
            continue
        if key not in BuildingInputs.model_fields:
            continue
        try:
            BuildingInputs.model_validate({key: value})
        except ValidationError:
            continue
        p.building[key] = value
    return p


def _is_configured(settings) -> bool:
    return bool(settings.LLM_BASE_URL.strip() and settings.LLM_MODEL.strip())


def propose(text: str, settings=None, *, use_ai: bool = True) -> Dict[str, Any]:
    """Testo dettato → ``{building, survey, campi[], fonte, avvisi[]}``."""
    from app.core.config import settings as default

    s = settings or default
    text = (text or "")[:MAX_TEXT]
    rules = parse_rules(text)
    fonte = "regole"
    avvisi: List[str] = []
    llm: Optional[Proposal] = None
    if use_ai and _is_configured(s):
        try:
            llm = parse_llm_json(_llm_chat(s, text))
            fonte = "regole+ai"
        except Exception as exc:  # rete, JSON, provider: si resta sulle regole
            logger.warning("Dettatura: LLM non disponibile (%s)", type(exc).__name__)
            avvisi.append("Assistente AI non raggiungibile: usato il riconoscimento di base.")

    building = dict(rules.building)
    survey = dict(rules.survey)
    origin = {k: "regole" for k in [*building, *survey]}
    if llm is not None:
        for k, v in llm.building.items():
            if k not in building:
                building[k] = v
                origin[k] = "ai"
        for k, v in llm.survey.items():
            if k not in survey:
                survey[k] = v
                origin[k] = "ai"
    # validazione finale del blocco intero (combinazioni)
    try:
        BuildingInputs.model_validate(building)
    except ValidationError:
        building = {k: v for k, v in building.items()
                    if _valid_single(k, v)}

    campi = []
    for k, v in [*building.items(), *survey.items()]:
        campi.append({"campo": k, "etichetta": LABELS.get(k, k), "valore": v,
                      "testo": rules.evidence.get(k), "fonte": origin.get(k, "regole")})
    if not campi:
        avvisi.append("Nessun dato riconosciuto: prova a dire ad esempio «villetta del 1975, "
                      "muri in mattoni forati, caldaia a metano del 2008, infissi in PVC doppio vetro».")
    return {"building": building, "survey": survey, "campi": campi, "fonte": fonte,
            "avvisi": avvisi}


def _valid_single(key: str, value: Any) -> bool:
    try:
        BuildingInputs.model_validate({key: value})
        return True
    except ValidationError:
        return False
