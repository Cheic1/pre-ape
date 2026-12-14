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
    "avg_height": "Altezza netta (m)", "superficie_finestrata": "Superficie finestrata (m²)",
    "zona_climatica": "Zona climatica",
}

# --- numeri detti a parole ---------------------------------------------------

_UNITS = {"zero": 0, "uno": 1, "due": 2, "tre": 3, "quattro": 4, "cinque": 5, "sei": 6,
          "sette": 7, "otto": 8, "nove": 9, "dieci": 10, "undici": 11, "dodici": 12,
          "tredici": 13, "quattordici": 14, "quindici": 15, "sedici": 16,
          "diciassette": 17, "diciotto": 18, "diciannove": 19}
_TENS = {"venti": 20, "trenta": 30, "quaranta": 40, "cinquanta": 50, "sessanta": 60,
         "settanta": 70, "ottanta": 80, "novanta": 90}
_MORPH: Dict[str, Any] = {**_UNITS, **_TENS, **{k[:-1]: v for k, v in _TENS.items()},
                          "cento": "cento", "cent": "cento", "mille": "mille", "mila": "mila"}
_MORPH_KEYS = sorted(_MORPH, key=len, reverse=True)
_ORD = {"primo": 1, "secondo": 2, "terzo": 3, "quarto": 4, "quinto": 5, "sesto": 6}


def _split_number_word(w: str) -> Optional[List[str]]:
    if not w:
        return []
    for k in _MORPH_KEYS:
        if w.startswith(k):
            rest = _split_number_word(w[len(k):])
            if rest is not None:
                return [k, *rest]
    return None


def it_number(word: str) -> Optional[int]:
    """«centoventi» → 120, «millenovecentosessantotto» → 1968, «duemilaquindici»
    → 2015, «ventiquattro» → 24. ``None`` se la parola non è un numero intero."""
    word = word.lower()
    if word in ("uno", "zero"):  # «uno» da solo è quasi sempre un articolo
        return None
    toks = _split_number_word(word)
    if not toks:
        return None
    total, cur = 0, 0
    for i, tok in enumerate(toks):
        v = _MORPH[tok]
        if v == "cento":
            if cur >= 10:
                return None
            cur = (cur or 1) * 100
        elif v == "mille":
            if i != 0:
                return None
            total = 1000
        elif v == "mila":
            if cur < 2:
                return None
            total += cur * 1000
            cur = 0
        elif v >= 20:  # decine
            if cur % 100:
                return None
            cur += v
        else:  # unità
            if cur % 10 or (v >= 10 and cur % 100):
                return None
            if v == 1 and (i == 0 or _MORPH[toks[i - 1]] in ("cento", "mila", "mille")):
                return None
            cur += v
    return total + cur


def _low_place(a: int) -> int:
    s = str(a)
    return 10 ** (len(s) - len(s.rstrip("0"))) if a else 0


def _words_to_digits(t: str) -> str:
    """Sostituisce i numeri a parole con cifre e unisce «cento venti» → 120,
    «due virgola settanta» → 2,70."""
    parts = re.split(r"([a-z]+)", t)
    out: List[str] = []
    last: Optional[int] = None  # indice in out dell'ultimo numero a parole
    round_end = False  # l'ultimo numero finisce con «cento»/«mila»/«mille»
    for i, part in enumerate(parts):
        if i % 2 == 0:  # separatore
            out.append(part)
            continue
        v = it_number(part)
        adjacent = last is not None and last == len(out) - 2 and out[-1] == " "
        if part in ("mila", "mille") and adjacent:
            prev = int(out[last])
            if 2 <= prev < 1000 or (part == "mille" and prev == 1):
                out[last] = str(prev * 1000)
                out.pop()
                round_end = True
                continue
        if v is None:
            out.append(part)
            if part not in ("e", "virgola"):
                last = None
            continue
        if adjacent:
            prev = int(out[last])
            # «duemila tre» = 2003, ma «duemilaventi tre chilowatt» = 2020 e 3
            if 0 < v < _low_place(prev) and (v >= 10 or round_end):
                out[last] = str(prev + v)
                out.pop()
                continue
        if (last is not None and last == len(out) - 4 and out[-2] == "e" and int(out[last]) >= 100 and 0 < v < _low_place(int(out[last]))):
            out[last] = str(int(out[last]) + v)
            del out[-3:]
            continue
        if last is not None and last == len(out) - 4 and out[-2] == "virgola":
            out[last] = f"{out[last]},{v:02d}" if v >= 10 else f"{out[last]},{v}"
            del out[-3:]
            last = None
            continue
        out.append(str(v))
        last = len(out) - 1
        round_end = bool(re.search(r"(?:cento|mila|mille)$", part))
    return "".join(out)


NUM = r"(\d+(?:[.,]\d+)?)"


@dataclass
class Proposal:
    building: Dict[str, Any] = field(default_factory=dict)
    survey: Dict[str, Any] = field(default_factory=dict)
    evidence: Dict[str, str] = field(default_factory=dict)  # campo → frase riconosciuta
    avvisi: List[str] = field(default_factory=list)


_REPLACE = [
    (r"\bp\.? ?v\.? ?c\b\.?", "pvc"),
    (r"\bp\.? ?d\.? ?c\b\.?", "pompa di calore"),
    (r"\bv\.? ?m\.? ?c\b\.?", "vmc"),
    (r"\bg\.? ?p\.? ?l\b\.?", "gpl"),
    (r"\bpomp[ae] (?:di )?(?:colore|calore)\b", "pompa di calore"),
    (r"\b(?:chilo|kilo) ?watt? (?:di )?picco\b|\bk ?w ?p\b", "kwp"),
    (r"\b(?:chilo|kilo) ?watt?\b|\bk ?w\b", "kw"),
    (r"\bper ?cento\b", "%"),
    (r"\bmetri quadr[ia]t?[io]?\b|\bm ?q\b|\bm2\b|m²", "mq"),
]


def _norm(text: str) -> str:
    t = text.lower().replace("’", "'")
    t = re.sub(r"(?<!\w)è(?!\w)", "e'", t)  # «non è» ≠ «non e» congiunzione
    t = unicodedata.normalize("NFKD", t)
    t = "".join(c for c in t if not unicodedata.combining(c))
    t = t.replace("°", " ")
    t = re.sub(r"\.{2,}|…", " ", t)  # puntini = pausa, non fine frase
    t = re.sub(r"\s+", " ", t)
    for pat, rep in _REPLACE:
        t = re.sub(pat, rep, t)
    t = _words_to_digits(t)
    return re.sub(r"\b(\d) e mezzo\b", r"\1,5", t)


def _num(s: str) -> float:
    return float(s.strip().replace(",", "."))


# --- negazioni -----------------------------------------------------------------

_NEG = re.compile(r"\b(?:non|senza|niente|nessun[oa]?|privo|priva|mancano|manca|tolt[oiae]|eliminat[oiae])\b")
_NEG_AFTER = re.compile(
    r"^(?:(?:\s+(?:a |di |da |in |del |a gas )?[\w']+){0,4}?[\s,]+(?:dismess\w*|rimoss\w*|sostituit\w*"
    r"|smantellat\w*|non (?:piu|funzionant\w*|usat\w*|utilizzat\w*)\b|fuori uso|in disuso|guast\w*))"
    r"|^[\s,]*(?:no\b|assent[ei]\b|non (?:c'e|ce|presente|present\w*|funzion\w*|piu\b|usat\w*|utilizzat\w*)"
    r"|dismess\w*|rimoss\w*|sostituit\w*|smantellat\w*|spent[oaie]\b|fuori uso|in disuso|guast\w*)")
_CUT = {"e", "ma", "con", "pero", "mentre", "invece", "ed", "ora", "adesso", "oggi", "poi"}


def _negated(t: str, start: int, end: int) -> bool:
    """La menzione t[start:end] è negata? Guarda le 3 parole prima (nella stessa
    frase, fino a una congiunzione), la menzione stessa e ciò che segue."""
    clause = max(t.rfind(c, 0, start) for c in ".;,:!?") + 1
    words = t[clause:start].split()[-3:]
    for i in range(len(words) - 1, -1, -1):
        if words[i] in _CUT:
            words = words[i + 1:]
            break
    if any(_NEG.fullmatch(w) for w in words):
        return True
    if _NEG.search(t[start:end]):
        return True
    return bool(_NEG_AFTER.match(t[end:end + 30]))


_NEGATIVE_VALUES = (False, 0, "nessuno", "nessuna")


def _is_negative_value(v: Any) -> bool:
    return any(v is n or (type(v) is type(n) and v == n) for n in _NEGATIVE_VALUES) or v == 0.0 and not isinstance(v, bool) and isinstance(v, float)


def _set(p: Proposal, key: str, value: Any, m: Optional[re.Match]) -> None:
    if key in p.building or key in p.survey:
        return  # vale la prima menzione
    target = p.survey if key in SURVEY_FIELDS else p.building
    target[key] = value
    if m is not None:
        p.evidence[key] = m.group(0).strip()


def _first(p: Proposal, t: str, key: str, rules: List[Tuple[str, Any]]) -> None:
    """Prima regola (in ordine di priorità) con una menzione non negata.
    Le regole che esprimono già un «no» (False, 0, «nessuno») non si negano."""
    for pattern, value in rules:
        for m in re.finditer(pattern, t):
            v = value(m) if callable(value) else value
            if not _is_negative_value(v) and _negated(t, m.start(), m.end()):
                continue
            _set(p, key, v, m)
            return


# --- comune ------------------------------------------------------------------

_PLACE = re.compile(
    r"\b(?:[Nn]el comune di|[Ii]n comune di|[Cc]omune di|[Aa]|[Aa]d|[Ii]n)\s+([A-ZÀ-Ý][\wÀ-ÿ'’-]*(?:\s+[\wÀ-ÿ'’-]+){0,3})")
_CAPS = re.compile(r"(?<![\w'’])([A-ZÀ-Ý][\wÀ-ÿ'’-]{2,}(?:\s+(?:[A-ZÀ-Ý][\wÀ-ÿ'’-]*|di|del|della|sul|sull'|al|in|d'))*)")
_NOT_COMUNE = {
    "cento", "calcio", "casa", "villa", "villetta", "piano", "appartamento", "caldaia", "stufa",
    "pompa", "infissi", "muri", "tetto", "sole", "porto", "ponte", "valle", "monte", "colle",
    "campo", "bosco", "lago", "prima", "seconda", "nord", "sud", "est", "ovest", "acqua",
    "fontana", "castello", "torre", "chiesa", "riva", "terra", "vetro", "legno", "ferro",
    "pietra", "mattoni", "cantina", "garage", "zona", "clima", "luce", "porte", "molino",
    "mulino", "isola", "marina", "corte", "pieve", "badia", "rocca", "sala", "cucina",
    "potenza", "superficie", "anno", "caldaia", "termosifoni", "radiatori", "vetri", "infissi",
    "serramenti", "tetto", "solaio", "copertura", "impianto", "metano", "gasolio", "pellet",
    "condominio", "palazzina", "piani", "altezza", "spessore", "cappotto", "zona", "esposizione",
}
_ADDRESS = re.compile(r"\b(?:via|viale|piazza|piazzale|corso|largo|vicolo|strada|localita|loc\.|frazione|fraz\.)\s*$", re.I)


def _comune(p: Proposal, text: str) -> None:
    """Comune citato («a Mortara», «comune di Gavirate (VA)», o un nome proprio
    come «Clusone»): solo se è nella tabella climatica, così non si scambia una
    parola qualunque per un comune."""
    from app.core.energy import climate

    def prov_after(end: int) -> Optional[str]:
        pm = re.match(r"\s*\(([A-Za-z]{2})\)", text[end:end + 6])
        return pm.group(1).upper() if pm else None

    for m in _PLACE.finditer(text or ""):
        words = re.split(r"\s+", m.group(1).strip(" ,.;"))
        prov = prov_after(m.end())
        cands = [" ".join(words[:n]).strip(" ,.;") for n in range(len(words), 0, -1)]
        for i, cand in enumerate(cands * 2):
            if i < len(cands):
                found = climate.find(cand, prov)
            elif len(cand) >= 4 and " " not in cand:
                key = _norm_plain(cand) + " "
                pref = [c for c in climate.search(cand, 20) if _norm_plain(c.nome).startswith(key)
                        and (prov is None or c.provincia == prov)]
                found = pref[0] if len(pref) == 1 else None  # «Gravedona» → Gravedona ed Uniti
            else:
                found = None
            if found is not None:
                p.building["comune"] = found.nome
                p.building["provincia"] = found.provincia
                p.evidence["comune"] = m.group(0)[: m.group(0).find(words[0])] + cand
                return
    # nome proprio senza preposizione («Clusone, villetta del 1980»)
    for m in _CAPS.finditer(text or ""):
        if _ADDRESS.search(text[max(0, m.start() - 12):m.start()]):
            continue
        words = re.split(r"\s+", m.group(1).strip(" ,.;"))
        for n in range(len(words), 0, -1):
            cand = " ".join(words[:n]).strip(" ,.;")
            if n == 1 and _norm_plain(cand) in _NOT_COMUNE:
                continue
            after = text[m.start() + len(cand):m.start() + len(cand) + 2]
            if after.strip() and not re.match(r"\s?[.,;:!?(]", after):
                continue  # «Potenza ventiquattro chilowatt» non è il comune di Potenza
            found = climate.find(cand, prov_after(m.start() + len(cand)))
            if found is not None:
                p.building["comune"] = found.nome
                p.building["provincia"] = found.provincia
                p.evidence["comune"] = cand
                return


def _norm_plain(s: str) -> str:
    s = unicodedata.normalize("NFKD", s.lower())
    return "".join(c for c in s if not unicodedata.combining(c))


# --- generatori ---------------------------------------------------------------

_GEN_RULES: List[Tuple[str, str]] = [
    (r"pompa di calore[^.;,]{0,20}geotermic\w*|geotermi\w*", "pompa_calore_geotermica"),
    (r"(?:(?:pompa di calore|climatizzator\w*|condizionator\w*|\bsplit\b)[^.;,]{0,15})?\baria[- /]?aria\b"
     r"|\bsplit\b[^.;,]{0,15}(?:anche )?(?:per|in) (?:il )?riscald\w*"
     r"|riscalda\w* (?:solo )?con (?:gli )?split|solo split|climatizzatori? per (?:il )?riscaldamento",
     "split_aria_aria"),
    (r"pompa di calore", "pompa_calore_aria_acqua"),
    (r"caldaia[^.;]{0,30}condensazione", "caldaia_condensazione"),
    (r"caldaia (?:a |di )?(?:pellet|biomassa|legna|cippato)", "caldaia_biomassa"),
    (r"stufa (?:a |di )?pellet", "stufa_pellet"),
    (r"stufa (?:a |di )?legna|\bcamino\b|termocamino|stufa a (?:ole|cherosene)", "stufa_legna"),
    (r"teleriscaldamento", "teleriscaldamento"),
    (r"radiatori elettric\w*|stufett\w* elettric\w*|termoconvettori elettric\w*|riscaldamento elettrico"
     r"|termosifoni elettric\w*|piastre elettric\w*", "radiatori_elettrici"),
    (r"caldaia", "caldaia_tradizionale"),
]
_INTEGR = re.compile(
    r"integrazion\w*|integrativ\w*|in aggiunta|di supporto|ausiliari\w*|d'appoggio|di appoggio"
    r"|come appoggio|di soccorso|\bin (?:cucina|bagno|soggiorno|salotto|taverna|camera|sala|mansarda)\b"
    r"|\banche\b|occasional\w*|ogni tanto|saltuari\w*|qualche volta")
_ACS_ONLY = re.compile(r"^[\s,]*(?:solo |dedicat\w* |)(?:per |a )(?:l'|la )?\s?(?:acqua calda|acs|sanitari)")
_INTEGRATION_OK = set(get_args(get_args(BuildingInputs.model_fields["generatore_integrazione"].annotation)[0]))


@dataclass
class _Mention:
    start: int
    end: int
    value: str
    text: str
    integration: bool = False
    ctx: str = ""


def _generators(p: Proposal, t: str) -> None:
    mentions: List[_Mention] = []
    blocked: List[Tuple[int, int]] = []

    def overlaps(a: int, b: int) -> bool:
        return any(a < y and x < b for x, y in blocked) or any(a < m.end and m.start < b for m in mentions)

    for pattern, value in _GEN_RULES:
        for m in re.finditer(pattern, t):
            if overlaps(m.start(), m.end()):
                continue
            pre = t[max(0, m.start() - 25):m.start()]
            if (value.startswith("pompa") and (_ACS_ONLY.match(t[m.end():m.end() + 30])
                                                or re.search(r"(?:scaldacqua|boiler|scaldabagno)\w* (?:a )?$", pre))):
                blocked.append((m.start(), m.end()))
                continue
            if value == "caldaia_tradizionale" and (
                    any(x.value.startswith("caldaia") for x in mentions)
                    or re.search(r"(?:acqua calda|acs|sanitari\w*)[^.;,]{0,20}$", pre)
                    or re.search(r"stessa $", pre)):
                continue  # «acqua calda dalla stessa caldaia»: è sempre lei
            if _negated(t, m.start(), m.end()):
                # «caldaia non a condensazione»: la negazione dentro la frase
                # esclude solo la variante, non la caldaia
                if not (_NEG.search(m.group(0)) and not _negated(t, m.start(), m.start() + 1)
                        and not _NEG_AFTER.match(t[m.end():m.end() + 30])):
                    blocked.append((m.start(), m.end()))
                continue
            mentions.append(_Mention(m.start(), m.end(), value, m.group(0)))
    if not mentions:
        return
    mentions.sort(key=lambda x: x.start)
    for i, mm in enumerate(mentions):
        stop = mentions[i + 1].start if i + 1 < len(mentions) else len(t)
        clause_end = min([j for j in (t.find(c, mm.end) for c in ".;,") if j != -1] + [len(t)])
        clause_start = max(t.rfind(c, 0, mm.start) for c in ".;,") + 1
        mm.ctx = t[mm.end:min(stop, clause_end, mm.end + 50)]
        before = t[max(clause_start, mm.start - 25):mm.start]
        mm.integration = bool(_INTEGR.search(mm.ctx) or re.search(r"\b(?:anche|e poi|piu) (?:una |un )?$", before))
    main = next((m for m in mentions if not m.integration), mentions[0])
    p.building["generatore"] = main.value
    p.evidence["generatore"] = main.text
    others = [m for m in mentions if m is not main and m.value != main.value]
    second = next((m for m in others if m.integration), others[0] if others else None)
    if second is not None and second.value in _INTEGRATION_OK:
        p.building["generatore_integrazione"] = second.value
        p.evidence["generatore_integrazione"] = (second.text + second.ctx).strip(" ,")
        sent_end = min([j for j in (t.find(c, second.start) for c in ".;") if j != -1] + [len(t)])
        q = (re.search(r"(\d{1,2}) ?%", second.ctx)
             or re.search(r"(\d{1,2}) ?%", t[min(main.start, second.start):sent_end]))
        if q and 5 <= int(q.group(1)) <= 80:
            p.building["quota_integrazione_pct"] = int(q.group(1))
            p.evidence["quota_integrazione_pct"] = q.group(0)
        else:
            p.avvisi.append(f"Secondo generatore «{second.text}»: indica la quota di riscaldamento "
                            "che copre, ad esempio «al 20 per cento» (altrimenti si usa il 30%).")
    # anno e combustibile del generatore principale (nella stessa frase)
    near = t[main.start:main.start + len(main.text) + 45]
    near = re.split(r"[.;,]", near)[0]
    y = re.search(r"\b(?:del |dal |nel |anno |installat\w* nel |)(19[5-9]\d|20\d\d)\b", near)
    if y and not re.search(r"costrui|edificat|realizzat|casa|villett|edificio", near[:y.start()]):
        p.building["anno_generatore"] = int(y.group(1))
        p.evidence["anno_generatore"] = (main.text + near[len(main.text):y.end()]).strip()
    fuel = {"stufa_pellet": "pellet", "stufa_legna": "legna"}.get(main.value)
    if main.value == "caldaia_biomassa":
        fuel = "legna" if re.search(r"legna|cippato", main.text) else "pellet"
    if main.value in ("caldaia_tradizionale", "caldaia_condensazione"):
        f = re.search(r"\b(gpl|gasolio|nafta|metano|a gas)\b", near)
        if f:
            fuel = {"nafta": "gasolio", "a gas": "metano"}.get(f.group(1), f.group(1))
            p.evidence["combustibile"] = f.group(0)
    if fuel:
        p.building["combustibile"] = fuel


def parse_rules(text: str) -> Proposal:
    """Riconoscimento a regole, con le correzioni a voce («dodici metri quadri,
    no scusa, cento»): ogni tratto dopo una correzione sostituisce i valori
    detti prima per gli stessi campi."""
    segments: List[str] = []
    for seg in _CORRECTION.split(text or ""):
        if seg and seg.strip(" ,.;"):
            segments.extend(_weak_split(seg))
    if len(segments) <= 1:
        return _cleanup(_parse_segment(text))
    p = _parse_segment(segments[0])
    prev_text = segments[0]
    for seg in segments[1:]:
        q = _correction_proposal(prev_text, seg)
        changed = False
        for src, dst in ((q.building, p.building), (q.survey, p.survey)):
            for k, v in src.items():
                if k in dst and dst[k] != v:
                    p.avvisi.append(f"Correzione: {LABELS.get(k, k)} {_fmt(v)} al posto di {_fmt(dst[k])}.")
                    changed = True
                dst[k] = v
                if k in q.evidence:
                    p.evidence[k] = q.evidence[k]
        if not changed and (q.building or q.survey) and not any(a.startswith("Correzione") for a in p.avvisi):
            p.avvisi.append(f"Correzione riconosciuta («{seg.strip(' ,.;')[:40]}»): controlla il valore.")
        p.avvisi.extend(a for a in q.avvisi if a not in p.avvisi)
        prev_text = seg
    return _cleanup(p)


_WEAK_NO = re.compile(r"[\s,]+no[\s,]+", re.I)


def _weak_split(seg: str) -> List[str]:
    """«tre piani no due piani», «Clusone, no, a Treviglio»: il «no» è una
    correzione solo se il tratto dopo parla dello stesso campo di quello prima."""
    parts = _WEAK_NO.split(seg)
    out = [parts[0]]
    for part in parts[1:]:
        left = _parse_segment(re.split(r"[.;]", out[-1])[-1] or out[-1])
        right = _correction_proposal(out[-1], part)
        lk = set(left.building) | set(left.survey)
        rk = set(right.building) | set(right.survey)
        if rk and lk & rk:
            out.append(part)
        else:
            out[-1] = out[-1] + " no, " + part
    return out


def _last_clause(text: str) -> str:
    return re.split(r"[.;,]", text.rstrip(" ,.;:"))[-1]


def _correction_proposal(prev: str, seg: str) -> Proposal:
    """Il tratto dopo «no scusa»: da solo («cento metri quadri») o, se è breve
    («cento», «in legno»), al posto delle ultime parole della frase precedente."""
    head = re.match(r"\s*([^,.;?!]+)[,.;?!]+\s*(.*)$", seg, re.S)
    if head and re.fullmatch(r"\d+(?:[.,]\d+)?", _norm(head.group(1)).strip()):
        # «cento, muri in mattoni…»: il numero corregge, il resto si legge da sé
        q = _number_correction(prev, _norm(head.group(1)).strip())
        rest = _parse_segment(head.group(2)) if head.group(2).strip() else Proposal()
        for k, v in rest.building.items():
            q.building.setdefault(k, v)
        for k, v in rest.survey.items():
            q.survey.setdefault(k, v)
        q.avvisi.extend(rest.avvisi)
        return q
    q = _parse_segment(seg)
    if q.building or q.survey:
        return q
    seg_n = _norm(seg).strip(" ,.;?!")
    if re.fullmatch(r"\d+(?:[.,]\d+)?", seg_n):
        return _number_correction(prev, seg_n)
    words = prev.split()[-8:]
    for k in range(1, len(words)):
        prefix = " ".join(words[:-k])
        base = _parse_segment(prefix)
        cand = _parse_segment(prefix + " " + seg.strip(" ,.;"))
        diff = Proposal()
        for src, dst, old in ((cand.building, diff.building, base.building),
                              (cand.survey, diff.survey, base.survey)):
            for key, v in src.items():
                if old.get(key) != v:
                    dst[key] = v
                    if key in cand.evidence:
                        diff.evidence[key] = cand.evidence[key]
        if diff.building or diff.survey:
            return diff
    # «in PVC, no scusa, in legno»: senza la parola «infissi» si usa il campo detto prima
    before = _parse_segment(prev)
    for key, hint in (("telaio", "infissi"), ("muratura", "muri"), ("vetro", "vetro")):
        if key in before.building:
            r = _parse_segment(hint + " " + seg.strip(" ,.;"))
            if key in r.building and r.building[key] != before.building[key]:
                out = Proposal()
                out.building[key] = r.building[key]
                return out
    return q


def _number_correction(prev: str, number: str) -> Proposal:
    """«dodici metri quadri, no scusa, cento»: il numero sostituisce l'ultimo
    numero detto prima."""
    clause = _last_clause(prev).strip()
    tn = _norm(clause)
    nums = list(re.finditer(r"\d+(?:[.,]\d+)?", tn))
    if nums:
        last = nums[-1]
        r = _parse_segment_norm(tn[:last.start()] + number + tn[last.end():], clause)
        if r.building or r.survey:
            return r
    return Proposal()


def _cleanup(p: Proposal) -> Proposal:
    if p.building.get("generatore") in _NO_FUEL:
        p.building.pop("combustibile", None)
        p.evidence.pop("combustibile", None)
    return p


_NO_FUEL = ("pompa_calore_aria_acqua", "pompa_calore_geotermica", "split_aria_aria",
            "radiatori_elettrici", "teleriscaldamento")


_CORRECTION = re.compile(
    r"\b(?:no,?\s+scusa|scusa,?\s+no|scusami|anzi|mi correggo|correggo|volevo dire|cio[eè],?\s+no"
    r"|no,?\s+no|no,?\s+aspetta|no,?\s+sbagliato|ho sbagliato|errore)\b[\s,.:]*", re.I)


def _fmt(v: Any) -> str:
    if isinstance(v, bool):
        return "sì" if v else "no"
    if isinstance(v, float) and v.is_integer():
        return str(int(v))
    return f"«{v}»" if isinstance(v, str) else str(v)


def _parse_segment(text: str) -> Proposal:
    """Riconoscimento a regole: prudente, prende solo frasi esplicite."""
    return _parse_segment_norm(_norm(text), text)


def _parse_segment_norm(t: str, text: str) -> Proposal:
    p = Proposal()
    _comune(p, text)

    # --- superficie, altezza
    m = re.search(NUM + r" ?mq (?:di |delle )?(?:finestr\w*|vetrat\w*|serrament\w*|infissi|superficie finestrata)", t)
    if m:
        _set(p, "superficie_finestrata", _num(m.group(1)), m)
        t = t[:m.start()] + " " * (m.end() - m.start()) + t[m.end():]
    _first(p, t, "square_meters", [
        (NUM + r" ?mq\b", lambda m: _num(m.group(1))),
        (r"\bmq (?:sono |circa )?(\d{2,4})\b", lambda m: _num(m.group(1))),
        (r"superficie (?:utile |calpestabile |netta |lorda |riscaldata )?(?:di |da |e' |circa |pari a )*" + NUM + r"\b(?! ?(?:cm|kw|m\b|metri\b(?! ?q)))",
         lambda m: _num(m.group(1))),
    ])
    if "square_meters" not in p.survey:
        m = re.search(NUM + r" metri\b(?! di altezza| d'altezza| cubi| lineari| di distanza| dal| dalla)", t)
        if m and 20 <= _num(m.group(1)) <= 1000:
            _set(p, "square_meters", _num(m.group(1)), m)
            p.avvisi.append(f"«{m.group(0)}» letto come superficie in metri quadri: controlla.")
    m = re.search(r"(?:altezza|alto|alti|h)(?: netta| interna| dei locali| media)?(?: di| da| e')? (\d[.,]\d{1,2})(?: ?m(?:etri)?)?", t)
    if m is None:
        m2 = re.search(r"(?:altezza|alto|alti)[^.;,\d]{0,15}(\d) metri e (\d{1,2})\b", t)
        if m2:
            h = int(m2.group(1)) + int(m2.group(2)) / (100 if len(m2.group(2)) == 2 else 10)
            if 2.0 <= h <= 5.0:
                _set(p, "avg_height", round(h, 2), m2)
    if m and 2.0 <= _num(m.group(1)) <= 5.0:
        _set(p, "avg_height", _num(m.group(1)), m)

    # --- edificio
    zm = re.search(r"zona climatica ([a-f])\b", t) or re.search(r"\b[Zz]ona ([A-F])\b", text)
    if zm:
        _set(p, "zona_climatica", zm.group(1).upper(), zm)
        p.evidence["zona_climatica"] = zm.group(0)
    _first(p, t, "tipologia", [
        (r"\bbifamiliare\b", "bifamiliare"),
        (r"\ba schiera\b|\bschiera\b", "schiera"),
        (r"\bvillett[ae]\b|\bvilla\b|casa singola|casa indipendente|casa isolata|unifamiliare", "villetta"),
        (r"\bappartament[oi]\b|\bcondomini\w*|\bpalazzin\w*|\bbilocale|\btrilocale|\bquadrilocale", "appartamento"),
    ])
    if p.building.get("tipologia") == "appartamento" and re.search(r"condomini|palazzin", p.evidence.get("tipologia", "")):
        p.avvisi.append("«Condominio»: proposta la tipologia «appartamento», perché la stima è "
                        "per singola unità. Per tutto l'edificio serve una pratica per unità.")
    yr = r"(1[89]\d\d|20[0-3]\d)\b"
    _first(p, t, "anno_costruzione", [
        (r"(?:costruit[aoie]|edificat[aoie]|realizzat[aoie]|costruzione|risale|ristrutturat\w* .{0,0})"
         r"[^.;,\d]{0,25}" + yr, lambda m: int(m.group(1))),
        (r"(?:villett[ae]|villa|casa|palazzin[ae]|condominio|edificio|appartamento|bifamiliare|schiera|stabile|immobile) "
         r"(?:degli |del |dei |costruit\w* nel |anno )?(?:anni )?" + yr, lambda m: int(m.group(1))),
        (r"\banno (?:di costruzione )?" + yr, lambda m: int(m.group(1))),
        (r"anni '?([2-9]0)\b", lambda m: 1900 + int(m.group(1)) + 5),
        (r"anni '?([2-9][1-9])\b", lambda m: 1900 + int(m.group(1))),
    ])
    if "anno_costruzione" not in p.building:
        for m in re.finditer(r"\b(?:del|dal|nel) " + yr, t):
            clause = t[max(t.rfind(c, 0, m.start()) for c in ".;,") + 1:m.start()]
            if not re.search(r"caldaia|pompa|generatore|stufa|camino|infissi|serramenti|finestre"
                             r"|cappotto|fotovolt|solare|impianto|vmc|ristruttur|sostituit|rifatt", clause):
                _set(p, "anno_costruzione", int(m.group(1)), m)
                break
    if "anno_costruzione" in p.building and re.match(r"anni '?\d0\b", p.evidence.get("anno_costruzione", "")):
        p.avvisi.append(f"Anno di costruzione stimato dal decennio («{p.evidence['anno_costruzione']}» "
                        f"→ {p.building['anno_costruzione']}): se lo conosci, dillo esatto.")
    _first(p, t, "piano", [
        (r"cielo[- ]terra", "unico"),
        (r"piano terra|piano rialzato|al pian terreno|piano terreno", "terra"),
        (r"ultimo piano|sottotetto abitato|mansarda", "ultimo"),
        (r"piano intermedio|(?:primo|secondo|terzo|quarto|quinto|sesto|settimo|ottavo|\d+) piano"
         r"|piano (?:primo|secondo|terzo|quarto|quinto|sesto)", "intermedio"),
    ])
    for m in re.finditer(r"(?:su |di |in |con |disposta su |distribuit\w* su )?(\d) piani\b", t):
        before = t[max(0, m.start() - 30):m.start()]
        if re.search(r"(?:condomini\w*|palazzin\w*|edificio|stabile|palazzo|immobile)[^.;,]{0,12}$", before):
            continue
        if 1 <= int(m.group(1)) <= 6:
            _set(p, "numero_piani", int(m.group(1)), m)
            break
    if "numero_piani" not in p.building:
        m = re.search(r"\bpiani (?:sono|riscaldati sono) (\d)\b", t)
        if m and 1 <= int(m.group(1)) <= 6:
            _set(p, "numero_piani", int(m.group(1)), m)
    if "numero_piani" not in p.building:
        m = re.search(r"su (?:un |1 )?(?:solo |unico )piano|piano unico|un piano solo|su 1 piano\b", t)
        if m:
            _set(p, "numero_piani", 1, m)
    m = re.search(r"(\d) lati (?:esposti|liberi|verso l'esterno|disperdenti|scoperti)", t)
    if m and 1 <= int(m.group(1)) <= 4:
        _set(p, "lati_esposti", int(m.group(1)), m)
    _first(p, t, "orientamento", [
        (r"est[- ]ovest", "est_ovest"),
        (r"(?:esposto|esposta|espost\w*|affacci\w*|orientat\w*) (?:a |verso )?sud", "sud"),
        (r"(?:esposto|esposta|espost\w*|affacci\w*|orientat\w*) (?:a |verso )?nord", "nord"),
    ])
    _first(p, t, "abitazione_principale", [
        (r"seconda casa|casa vacanze|casa per le vacanze|non e'? (?:la )?(?:prima casa|abitazione principale)", False),
        (r"prima casa|abitazione principale|ci vive(?:no)? tutto l'anno", True),
    ])

    # --- involucro
    _first(p, t, "muratura", [
        (r"cemento armato|prefabbricat\w*|pannelli in c\.?a", "cemento_armato"),
        (r"(?:mattoni|laterizi|laterizio) forat\w*|cassa vuota|doppio muro|forati", "mattoni_forati"),
        (r"mattoni pieni|muratura piena|mattone pieno", "mattoni_pieni"),
        (r"alveolat\w*|poroton", "laterizio_alveolato"),
        (r"blocchi(?: di)? cemento|blocchetti|blocchi in cls", "blocchi_cemento"),
        (r"(?:muri|muratura|muratur\w*) (?:in |di )?(?:pietra|sasso|tufo)|in sasso|\bin pietra\b|(?:casa|edificio|villetta) (?:di|in) pietra|\btufo\b|\bsassi\b", "pietra"),
        (r"(?:casa|struttura|muri|pareti) in legno|x-?lam|\bblockhaus", "legno"),
    ])
    m = re.search(r"(?:muri|muro|muratura|pareti|spessore)[^.;]{0,40}?(\d{2}) ?(?:cm|centimetri)", t)
    if m and (re.search(r"cappotto|isolat", m.group(0))
              or re.search(r"cappotto|isolant\w*|isolat\w*", t[max(0, m.start() - 40):m.start()])
              or int(m.group(1)) < 15):
        m = None
    if m:
        cm = int(m.group(1))
        _set(p, "spessore_muri", "<30cm" if cm < 30 else "30-40cm" if cm <= 40 else ">40cm", m)
    cm = r"(\d{1,2}) ?(?:cm|centimetri)"
    _first(p, t, "isolamento_pareti_cm", [
        (r"cappotto[^.;,\d]{0,30}" + cm, lambda m: int(m.group(1))),
        (r"(?:pareti|muri) isolat\w*[^.;,\d]{0,15}" + cm, lambda m: int(m.group(1))),
        (r"(?:pareti|muri|muratura)[^.;]{0,50}(?:non isolat\w*|senza isolamento)|senza cappotto"
         r"|niente cappotto|nessun cappotto|nessun isolamento|cappotto no\b", 0),
    ])
    _first(p, t, "copertura", [
        (r"tetto piano|terrazzo|lastrico|copertura piana", "terrazzo"),
        (r"mansarda|falda abitata|sottotetto abitato", "falda_abitata"),
        (r"sottotetto", "sottotetto"),
    ])
    _first(p, t, "isolamento_copertura_cm", [
        (r"(?:tetto|copertura|sottotetto|solaio di copertura)[^.;,\d]{0,10}isolat\w*[^.;,\d]{0,15}" + cm,
         lambda m: int(m.group(1))),
        (r"(?:tetto|copertura|sottotetto) (?:non isolat\w*|senza isolamento)", 0),
    ])
    _first(p, t, "pavimento", [
        (r"(?:sopra|su) (?:la |una |il |un |uno )?(?:cantin\w*|garage|box|locale non riscaldato|autorimess\w*|scantinato)", "cantina"),
        (r"contro ?terra|su terreno|sul terreno|vespaio|platea", "terreno"),
        (r"(?:sopra|su) (?:un |il )?(?:portico|pilotis|passaggio|androne aperto)", "esterno"),
    ])
    _first(p, t, "isolamento_pavimento_cm", [
        (r"(?:pavimento|solaio)[^.;,\d]{0,10}isolat\w*[^.;,\d]{0,15}" + cm, lambda m: int(m.group(1))),
    ])
    win = r"(?:infissi|serramenti|finestre|telai?|scuri|portafinestre)"
    _first(p, t, "telaio", [
        (win + r"[^.;]{0,25}taglio termico|alluminio a taglio termico", "Alluminio TT"),
        (win + r"[^.;]{0,15}\b(?:in )?pvc\b|\bpvc\b", "PVC"),
        (win + r"[^.;]{0,15}\b(?:in )?legno\b", "Legno"),
        (win + r"[^.;]{0,15}\b(?:in )?alluminio\b", "Alluminio"),
        (win + r"[^.;]{0,15}\b(?:in )?ferro\b", "Ferro"),
        (r"(?:(?<=\bma )|(?<=\bsono )|(?<=\binvece ))(?:in )?legno\b", "Legno"),
        (r"(?:(?<=\bma )|(?<=\bsono )|(?<=\binvece ))(?:in )?alluminio\b", "Alluminio"),
        (r"(?:(?<=\bma )|(?<=\bsono )|(?<=\binvece ))(?:in )?pvc\b", "PVC"),
    ])
    _first(p, t, "vetro", [
        (r"basso ?emissiv\w*", "Doppio basso emissivo"),
        (r"triplo vetro|vetro triplo|tripla camera|triplo vetrocamera|vetri tripli|tripli vetri|\btriplo\b", "Triplo"),
        (r"doppio vetro|vetro doppio|vetrocamera|doppi vetri|vetri doppi", "Doppio"),
        (r"vetro (?:singolo|semplice)|vetri singoli|singolo vetro|vetri semplici|vetro unico", "Singolo"),
    ])

    if "telaio" not in p.building and re.search(r"(?:non|senza) (?:in )?pvc|non (?:in )?legno|non (?:in )?alluminio", t):
        p.avvisi.append("Infissi: hai detto di che materiale NON sono. Scegli il telaio a mano o dillo, "
                        "ad esempio «infissi in legno».")

    # --- impianti
    _generators(p, t)
    if "combustibile" not in p.building and p.building.get("generatore") not in (
            "pompa_calore_aria_acqua", "pompa_calore_geotermica", "split_aria_aria",
            "radiatori_elettrici", "teleriscaldamento"):
        _first(p, t, "combustibile", [
            (r"\bgpl\b", "gpl"),
            (r"gasolio|nafta", "gasolio"),
            (r"metano|a gas\b", "metano"),
        ])
    if "anno_generatore" not in p.building:
        _first(p, t, "anno_generatore", [
            (r"(?:caldaia|pompa di calore|generatore|stufa)[^.;]{0,30}(?:del|installat\w* nel|anno|dal) (19[5-9]\d|20\d\d)",
             lambda m: int(m.group(1))),
        ])
    m = re.search(r"(\d+(?:[.,]\d+)?) ?kw\b(?!p| di picco|h)", t)
    if m and not re.search(r"fotovolt\w*[^.;]{0,20}$", t[:m.start()]):
        _set(p, "potenza_kw", _num(m.group(1)), m)
    m = re.search(r"\bcop (?:di |pari a |nominale |e' )?(\d(?:[.,]\d{1,2})?)\b", t)
    if m and 1.5 <= _num(m.group(1)) <= 8:
        _set(p, "cop", _num(m.group(1)), m)
    _first(p, t, "impianto", [
        (r"centralizzat\w*|riscaldamento condominiale|caldaia condominiale", "centralizzato"),
        (r"autonom\w*", "autonomo"),
    ])
    _first(p, t, "terminali", [
        (r"(?:riscaldamento|pannelli|impianto) (?:radiante )?a pavimento|pavimento radiante|pannelli radianti"
         r"|radiante a pavimento|a pavimento", "pavimento"),
        (r"ventilconvettori|fan ?coil", "ventilconvettori"),
        (r"termosifoni(?! elettric)|radiatori(?! elettric)|caloriferi", "radiatori"),
    ])
    _first(p, t, "regolazione", [
        (r"sonda esterna|regolazione climatica|curva climatica|centralina climatica|compensazione climatica", "climatica_valvole"),
        (r"valvole termostatiche|teste termostatiche|testine termostatiche", "valvole_termostatiche"),
        (r"cronotermostato|termostato", "termostato_ambiente"),
        (r"nessuna regolazione|senza (?:crono)?termostato|niente termostato", "nessuna"),
    ])
    if "regolazione" not in p.building and re.search(r"senza (?:le )?(?:valvole|teste|testine)", t):
        p.avvisi.append("Senza valvole termostatiche: indica la regolazione (termostato ambiente o nessuna).")
    _first(p, t, "acs", [
        (r"(?:boiler|scaldabagno|scaldacqua) elettric\w*", "boiler_elettrico"),
        (r"(?:scaldabagno|scaldino|boiler|scaldacqua) a gas", "scaldabagno_gas"),
        (r"pompa di calore (?:solo )?(?:per|dedicata a)(?: l'| la)? ?(?:acqua calda|acs|sanitari)|(?:scaldacqua|boiler) (?:a )?pompa di calore", "pompa_calore_acs"),
        (r"acqua calda[^.;,]{0,25}(?:caldaia|combinat\w*|stesso generatore|pompa di calore)|caldaia combinata", "combinata"),
    ])
    _first(p, t, "solare_termico", [
        (r"(?:senza|niente|nessun|\bno|non c'e'? (?:il )?|non ha (?:il )?)(?: impianto)? ?(?:solare|pannelli solari)"
         r"|(?:solare termico|pannelli solari) (?:no|assent\w*|non c'e'?|non present\w*)\b", False),
        (r"solare termico|pannelli solari (?:per|dell)'? ?(?:l')?\s?acqua|collettori solari|pannelli solari termici", True),
    ])
    _first(p, t, "raffrescamento", [
        (r"(?:senza|niente|nessun|non c'e'? (?:l')?|non ha (?:l')?|non hanno (?:l')?)\s?(?:aria condizionata|condizionator\w*|climatizzator\w*|raffrescamento|split)"
         r"|(?:aria condizionata|raffrescamento|condizionatori) (?:no|assent\w*)\b", "nessuno"),
        (r"(?:condizionator\w*|climatizzator\w*|split)[^.;,]{0,20}(?:estate|estiv\w*|raffresc\w*)"
         r"|raffrescamento con (?:gli )?split|aria condizionata|condizionatori|climatizzatori", "split"),
    ])
    _first(p, t, "fotovoltaico_kwp", [
        (r"(?:senza|niente|nessun|non c'e'? (?:il )?|non ha (?:il )?)(?: impianto)? ?fotovoltaico|fotovoltaico (?:no|assente)\b", 0.0),
        (r"(\d+(?:[.,]\d+)?) ?kwp", lambda m: _num(m.group(1))),
        (r"fotovoltaico[^.;,\d]{0,12}(\d+(?:[.,]\d+)?) ?kw", lambda m: _num(m.group(1))),
    ])
    _first(p, t, "vmc", [
        (r"(?:senza|niente|nessuna|non c'e'? (?:la )?|non ha (?:la )?)\s?(?:vmc|ventilazione meccanica)"
         r"|(?:vmc|ventilazione(?: meccanica)?) (?:no|assente|non c'e'?|non present\w*)\b", "nessuna"),
        (r"(?:vmc|ventilazione meccanica)[^.;]{0,25}recupero", "recupero"),
        (r"\bvmc\b|ventilazione meccanica", "semplice"),
    ])

    # Se la pompa di calore è il generatore, il «combustibile» non serve
    return _cleanup(p)


def plausibility(building: Dict[str, Any], survey: Dict[str, Any]) -> List[str]:
    """Avvisi su valori strani: meglio una domanda in più che un dato sbagliato."""
    from datetime import date

    year = date.today().year
    out: List[str] = []
    sm = survey.get("square_meters")
    if sm is not None and sm < 25:
        out.append(f"Superficie di {_fmt(sm)} m²: molto piccola. Se hai detto un numero a voce, "
                   "controlla che sia stato capito per intero.")
    if sm is not None and sm > 1000:
        out.append(f"Superficie di {_fmt(sm)} m²: molto grande per una singola unità, controlla.")
    ac = building.get("anno_costruzione")
    if ac is not None and (ac < 1850 or ac > year):
        out.append(f"Anno di costruzione {ac}: insolito, controlla.")
    ag = building.get("anno_generatore")
    if ag is not None and ag > year:
        out.append(f"Anno del generatore {ag}: è nel futuro, controlla.")
    if ag is not None and ac is not None and ag < ac and ac >= 1950:
        out.append(f"Generatore del {ag} più vecchio dell'edificio ({ac}): controlla.")
    kw = building.get("potenza_kw")
    if kw is not None and building.get("impianto") != "centralizzato" and (kw < 2 or kw > 100):
        out.append(f"Potenza di {_fmt(kw)} kW: insolita per un impianto autonomo, controlla.")
    kwp = building.get("fotovoltaico_kwp")
    if kwp and kwp > 20 and building.get("tipologia") != "appartamento":
        out.append(f"Fotovoltaico di {_fmt(kwp)} kWp: grande per un'abitazione, controlla.")
    return out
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
Non inventare valori. Se il testo nega qualcosa («senza», «niente», «non c'è»)
non indicarlo come presente; se il tecnico si corregge («no scusa», «anzi») usa
l'ultimo valore. Il generatore principale è quello che scalda la casa; una stufa
o un camino «in integrazione» va in generatore_integrazione. Anni a 4 cifre, centimetri come interi, decimali col punto.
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
    avvisi: List[str] = list(rules.avvisi)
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
    avvisi.extend(plausibility(building, survey))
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
