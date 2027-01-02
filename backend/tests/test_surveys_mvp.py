"""SaaS MVP: survey list, inline photos, server-side scoring, status, delete."""
import base64
import uuid

import pytest
from sqlalchemy import text

from app.models.database import engine
from conftest import create_survey

API = "/api/v1/surveys"


def _jpeg(size: int = 64) -> str:
    return "data:image/jpeg;base64," + base64.b64encode(b"\xff" * size).decode()


class TestSurveyList:
    def test_list_empty(self, client, auth_a):
        headers, _ = auth_a
        response = client.get(API, headers=headers)
        assert response.status_code == 200
        assert response.json() == []

    def test_list_requires_auth(self, client):
        assert client.get(API).status_code == 401

    def test_list_only_own_newest_first(self, client, auth_a, auth_b):
        headers_a, _ = auth_a
        headers_b, _ = auth_b
        first = create_survey(client, headers_a, title="Rossi")
        second = create_survey(client, headers_a, title="Bianchi")
        create_survey(client, headers_b, title="Altro utente")
        # touching the first one moves it to the top
        client.put(f"{API}/{first}", json={"notes": "aggiornato"}, headers=headers_a)

        rows = client.get(API, headers=headers_a).json()
        assert [r["id"] for r in rows] == [first, second]
        assert {r["title"] for r in rows} == {"Rossi", "Bianchi"}

    def test_list_has_no_photo_payload(self, client, auth_a):
        headers, _ = auth_a
        create_survey(client, headers, photos={"Facciata": _jpeg()}, additional_photos=[_jpeg()])
        row = client.get(API, headers=headers).json()[0]
        assert row["photo_count"] == 2
        assert "photos" not in row and "additional_photos" not in row


class TestSurveyFields:
    def test_roundtrip_header_notes_photos(self, client, auth_a):
        headers, _ = auth_a
        photo = _jpeg()
        survey_id = create_survey(
            client,
            headers,
            title="Pratica 12/2026",
            client_name="Mario Rossi",
            notes="Caldaia in cantina",
            photos={"Facciata": photo},
            additional_photos=[photo, photo],
        )
        data = client.get(f"{API}/{survey_id}", headers=headers).json()
        assert data["title"] == "Pratica 12/2026"
        assert data["client_name"] == "Mario Rossi"
        assert data["notes"] == "Caldaia in cantina"
        assert data["photos"] == {"Facciata": photo}
        assert data["additional_photos"] == [photo, photo]
        results = client.get(f"{API}/{survey_id}/results", headers=headers).json()
        assert results["photo_count"] == 3

    def test_score_computed_on_create_and_update(self, client, auth_a):
        headers, _ = auth_a
        survey_id = create_survey(client, headers, square_meters=100.0, building={
            "tipologia": "appartamento", "anno_costruzione": 1970,
            "generatore": "caldaia_tradizionale",
        })
        created = client.get(f"{API}/{survey_id}", headers=headers).json()
        assert created["estimated_class"] == created["energy_result"]["classe"]
        assert created["energy_score"] == created["energy_result"]["punteggio"]
        updated = client.put(
            f"{API}/{survey_id}",
            json={"building": {
                "comune": "Milano", "anno_costruzione": 2018, "tipologia": "appartamento",
                "piano": "intermedio", "telaio": "PVC", "vetro": "Triplo",
                "generatore": "pompa_calore_aria_acqua", "terminali": "pavimento",
            }},
            headers=headers,
        ).json()
        assert updated["climate_zone"] == "E"
        assert updated["energy_result"]["clima"]["comune"]["comune"] == "Milano"
        assert updated["energy_score"] > created["energy_score"]
        assert updated["building"]["generatore"] == "pompa_calore_aria_acqua"

    def test_status_complete_and_null_keeps_value(self, client, auth_a):
        headers, _ = auth_a
        survey_id = create_survey(client, headers)
        done = client.put(f"{API}/{survey_id}", json={"status": "completed"}, headers=headers)
        assert done.json()["status"] == "completed"
        kept = client.put(f"{API}/{survey_id}", json={"status": None}, headers=headers)
        assert kept.json()["status"] == "completed"

    def test_invalid_status_rejected(self, client, auth_a):
        headers, _ = auth_a
        response = client.post(API, json={"status": "deleted"}, headers=headers)
        assert response.status_code == 422


class TestPhotoValidation:
    @pytest.mark.parametrize(
        "bad",
        [
            "data:text/html;base64,PGgxPng8L2gxPg==",
            "https://evil.example/x.jpg",
            "javascript:alert(1)",
            "data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=",  # SVG can carry scripts
        ],
    )
    def test_rejects_non_raster_images(self, client, auth_a, bad):
        headers, _ = auth_a
        r1 = client.post(API, json={"photos": {"Facciata": bad}}, headers=headers)
        r2 = client.post(API, json={"additional_photos": [bad]}, headers=headers)
        assert r1.status_code == 422
        assert r2.status_code == 422

    def test_rejects_oversized_photo(self, client, auth_a):
        headers, _ = auth_a
        huge = "data:image/jpeg;base64," + "A" * 1_000_001
        response = client.post(API, json={"photos": {"Facciata": huge}}, headers=headers)
        assert response.status_code == 422

    def test_rejects_too_many_additional(self, client, auth_a):
        headers, _ = auth_a
        response = client.post(API, json={"additional_photos": [_jpeg()] * 7}, headers=headers)
        assert response.status_code == 422

    def test_body_size_limit(self, client, auth_a):
        headers, _ = auth_a
        response = client.post(
            API,
            content=b"x" * (16 * 1024 * 1024 + 1),
            headers={**headers, "Content-Type": "application/json"},
        )
        assert response.status_code == 413

    def test_body_size_limit_chunked(self, client, auth_a):
        """No Content-Length (chunked upload): the streamed bytes are counted."""
        headers, _ = auth_a

        def chunks():
            for _ in range(17):
                yield b"x" * (1024 * 1024)

        response = client.post(
            API,
            content=chunks(),
            headers={**headers, "Content-Type": "application/json"},
        )
        assert response.status_code == 413
        assert response.json()["detail"] == "Request body too large"

    def test_chunked_body_under_limit_still_works(self, client, auth_a):
        headers, _ = auth_a

        def chunks():
            yield b'{"title": '
            yield b'"chunked"}'

        response = client.post(
            API,
            content=chunks(),
            headers={**headers, "Content-Type": "application/json"},
        )
        assert response.status_code == 201
        assert response.json()["title"] == "chunked"


class TestDelete:
    def test_delete_survey_with_photo_analyses(self, client, auth_a):
        headers, _ = auth_a
        survey_id = create_survey(client, headers)
        analysis = client.post(
            "/api/v1/photo-analyses",
            json={"survey_id": survey_id, "photo_type": "caldaia", "file_path": "x.jpg"},
            headers=headers,
        )
        assert analysis.status_code == 201
        assert client.delete(f"{API}/{survey_id}", headers=headers).status_code == 204
        assert client.get(f"{API}/{survey_id}", headers=headers).status_code == 404


MINIMUM = {
    "comune": "Milano",
    "tipologia": "appartamento",
    "anno_costruzione": 1970,
    "generatore": "caldaia_tradizionale",
}


class TestMinimumData:
    """No class or score until the minimum data have been surveyed."""

    def test_empty_survey_has_no_class(self, client, auth_a):
        headers, _ = auth_a
        created = client.post(API, json={"title": "Vuota"}, headers=headers).json()
        assert created["estimated_class"] is None
        assert created["energy_score"] is None
        missing = [m["campo"] for m in created["energy_result"]["dati_mancanti"]]
        assert missing == ["comune", "tipologia", "anno_costruzione", "generatore"]
        row = client.get(API, headers=headers).json()[0]
        assert row["estimated_class"] is None and row["energy_score"] is None

    @pytest.mark.parametrize("field", sorted(MINIMUM))
    def test_each_field_is_needed(self, client, auth_a, field):
        headers, _ = auth_a
        building = {k: v for k, v in MINIMUM.items() if k != field}
        created = client.post(API, json={"building": building}, headers=headers).json()
        assert [m["campo"] for m in created["energy_result"]["dati_mancanti"]] == [field]
        assert created["estimated_class"] is None
        done = client.put(
            f"{API}/{created['id']}", json={"building": MINIMUM}, headers=headers
        ).json()
        assert done["energy_result"]["dati_mancanti"] == []
        assert done["estimated_class"] == done["energy_result"]["classe"]

    def test_climate_zone_replaces_the_comune(self, client, auth_a):
        headers, _ = auth_a
        building = {**MINIMUM, "zona_climatica": "E"}
        del building["comune"]
        created = client.post(API, json={"building": building}, headers=headers).json()
        assert created["estimated_class"] is not None

    def test_rows_saved_before_the_rule_hide_the_class_in_the_list(self, client, auth_a):
        headers, _ = auth_a
        survey_id = client.post(API, json={"title": "Vecchia"}, headers=headers).json()["id"]
        with engine.begin() as conn:  # as the previous version stored it
            conn.execute(
                text(
                    "UPDATE surveys SET estimated_class = 'F', energy_score = 10, "
                    "energy_result = (energy_result::jsonb - 'dati_mancanti')::json "
                    "WHERE id = :id"
                ),
                {"id": survey_id},
            )
        row = client.get(API, headers=headers).json()[0]
        assert row["estimated_class"] is None and row["energy_score"] is None


class TestVersionCheck:
    """PUT with base_updated_at never overwrites a newer version."""

    def test_stale_base_is_refused_and_nothing_is_written(self, client, auth_a):
        headers, _ = auth_a
        first = client.post(API, json={"title": "A"}, headers=headers).json()
        url = f"{API}/{first['id']}"
        second = client.put(
            url, json={"title": "B", "base_updated_at": first["updated_at"]}, headers=headers
        )
        assert second.status_code == 200
        stale = client.put(
            url, json={"title": "C", "base_updated_at": first["updated_at"]}, headers=headers
        )
        assert stale.status_code == 409
        stored = client.get(url, headers=headers).json()
        assert stored["title"] == "B"
        assert stored["updated_at"] == second.json()["updated_at"]
        again = client.put(
            url, json={"title": "C", "base_updated_at": stored["updated_at"] + "Z"},
            headers=headers,
        )
        assert again.status_code == 200 and again.json()["title"] == "C"

    def test_without_base_there_is_no_check(self, client, auth_a):
        headers, _ = auth_a
        survey_id = create_survey(client, headers)
        for title in ("A", "B"):
            r = client.put(f"{API}/{survey_id}", json={"title": title}, headers=headers)
            assert r.status_code == 200

    def test_base_is_not_accepted_on_create(self, client, auth_a):
        headers, _ = auth_a
        r = client.post(API, json={"base_updated_at": "2026-01-01T00:00:00"}, headers=headers)
        assert r.status_code == 422

    def test_repeated_create_with_the_same_id_is_recognised(self, client, auth_a, auth_b):
        """The client chose the id: a lost answer never becomes a duplicate."""
        headers, _ = auth_a
        body = {"id": str(uuid.uuid4()), "title": "Una sola"}
        first = client.post(API, json=body, headers=headers)
        assert first.status_code == 201 and first.json()["id"] == body["id"]
        assert first.json()["created_at"] == first.json()["updated_at"]
        assert client.post(API, json=body, headers=headers).status_code == 409
        assert len(client.get(API, headers=headers).json()) == 1
        # another user cannot take over or read it by reusing the id
        other, _ = auth_b
        assert client.post(API, json=body, headers=other).status_code == 409
        assert client.get(f"{API}/{body['id']}", headers=other).status_code == 404
        # the id cannot be changed afterwards
        r = client.put(f"{API}/{body['id']}", json={"id": str(uuid.uuid4())}, headers=headers)
        assert r.status_code == 422
