"""Correzioni dal test con i geometri simulati: più subalterni, superficie dal
catasto, errori in italiano, incentivi 2026 per intervento, sezione involucro."""
from app.core.energy import BuildingInputs, compute
from tests.conftest import create_survey

B = {"comune": "Mortara", "provincia": "PV", "tipologia": "bifamiliare", "anno_costruzione": 1920,
     "generatore": "caldaia_tradizionale", "combustibile": "metano"}
HOUSE = {"comune": "Mortara", "provincia": "PV", "foglio": "5", "particella": "70",
         "subalterno": "701", "categoria": "A/3", "superficie_mq": 135}
BARN = {**HOUSE, "subalterno": "702", "categoria": "C/2", "superficie_mq": 60}


def test_unit_heated_flag_overrides_category(client, auth_a):
    headers, _ = auth_a
    sid = create_survey(client, headers, building=B, square_meters=150,
                        cadastral=[HOUSE, {**BARN, "climatizzata": True}])
    import io, zipfile
    z = client.get(f"/api/v1/surveys/{sid}/cened-xml?format=1.2", headers=headers)
    archive = zipfile.ZipFile(io.BytesIO(z.content))
    xml = archive.read(archive.namelist()[0]).decode()
    assert "<subalterno>701</subalterno>" in xml and "<subalterno>702</subalterno>" in xml
    sid2 = create_survey(client, headers, building=B, square_meters=150,
                         cadastral=[{**HOUSE, "climatizzata": False}, BARN])
    body = client.get(f"/api/v1/surveys/{sid2}/cened-check", headers=headers).json()
    assert any("Nessuna unità climatizzata" in e["message"] for e in body["errors"])


def test_surface_from_cadastre_when_not_measured(client, auth_a):
    headers, _ = auth_a
    sid = create_survey(client, headers, building=B, cadastral=[HOUSE, BARN])
    result = client.get(f"/api/v1/surveys/{sid}", headers=headers).json()["energy_result"]
    sup = next(a for a in result["assunzioni"] if a["campo"] == "square_meters")
    assert "85%" in str(sup["valore"]) and "135" in str(sup["valore"])
    assert result["geometria"]["superficie_utile"] == round(135 * 0.85, 1)


def test_validation_errors_in_italian(client, auth_a):
    headers, _ = auth_a
    r = client.post("/api/v1/surveys", headers=headers,
                    json={"building": {"anno_costruzione": 1700, "classe_energetica": "B"}})
    assert r.status_code == 422
    msgs = [d["msg"] for d in r.json()["detail"]]
    assert "Anno di costruzione: deve essere almeno 1800" in msgs
    assert any("campo non previsto" in m for m in msgs)
    assert all("input" not in d for d in r.json()["detail"])


def test_incentives_per_intervention_2026():
    r = compute(BuildingInputs(comune="Milano", provincia="MI", tipologia="villetta",
                               anno_costruzione=1975, generatore="caldaia_tradizionale",
                               combustibile="metano"), square_meters=120, avg_height=2.7)
    by = {i["codice"]: i for i in r["interventi"]}
    hp = by["pompa_calore"]
    assert hp["incentivo_tipo"].startswith("Conto Termico")
    assert hp["incentivo_eur"] == round(hp["investimento_eur"] * 0.65, -1)
    # rata unica: dopo un anno il flusso ha già incassato tutto l'incentivo
    assert hp["flusso_cassa_cumulato"][1] == round(-hp["investimento_eur"] + hp["risparmio_annuo_eur"]
                                                   + hp["investimento_eur"] * 0.65)
    assert "Ecobonus" in by["cappotto"]["incentivo_tipo"]
    assert by["condensazione"]["incentivo_eur"] == 0
    assert "Bonus casa" in by["fotovoltaico"]["incentivo_tipo"]
    assert "Conto Termico 3.0" in r["note_incentivi"]


def test_sheet_has_envelope_section(client, auth_a):
    headers, _ = auth_a
    sid = create_survey(client, headers, building=B, square_meters=120)
    sheet = client.get(f"/api/v1/surveys/{sid}/cened-sheet", headers=headers).json()
    inv = next(s for s in sheet["sections"] if s["key"] == "involucro")
    assert any(r["label"].startswith("Pareti") and "U ≈" in r["value"] for r in inv["rows"])


def _xml12(client, headers, sid):
    import io, zipfile
    z = client.get(f"/api/v1/surveys/{sid}/cened-xml?format=1.2", headers=headers)
    archive = zipfile.ZipFile(io.BytesIO(z.content))
    return archive.read(archive.namelist()[0]).decode()


def test_round2_literal_errors_and_auth_in_italian(client, auth_a):
    headers, _ = auth_a
    r = client.post("/api/v1/surveys", headers=headers, json={"building": {"piano": "attico"}})
    msg = r.json()["detail"][0]["msg"]
    assert " or " not in msg and "'ultimo' o 'unico'" in msg
    bad = client.post("/api/v1/auth/login", json={"email": "nessuno@prova.test", "password": "x" * 10})
    assert bad.json()["detail"] == "Email o password non corretti"


def test_round2_xml_notes_and_check_warnings(client, auth_a):
    headers, _ = auth_a
    b = {**B, "tipologia": "appartamento", "piano": "intermedio", "isolamento_copertura_cm": 10,
         "acs": "combinata"}
    sid = create_survey(client, headers, building=b, square_meters=90, cadastral=[HOUSE])
    xml = _xml12(client, headers, sid)
    assert "<descrizione_acs>Produzione combinata con il riscaldamento</descrizione_acs>" in xml
    msgs = [w["message"] for w in
            client.get(f"/api/v1/surveys/{sid}/cened-check", headers=headers).json()["warnings"]]
    assert any("Numero piani" in m for m in msgs)
    assert any("Piano intermedio con isolamento della copertura" in m for m in msgs)


def test_round2_cop_and_integration_generator():
    base = BuildingInputs(**{**B, "generatore": "pompa_calore_aria_acqua", "combustibile": None})
    low = compute(BuildingInputs(**{**base.model_dump(), "cop": 2.0}), square_meters=120)
    high = compute(BuildingInputs(**{**base.model_dump(), "cop": 5.0}), square_meters=120)
    assert high["ep"]["gl_nren"] < low["ep"]["gl_nren"]
    mixed = compute(BuildingInputs(**{**base.model_dump(), "generatore_integrazione": "stufa_pellet",
                                      "quota_integrazione_pct": 40}), square_meters=120)
    assert mixed["ep"]["gl_nren"] != compute(base, square_meters=120)["ep"]["gl_nren"]
    wood = compute(BuildingInputs(**{**B, "combustibile": "pellet"}), square_meters=120)
    assert wood["ep"]["gl_ren"] > 0


def test_round3_warnings(client, auth_a):
    headers, _ = auth_a
    r = compute(BuildingInputs(comune="Brescia", provincia="BS", gradi_giorno=900), square_meters=90)
    assert any(n.startswith("Zona climatica") for n in r["note"])
    r = compute(BuildingInputs(**{**B, "cop": 3.5}), square_meters=90)
    assert any(n.startswith("COP 3.5 ignorato") for n in r["note"])

    b = {k: v for k, v in B.items() if k not in ("comune", "provincia")}
    b.update(tipologia="appartamento", piano="intermedio", copertura="sottotetto",
             zona_climatica="B", generatore_integrazione="stufa_pellet", quota_integrazione_pct=30)
    sid = create_survey(client, headers, building=b, square_meters=90, cadastral=[HOUSE])
    survey = client.get(f"/api/v1/surveys/{sid}", headers=headers).json()
    assert survey["energy_result"]["clima"]["comune"]["comune"] == "Mortara"  # dal catasto
    assert survey["energy_result"]["impianto"]["quota_integrazione_pct"] == 30
    msgs = [w["message"] for w in
            client.get(f"/api/v1/surveys/{sid}/cened-check", headers=headers).json()["warnings"]]
    assert any("Tipo di copertura indicato" in m for m in msgs)
    assert any("Secondo generatore" in m for m in msgs)
    assert any(m.startswith("Zona climatica B") for m in msgs)

    found = client.get("/api/v1/climate/resolve?comune=Gavirate", headers=headers)
    assert found.status_code == 200 and found.json()["zona"] == "E"


def test_round5_warnings(client, auth_a):
    headers, _ = auth_a
    r = compute(BuildingInputs(**B), square_meters=0, catasto_mq=100)
    assert any("0 m²: dato non valido, la stima usa 85" in n for n in r["note"])
    r = compute(BuildingInputs(comune="Brescia", provincia="BS", gradi_giorno=2900), square_meters=90)
    assert any(n.startswith("Gradi giorno 2900") for n in r["note"])
    r = compute(BuildingInputs(**{**B, "generatore_integrazione": "stufa_legna"}), square_meters=90)
    assert any(n.startswith("Biomassa") for n in r["note"])
    r = compute(BuildingInputs(**{**B, "generatore": "pompa_calore_aria_acqua", "combustibile": None}),
                square_meters=90)
    assert any(a["campo"] == "cop" for a in r["assunzioni"])

    villa = {**B, "tipologia": "villetta", "piano": "terra", "copertura": "sottotetto"}
    sid = create_survey(client, headers, building=villa, square_meters=150, cadastral=[HOUSE])
    msgs = [w["message"] for w in
            client.get(f"/api/v1/surveys/{sid}/cened-check", headers=headers).json()["warnings"]]
    assert not any("Tipo di copertura indicato" in m for m in msgs)
