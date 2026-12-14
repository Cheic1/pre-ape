"""Dettatura del sopralluogo: regole sul testo italiano, LLM finto, endpoint."""
from types import SimpleNamespace

from app.core import dettatura

TEXT = ("Villetta del 1975 su due piani a Mortara, 140 metri quadri, altezza 2,70. "
        "Muri in mattoni forati da 30 centimetri, non isolati. Sottotetto non isolato, "
        "pavimento su cantina. Infissi in PVC doppio vetro. Caldaia a metano del 2008 da "
        "24 kW, termosifoni con valvole termostatiche, acqua calda dalla caldaia. "
        "Fotovoltaico da 3 kWp. Prima casa.")

NO_LLM = SimpleNamespace(LLM_BASE_URL="", LLM_MODEL="", LLM_API_KEY="", LLM_TIMEOUT_S=5)
LLM = SimpleNamespace(LLM_BASE_URL="http://llm.test/v1", LLM_MODEL="m", LLM_API_KEY="",
                      LLM_TIMEOUT_S=5)


def test_rules_villetta():
    r = dettatura.propose(TEXT, NO_LLM)
    b, s = r["building"], r["survey"]
    assert b == {
        "comune": "Mortara", "provincia": "PV", "tipologia": "villetta",
        "anno_costruzione": 1975, "numero_piani": 2, "abitazione_principale": True,
        "muratura": "mattoni_forati", "spessore_muri": "30-40cm", "isolamento_pareti_cm": 0,
        "copertura": "sottotetto", "isolamento_copertura_cm": 0, "pavimento": "cantina",
        "telaio": "PVC", "vetro": "Doppio", "generatore": "caldaia_tradizionale",
        "combustibile": "metano", "anno_generatore": 2008, "potenza_kw": 24.0,
        "terminali": "radiatori", "regolazione": "valvole_termostatiche", "acs": "combinata",
        "fotovoltaico_kwp": 3.0}
    assert s == {"square_meters": 140.0, "avg_height": 2.7}
    assert r["fonte"] == "regole" and not r["avvisi"]
    assert any(c["campo"] == "potenza_kw" and "24 kw" in c["testo"] for c in r["campi"])


def test_rules_appartamento_pompa_di_calore():
    r = dettatura.propose("Appartamento al terzo piano anni 60, tre lati esposti, esposto a sud, "
                          "pompa di calore COP 3,8 con pavimento radiante, cappotto da 10 cm, "
                          "vmc con recupero, serramenti in alluminio a taglio termico basso "
                          "emissivo", NO_LLM)
    b = r["building"]
    assert b["piano"] == "intermedio" and b["anno_costruzione"] == 1965
    assert b["lati_esposti"] == 3 and b["orientamento"] == "sud"
    assert b["generatore"] == "pompa_calore_aria_acqua" and b["cop"] == 3.8
    assert b["terminali"] == "pavimento" and b["isolamento_pareti_cm"] == 10
    assert b["telaio"] == "Alluminio TT" and b["vetro"] == "Doppio basso emissivo"
    assert b["vmc"] == "recupero" and "combustibile" not in b


def test_nothing_recognised_gives_hint():
    r = dettatura.propose("buongiorno, oggi piove", NO_LLM)
    assert r["campi"] == [] and "Nessun dato riconosciuto" in r["avvisi"][0]


def test_llm_fills_gaps_and_invalid_values_are_dropped(monkeypatch):
    raw = ('```json\n{"tipologia": "castello", "lati_esposti": 3, "vetro": "Triplo", '
           '"anno_costruzione": 1700, "square_meters": 95, "campo_inventato": 1, '
           '"muratura": "pietra"}\n```')
    monkeypatch.setattr(dettatura, "_llm_chat", lambda s, t: raw)
    r = dettatura.propose("villetta, muri in mattoni pieni", LLM)
    b = r["building"]
    assert b["tipologia"] == "villetta"            # le regole hanno la precedenza
    assert b["muratura"] == "mattoni_pieni"
    assert b["lati_esposti"] == 3 and b["vetro"] == "Triplo"
    assert "anno_costruzione" not in b and "campo_inventato" not in b
    assert r["survey"]["square_meters"] == 95.0 and r["fonte"] == "regole+ai"
    assert {c["campo"]: c["fonte"] for c in r["campi"]}["vetro"] == "ai"


def test_llm_failure_falls_back(monkeypatch):
    def boom(s, t):
        raise OSError("rete giù")
    monkeypatch.setattr(dettatura, "_llm_chat", boom)
    r = dettatura.propose("villetta del 1980", LLM)
    assert r["building"]["anno_costruzione"] == 1980 and r["fonte"] == "regole"
    assert "non raggiungibile" in r["avvisi"][0]


def test_endpoint(client, auth_a):
    headers, _ = auth_a
    assert client.post("/api/v1/dettatura", json={"text": TEXT}).status_code == 401
    r = client.post("/api/v1/dettatura", headers=headers, json={"text": TEXT, "use_ai": False})
    assert r.status_code == 200 and r.json()["building"]["generatore"] == "caldaia_tradizionale"
    bad = client.post("/api/v1/dettatura", headers=headers, json={"text": "x" * 5000})
    assert bad.status_code == 422 and "Testo dettato" in bad.json()["detail"][0]["msg"]
