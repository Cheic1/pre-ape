"""Analisi delle foto del sopralluogo con un LLM con visione (opzionale).

Dalle foto (targa della caldaia, facciata, infisso, sezione del muro, contatore,
fotogrammi di un video) il modello propone i campi del sopralluogo che si
vedono davvero: anno e potenza dalla targa, tipo di generatore e combustibile,
telaio e vetro dell'infisso, muratura e spessore, tipologia dell'edificio,
pannelli fotovoltaici o solari. Ogni valore passa dalla validazione di
``BuildingInputs`` (come la dettatura): un valore non ammesso viene scartato.

API compatibile OpenAI (``/chat/completions`` con ``image_url``), configurata
con ``LLM_BASE_URL``/``LLM_MODEL``/``LLM_API_KEY`` come la planimetria. Senza
LLM l'analisi non è disponibile (nessun riconoscimento «finto»).
"""
from __future__ import annotations

import json
import logging
import re
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

from app.core import dettatura

logger = logging.getLogger(__name__)

MAX_IMAGES = 6

PROMPT = """Sei un geometra italiano che fa un sopralluogo energetico. Guarda le foto
(etichetta di ciascuna fra parentesi quadre) e proponi SOLO i dati che si vedono
chiaramente. Rispondi SOLO con un oggetto JSON (niente testo attorno):
{{"campi": {{chiave: valore}},
  "motivi": {{chiave: "cosa hai visto, max 12 parole"}},
  "osservazioni": ["max 4 frasi brevi utili al tecnico"]}}
Chiavi ammesse e valori:
{schema}
Regole: anno e potenza solo se leggibili sulla targa; non dedurre l'anno di
costruzione dall'aspetto; in dubbio ometti la chiave. Decimali col punto."""


def is_configured(settings=None) -> bool:
    from app.core.config import settings as default

    s = settings or default
    return bool(s.LLM_BASE_URL.strip() and s.LLM_MODEL.strip())


def _chat(settings, images: List[Tuple[str, str]]) -> str:
    content: List[Dict[str, Any]] = [
        {"type": "text", "text": PROMPT.format(schema=dettatura._schema_text())}]
    for label, url in images:
        content.append({"type": "text", "text": f"[{label or 'foto'}]"})
        content.append({"type": "image_url", "image_url": {"url": url}})
    body = {"model": settings.LLM_MODEL, "temperature": 0,
            "messages": [{"role": "user", "content": content}]}
    headers = {"Content-Type": "application/json"}
    if settings.LLM_API_KEY:
        headers["Authorization"] = f"Bearer {settings.LLM_API_KEY}"
    req = urllib.request.Request(settings.LLM_BASE_URL.rstrip("/") + "/chat/completions",
                                 data=json.dumps(body).encode(), headers=headers)
    timeout = max(settings.LLM_TIMEOUT_S, 60.0)
    with urllib.request.urlopen(req, timeout=timeout) as resp:  # noqa: S310
        payload = json.loads(resp.read().decode("utf-8"))
    out = payload["choices"][0]["message"]["content"]
    if isinstance(out, list):
        out = "".join(p.get("text", "") for p in out if isinstance(p, dict))
    return str(out)


def parse_response(raw: str) -> Dict[str, Any]:
    match = re.search(r"\{.*\}", raw or "", re.DOTALL)
    if not match:
        raise ValueError("risposta senza JSON")
    data = json.loads(match.group(0))
    if not isinstance(data, dict):
        raise ValueError("JSON non è un oggetto")
    campi = data.get("campi") if isinstance(data.get("campi"), dict) else {}
    proposal = dettatura.parse_llm_json(json.dumps(campi))
    motivi = data.get("motivi") if isinstance(data.get("motivi"), dict) else {}
    oss = data.get("osservazioni") if isinstance(data.get("osservazioni"), list) else []
    fields = []
    for key, value in [*proposal.building.items(), *proposal.survey.items()]:
        why = motivi.get(key)
        fields.append({"campo": key, "etichetta": dettatura.LABELS.get(key, key),
                       "valore": value, "testo": str(why)[:120] if why else None,
                       "fonte": "foto"})
    return {"building": proposal.building, "survey": proposal.survey, "campi": fields,
            "osservazioni": [str(o)[:200] for o in oss[:4]], "fonte": "foto", "avvisi": []}


def analyze(images: List[Tuple[str, str]], settings=None) -> Optional[Dict[str, Any]]:
    """Foto (etichetta, data-URL) → proposta; ``None`` se l'LLM non è configurato."""
    from app.core.config import settings as default

    s = settings or default
    if not is_configured(s):
        return None
    result = parse_response(_chat(s, images[:MAX_IMAGES]))
    if not result["campi"]:
        result["avvisi"].append("Dalle foto non si legge nessun dato certo: prova con una foto "
                                "più vicina della targa o dell'infisso.")
    return result
