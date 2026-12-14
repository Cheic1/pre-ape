"""Profilo dello studio (/me/studio), segnalazioni (/feedback) e controllo CENED."""
import base64

import pytest

from app.core.config import settings
from tests.conftest import create_survey, register_user

PNG = "data:image/png;base64," + base64.b64encode(b"\x89PNG\r\n\x1a\n" + b"0" * 64).decode()


def test_studio_profile_roundtrip(client, auth_a):
    headers, _ = auth_a
    assert client.get("/api/v1/me/studio", headers=headers).json() == {
        "studio_nome": None, "tecnico": None, "albo": None, "indirizzo": None,
        "telefono": None, "email": None, "piva": None, "logo": None}
    body = {"studio_nome": " Studio Rossi ", "tecnico": "Geom. Mario Rossi",
            "albo": "Collegio Geometri di Pavia n. 1234", "telefono": "0382 123456",
            "logo": PNG}
    r = client.put("/api/v1/me/studio", json=body, headers=headers)
    assert r.status_code == 200, r.text
    got = client.get("/api/v1/me/studio", headers=headers).json()
    assert got["studio_nome"] == "Studio Rossi"
    assert got["logo"] == PNG
    # svuotare un campo lo cancella
    r = client.put("/api/v1/me/studio", json={"studio_nome": "Studio Rossi", "logo": ""}, headers=headers)
    assert r.status_code == 200
    assert client.get("/api/v1/me/studio", headers=headers).json()["logo"] is None


@pytest.mark.parametrize("bad", [
    {"logo": "data:text/html;base64,PHNjcmlwdD4="},
    {"logo": "data:image/png;base64," + "A" * 400_001},
    {"colore": "#fff"},
    {"studio_nome": "x" * 121},
])
def test_studio_profile_rejects_bad_input(client, auth_a, bad):
    headers, _ = auth_a
    assert client.put("/api/v1/me/studio", json=bad, headers=headers).status_code == 422


def test_studio_profile_requires_auth(client):
    assert client.get("/api/v1/me/studio").status_code == 401


def test_feedback_create_and_admin_list(client, auth_a, monkeypatch):
    headers, _ = auth_a
    survey_id = create_survey(client, headers)
    r = client.post("/api/v1/feedback", headers=headers, json={
        "category": "problema", "message": "  Il pulsante CENED non scarica  ",
        "context": "Risultati", "survey_id": survey_id, "app_version": "1.2.0"})
    assert r.status_code == 201, r.text
    assert r.json()["message"] == "Il pulsante CENED non scarica"
    assert r.json()["survey_id"] == survey_id

    # pratica di un altro utente: la segnalazione resta, il collegamento no
    other, _ = register_user(client, "other")
    r = client.post("/api/v1/feedback", headers=other,
                    json={"message": "ciao mondo", "survey_id": survey_id})
    assert r.status_code == 201
    assert r.json()["survey_id"] is None

    assert client.get("/api/v1/admin/feedback", headers=headers).status_code == 403
    admin_headers, admin_id = register_user(client, "admin")
    from app.models.database import SessionLocal, User
    with SessionLocal() as db:
        admin_email = db.get(User, admin_id).email
    monkeypatch.setattr(settings, "ADMIN_EMAILS", admin_email)
    listed = client.get("/api/v1/admin/feedback", headers=admin_headers).json()
    mine = [f for f in listed if f["survey_id"] == survey_id]
    assert len(mine) == 1 and mine[0]["context"] == "Risultati"


@pytest.mark.parametrize("bad", [
    {"message": "  "},
    {"message": "ok ok", "category": "bug"},
    {"message": "ok ok", "extra": 1},
    {"message": "x" * 4001},
])
def test_feedback_rejects_bad_input(client, auth_a, bad):
    headers, _ = auth_a
    assert client.post("/api/v1/feedback", json=bad, headers=headers).status_code == 422


def test_feedback_daily_limit(client, auth_a, monkeypatch):
    from app.api.v1 import account
    monkeypatch.setattr(account, "FEEDBACK_PER_DAY", 2)
    headers, _ = auth_a
    for _ in range(2):
        assert client.post("/api/v1/feedback", json={"message": "uno due"}, headers=headers).status_code == 201
    assert client.post("/api/v1/feedback", json={"message": "uno due"}, headers=headers).status_code == 429


BUILDING = {"comune": "Pavia", "provincia": "PV", "tipologia": "appartamento",
            "anno_costruzione": 1975, "generatore": "caldaia_tradizionale", "potenza_kw": 24}
UNIT = {"comune": "Pavia", "provincia": "PV", "foglio": "12", "particella": "345",
        "subalterno": "7", "categoria": "A/2"}


def test_cened_check_ready_with_complete_data(client, auth_a):
    headers, _ = auth_a
    sid = create_survey(client, headers, address="Via Roma 1, 27100 Pavia PV",
                        square_meters=90, avg_height=2.7, building=BUILDING, cadastral=[UNIT])
    r = client.get(f"/api/v1/surveys/{sid}/cened-check", headers=headers)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["ready"] is True and body["errors"] == [] and body["format"] == "1.2"
    assert "strutture opache" in body["warnings"][0]["message"].lower()
    r20 = client.get(f"/api/v1/surveys/{sid}/cened-check?format=2.0", headers=headers).json()
    assert r20["format"] == "2.0" and r20["ready"] is True


def test_cened_check_errors(client, auth_a):
    headers, _ = auth_a
    sid = create_survey(client, headers, address="", building={"comune": "Inesistentopoli"})
    body = client.get(f"/api/v1/surveys/{sid}/cened-check", headers=headers).json()
    fields = {e["field"] for e in body["errors"]}
    assert body["ready"] is False
    assert {"comune", "cadastral"} <= fields


def test_cened_check_outside_lombardy_and_garage_only(client, auth_a):
    headers, _ = auth_a
    unit = {**UNIT, "comune": "Torino", "provincia": "TO", "categoria": "C/6"}
    sid = create_survey(client, headers, building={**BUILDING, "comune": "Torino", "provincia": "TO"},
                        cadastral=[unit])
    msgs = " ".join(e["message"] for e in
                    client.get(f"/api/v1/surveys/{sid}/cened-check", headers=headers).json()["errors"])
    assert "Lombardia" in msgs and "Nessuna unità climatizzata" in msgs


def test_cened_check_owner_only(client, auth_a):
    headers, _ = auth_a
    sid = create_survey(client, headers)
    other, _ = register_user(client, "other")
    assert client.get(f"/api/v1/surveys/{sid}/cened-check", headers=other).status_code == 404


def test_cened_check_subalterno_and_surface(client, auth_a):
    headers, _ = auth_a
    unit = {**UNIT, "subalterno": None, "superficie_mq": 140}
    sid = create_survey(client, headers, building=BUILDING, cadastral=[unit], square_meters=80)
    body = client.get(f"/api/v1/surveys/{sid}/cened-check", headers=headers).json()
    assert any("Subalterno mancante" in e["message"] for e in body["errors"])
    assert any("molto diversa" in w["message"] for w in body["warnings"])


def test_cened_check_heat_pump_and_pellet(client, auth_a):
    headers, _ = auth_a
    hp = {**BUILDING, "generatore": "pompa_calore_aria_acqua", "anno_generatore": 2020}
    sid = create_survey(client, headers, building=hp, cadastral=[UNIT], square_meters=90)
    msgs = [w["message"] for w in
            client.get(f"/api/v1/surveys/{sid}/cened-check", headers=headers).json()["warnings"]]
    assert any("COP" in m for m in msgs)
    assert any("Anno di installazione del generatore: 2020" in m for m in msgs)

    import io, zipfile
    pellet = {**BUILDING, "generatore": "stufa_pellet"}
    sid = create_survey(client, headers, building=pellet, cadastral=[UNIT], square_meters=90)
    z = client.get(f"/api/v1/surveys/{sid}/cened-xml?format=1.2", headers=headers)
    xml = zipfile.ZipFile(io.BytesIO(z.content)).read(zipfile.ZipFile(io.BytesIO(z.content)).namelist()[0]).decode()
    assert "<combustibile>1</combustibile>" not in xml  # 1 = metano
    assert "<combustibile />" in xml
