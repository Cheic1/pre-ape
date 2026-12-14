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


# --- sesto giro: errori segnalati dai geometri -----------------------------

import pytest  # noqa: E402


@pytest.mark.parametrize("word,value", [
    ("centoventi", 120), ("ventiquattro", 24), ("settantotto", 78), ("ottantacinque", 85),
    ("duemilaquindici", 2015), ("millenovecentosessantotto", 1968), ("centottanta", 180),
    ("ventuno", 21), ("trecentoquaranta", 340), ("settembre", None), ("uno", None),
])
def test_it_number(word, value):
    assert dettatura.it_number(word) == value


@pytest.mark.parametrize("text,expected", [
    ("centoventi metri quadri", {"square_meters": 120.0}),
    ("cento venti metri quadri", {"square_meters": 120.0}),
    ("settantotto mq", {"square_meters": 78.0}),
    ("altezza due virgola settanta", {"avg_height": 2.7}),
    ("villetta costruita nel millenovecentosessantotto", {"anno_costruzione": 1968}),
    ("costruzione 2005", {"anno_costruzione": 2005}),
    ("caldaia a metano da ventiquattro chilowatt del duemilaquindici",
     {"potenza_kw": 24.0, "anno_generatore": 2015}),
    ("tre kWp di fotovoltaico", {"fotovoltaico_kwp": 3.0}),
    ("infissi in p v c", {"telaio": "PVC"}),
    ("serramenti in P.V.C.", {"telaio": "PVC"}),
    ("villetta su tre piani", {"numero_piani": 3}),
    ("2 piani riscaldati", {"numero_piani": 2}),
    ("tetto isolato con dieci centimetri", {"isolamento_copertura_cm": 10}),
    ("pannelli radianti", {"terminali": "pavimento"}),
    ("muri in tufo", {"muratura": "pietra"}),
    ("zona climatica E", {"zona_climatica": "E"}),
])
def test_values_spoken(text, expected):
    r = dettatura.propose(text, NO_LLM)
    got = {**r["building"], **r["survey"]}
    for k, v in expected.items():
        assert got.get(k) == v, (text, got)


@pytest.mark.parametrize("text,key,value", [
    ("infissi non in PVC", "telaio", None),
    ("senza valvole termostatiche", "regolazione", None),
    ("niente VMC", "vmc", "nessuna"),
    ("non c'è riscaldamento a pavimento", "terminali", None),
    ("solare termico no", "solare_termico", False),
    ("senza aria condizionata", "raffrescamento", "nessuno"),
    ("Non è un condominio", "tipologia", None),
    ("caldaia non a condensazione", "generatore", "caldaia_tradizionale"),
    ("zona climatica E", "regolazione", None),
])
def test_negations(text, key, value):
    r = dettatura.propose(text, NO_LLM)
    assert {**r["building"], **r["survey"]}.get(key) == value, (text, r["building"])


def test_correction_uses_last_value():
    r = dettatura.propose("dodici metri quadri... no scusa cento metri quadri", NO_LLM)
    assert r["survey"]["square_meters"] == 100.0
    assert any("Correzione" in a for a in r["avvisi"])


@pytest.mark.parametrize("text,gen,gen2,quota", [
    ("caldaia a gas metano a condensazione", "caldaia_condensazione", None, None),
    ("Caldaia a metano, stufa a pellet come integrazione al venti per cento",
     "caldaia_tradizionale", "stufa_pellet", 20),
    ("Caldaia a gasolio. Radiatori elettrici in bagno.", "caldaia_tradizionale",
     "radiatori_elettrici", None),
    ("caldaia a gasolio, stufa a legna in cucina", "caldaia_tradizionale", "stufa_legna", None),
    ("caldaia a condensazione dismessa, ora pompa di calore 2019", "pompa_calore_aria_acqua",
     None, None),
    ("pompa di calore split aria aria", "split_aria_aria", None, None),
    ("pompa di colore", "pompa_calore_aria_acqua", None, None),
])
def test_generators(text, gen, gen2, quota):
    b = dettatura.propose(text, NO_LLM)["building"]
    assert b.get("generatore") == gen and b.get("generatore_integrazione") == gen2, b
    assert b.get("quota_integrazione_pct") == quota
    if gen == "caldaia_tradizionale" and "metano" in text.lower():
        assert b["combustibile"] == "metano"


def test_solar_acs_is_not_combined_and_heat_pump_for_acs_is_not_generator():
    b = dettatura.propose("pannelli solari per l'acqua calda, scaldacqua a pompa di calore",
                          NO_LLM)["building"]
    assert b["solare_termico"] is True and b["acs"] == "pompa_calore_acs"
    assert "generatore" not in b


def test_comune_without_preposition_and_not_from_address():
    assert dettatura.propose("Clusone. Villetta del 1980", NO_LLM)["building"]["comune"] == "Clusone"
    b = dettatura.propose("in via Roma 5 a Sondrio", NO_LLM)["building"]
    assert b["comune"] == "Sondrio"
    assert "comune" not in dettatura.propose("Cento metri quadri", NO_LLM)["building"]


def test_condominio_floors_are_not_heated_floors_and_warn():
    r = dettatura.propose("condominio di sei piani, appartamento al terzo piano", NO_LLM)
    assert "numero_piani" not in r["building"] and r["building"]["tipologia"] == "appartamento"
    assert any("Condominio" in a for a in r["avvisi"])


def test_implausible_values_warn():
    r = dettatura.propose("villetta del 1800, ventiquattro mq", NO_LLM)
    assert any("1800" in a for a in r["avvisi"]) and any("piccola" in a for a in r["avvisi"])


# --- settimo giro -------------------------------------------------------------

@pytest.mark.parametrize("text,key,value", [
    ("dodici metri quadri, no scusa, cento", "square_meters", 100.0),
    ("centoquaranta metri quadri… no scusa, centoventi", "square_meters", 120.0),
    ("infissi in PVC, no, scusa, in legno", "telaio", "Legno"),
    ("infissi non in PVC ma in alluminio", "telaio", "Alluminio"),
    ("tre piani no due piani", "numero_piani", 2),
    ("Clusone, no, a Treviglio", "comune", "Treviglio"),
    ("solare termico no, senza aria condizionata", "raffrescamento", "nessuno"),
    ("Potenza ventiquattro chilowatt", "comune", None),
    ("pompa di calore installata nel duemilaventi tre chilowatt", "anno_generatore", 2020),
    ("pompa di calore installata nel duemilaventi tre chilowatt", "potenza_kw", 3.0),
    ("pompa di calore, costruita nel duemilacinque", "anno_generatore", None),
    ("Caldaia... a condensazione del duemilaquindici.", "generatore", "caldaia_condensazione"),
    ("Casa a Monza, anno millenovecentosessantotto", "anno_costruzione", 1968),
    ("casa di pietra del millenovecentoventicinque", "anno_costruzione", 1925),
    ("Caldaia a gas, anzi no, pompa di calore aria acqua", "combustibile", None),
    ("caldaia a metano del 1995 dismessa, ora pompa di calore", "generatore", "pompa_calore_aria_acqua"),
    ("split aria aria", "generatore", "split_aria_aria"),
    ("villetta bifamiliare", "tipologia", "bifamiliare"),
    ("altezza tre metri e dieci", "avg_height", 3.1),
    ("Ventiquattro metri quadri di finestre", "square_meters", None),
    ("Ventiquattro metri quadri di finestre", "superficie_finestrata", 24.0),
    ("cappotto esterno... spessore dieci centimetri", "spessore_muri", None),
    ("cappotto esterno... spessore dieci centimetri", "isolamento_pareti_cm", 10),
    ("a Gravedona, villetta", "comune", "Gravedona ed Uniti"),
    ("vmc non presente, solare termico non c'è, vetri tripli", "vmc", "nessuna"),
    ("anni settantuno, zona E", "anno_costruzione", 1971),
    ("anni settantuno, zona E", "zona_climatica", "E"),
    ("stufa a legna in integrazione caldaia al venti per cento", "generatore", "caldaia_tradizionale"),
    ("Caldaia a metano. Stufa a legna in integrazione al 20 per cento.", "quota_integrazione_pct", 20),
])
def test_round7(text, key, value):
    r = dettatura.propose(text, NO_LLM)
    assert {**r["building"], **r["survey"]}.get(key) == value, (text, r["building"], r["survey"])


def test_same_boiler_for_hot_water_is_not_a_second_generator():
    b = dettatura.propose("caldaia a condensazione del 2015, acqua calda dalla stessa caldaia",
                          NO_LLM)["building"]
    assert b["generatore"] == "caldaia_condensazione" and "generatore_integrazione" not in b


# --- ottavo giro --------------------------------------------------------------

@pytest.mark.parametrize("text,key,value", [
    ("in PVC, no scusa, in legno", "telaio", "Legno"),
    ("serramenti in PVC, vetro doppio, poi no, in legno.", "telaio", "Legno"),
    ("Infissi in P.V.C., no scusa, in legno", "telaio", "Legno"),
    ("Stufa a legna in integrazione alla caldaia al venti per cento.", "generatore", "caldaia_tradizionale"),
    ("Stufa a legna in integrazione alla caldaia al venti per cento.", "quota_integrazione_pct", 20),
    ("Caldaia a gas, a condensazione.", "generatore", "caldaia_condensazione"),
    ("COP tre e mezzo", "cop", 3.5),
    ("Sessanta metri quadri? no, centosessanta. A Gravedona.", "square_meters", 160.0),
    ("Sessanta metri quadri? no, centosessanta. A Gravedona.", "comune", "Gravedona ed Uniti"),
    ("pannelli solari per l'acqua calda, caldaia a metano", "generatore", "caldaia_tradizionale"),
    ("villetta di cento venti metri quadri no scusa, cento, muri in mattoni forati", "square_meters", 100.0),
    ("villetta di cento venti metri quadri no scusa, cento, muri in mattoni forati", "muratura", "mattoni_forati"),
    ("metri quadri centoventi, i piani sono due", "square_meters", 120.0),
    ("metri quadri centoventi, i piani sono due", "numero_piani", 2),
    ("no pannelli solari", "solare_termico", False),
    ("casa di pietra", "muratura", "pietra"),
])
def test_round8(text, key, value):
    r = dettatura.propose(text, NO_LLM)
    assert {**r["building"], **r["survey"]}.get(key) == value, (text, r["building"], r["survey"])


def test_negated_material_and_missing_valves_warn():
    assert any("NON" in a for a in dettatura.propose("infissi non in PVC", NO_LLM)["avvisi"])
    assert any("valvole" in a for a in
               dettatura.propose("termosifoni senza valvole termostatiche", NO_LLM)["avvisi"])
