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
