"""Compilazione dalle foto: LLM con visione finto, validazione, endpoint."""
from app.core import foto_ai

PNG = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="

RAW = """Ecco:
```json
{"campi": {"generatore": "caldaia_condensazione", "anno_generatore": 2016,
           "potenza_kw": 24, "telaio": "Legno", "vetro": "Singolo",
           "tipologia": "grattacielo", "anno_costruzione": 1500},
 "motivi": {"anno_generatore": "targa: anno 2016", "potenza_kw": "Pn 24 kW sulla targa"},
 "osservazioni": ["Caldaia murale a condensazione", "Infisso in legno con vetro singolo"]}
```"""


def test_parse_keeps_only_valid_values():
    r = foto_ai.parse_response(RAW)
    b = r["building"]
    assert b == {"generatore": "caldaia_condensazione", "anno_generatore": 2016,
                 "potenza_kw": 24, "telaio": "Legno", "vetro": "Singolo"}
    why = {c["campo"]: c["testo"] for c in r["campi"]}
    assert why["anno_generatore"] == "targa: anno 2016" and why["telaio"] is None
    assert len(r["osservazioni"]) == 2 and r["fonte"] == "foto"


def test_endpoint_disabled_without_llm(client, auth_a, monkeypatch):
    headers, _ = auth_a
    monkeypatch.setattr(foto_ai, "is_configured", lambda settings=None: False)
    assert client.get("/api/v1/foto-ai/status", headers=headers).json() == {"enabled": False}
    r = client.post("/api/v1/foto-ai", headers=headers, json={"foto": [{"data_url": PNG}]})
    assert r.status_code == 503


def test_endpoint_with_fake_llm(client, auth_a, monkeypatch):
    headers, _ = auth_a
    seen = {}

    def fake_chat(settings, images):
        seen["images"] = images
        return RAW

    monkeypatch.setattr(foto_ai, "is_configured", lambda settings=None: True)
    monkeypatch.setattr(foto_ai, "_chat", fake_chat)
    r = client.post("/api/v1/foto-ai", headers=headers,
                    json={"foto": [{"data_url": PNG, "etichetta": "Caldaia"}]})
    assert r.status_code == 200
    assert r.json()["building"]["potenza_kw"] == 24
    assert seen["images"] == [("Caldaia", PNG)]

    bad = client.post("/api/v1/foto-ai", headers=headers,
                      json={"foto": [{"data_url": "data:text/html;base64,PHA+"}]})
    assert bad.status_code == 422

    def boom(settings, images):
        raise OSError("giù")
    monkeypatch.setattr(foto_ai, "_chat", boom)
    r = client.post("/api/v1/foto-ai", headers=headers, json={"foto": [{"data_url": PNG}]})
    assert r.status_code == 502 and "riprova" in r.json()["detail"]
