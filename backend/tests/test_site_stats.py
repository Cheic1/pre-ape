"""Public visit numbers on the homepage («Il sito in numeri»), read from Umami
through a read-only share link. No network: Umami is a fake ``fetch``."""
import pytest

from app.core import site_stats
from app.core.config import settings

WEBSITE = "aaac637a-a1e6-4219-a56e-237a181d81db"

# Shapes recorded from a real Umami 3.5.1 (docker image umamisoftware/umami:3.5.1).
UMAMI = {
    "/api/share/CodiceProva123": {"shareId": "s", "shareType": 1, "parameters": {},
                                  "websiteId": WEBSITE, "token": "tok"},
    "/stats": {"pageviews": 57, "visitors": 21, "visits": 30, "bounces": 9, "totaltime": 600,
               "comparison": {"pageviews": 0, "visitors": 0, "visits": 0, "bounces": 0, "totaltime": 0}},
    "type=channel": [{"x": "organicSearch", "y": 12}, {"x": "direct", "y": 9},
                     {"x": "organicSocial", "y": 6}, {"x": "paidShopping", "y": 1},
                     {"x": "referral", "y": 2}],
    "type=event": [{"x": "Accedi", "y": 7}, {"x": "Scrivi email", "y": 2}],
}


class FakeUmami:
    def __init__(self, fail=False):
        self.calls = []
        self.fail = fail

    def __call__(self, url, headers):
        self.calls.append((url, headers))
        if self.fail:
            raise site_stats.StatsUnavailable("giù")
        for key, value in UMAMI.items():
            if key in url:
                return value
        raise AssertionError(url)


@pytest.fixture
def configured(monkeypatch):
    monkeypatch.setattr(settings, "UMAMI_SCRIPT_URL", "https://statistiche.example.test/script.js")
    monkeypatch.setattr(settings, "UMAMI_SHARE_ID", "CodiceProva123")
    monkeypatch.setattr(settings, "UMAMI_API_URL", "")
    site_stats.cache.reset()
    yield
    site_stats.cache.reset()


def test_api_base_from_script_url_or_override(configured, monkeypatch):
    assert site_stats.api_base() == "https://statistiche.example.test"
    monkeypatch.setattr(settings, "UMAMI_API_URL", "http://host.docker.internal:3000/")
    assert site_stats.api_base() == "http://host.docker.internal:3000"
    monkeypatch.setattr(settings, "UMAMI_API_URL", "")
    monkeypatch.setattr(settings, "UMAMI_SCRIPT_URL", "")
    assert not site_stats.is_configured()


def test_collect_returns_only_aggregates(configured):
    fake = FakeUmami()
    data = site_stats.collect(fetch=fake, now=1_800_000_000)
    assert data["visitatori"] == 21
    assert data["visite"] == 30
    assert data["pagine_viste"] == 57
    assert data["clic_accedi"] == 7
    assert data["giorni"] == 30
    assert data["provenienze"] == [
        {"nome": "Ricerca su Google e altri motori", "visite": 12},
        {"nome": "Accesso diretto", "visite": 9},
        {"nome": "Social", "visite": 6},
        {"nome": "Link da altri siti", "visite": 2},
        {"nome": "Altro", "visite": 1},
    ]
    assert data["aggiornato_il"] == "2027-01-15T08:00:00+00:00"
    assert set(data) == {"giorni", "visitatori", "visite", "pagine_viste", "clic_accedi",
                         "provenienze", "aggiornato_il"}
    # the share token goes with every analytics call, with the share context
    share_url, share_headers = fake.calls[0]
    assert share_url == "https://statistiche.example.test/api/share/CodiceProva123"
    assert share_headers == {}
    for url, headers in fake.calls[1:]:
        assert f"/api/websites/{WEBSITE}/" in url
        assert "startAt=1797408000000&endAt=1800000000000" in url
        assert headers == {"x-umami-share-token": "tok", "x-umami-share-context": "1"}


def test_collect_accepts_umami_2_value_objects(configured, monkeypatch):
    old = dict(UMAMI["/stats"], visitors={"value": 4, "prev": 1})
    monkeypatch.setitem(UMAMI, "/stats", old)
    assert site_stats.collect(fetch=FakeUmami())["visitatori"] == 4


def test_invalid_share_link(configured, monkeypatch):
    monkeypatch.setitem(UMAMI, "/api/share/CodiceProva123", {"error": "not found"})
    with pytest.raises(site_stats.StatsUnavailable):
        site_stats.collect(fetch=FakeUmami())


def test_cache_keeps_last_good_numbers_when_umami_goes_down(configured, monkeypatch):
    clock = [1000.0]
    monkeypatch.setattr(site_stats.time, "monotonic", lambda: clock[0])
    calls = []

    def loader():
        calls.append(1)
        if len(calls) > 1:
            raise site_stats.StatsUnavailable("giù")
        return {"visitatori": 3}

    assert site_stats.cache.get(loader) == {"visitatori": 3}
    clock[0] += 60
    assert site_stats.cache.get(loader) == {"visitatori": 3}
    assert len(calls) == 1  # cached
    clock[0] += site_stats.CACHE_SECONDS
    assert site_stats.cache.get(loader) == {"visitatori": 3}  # stale but served
    assert len(calls) == 2
    clock[0] += 10
    site_stats.cache.get(loader)
    assert len(calls) == 2  # waits RETRY_SECONDS before asking again


def test_cache_without_data_raises_and_backs_off(configured, monkeypatch):
    clock = [1000.0]
    monkeypatch.setattr(site_stats.time, "monotonic", lambda: clock[0])
    calls = []

    def loader():
        calls.append(1)
        raise site_stats.StatsUnavailable("giù")

    for _ in range(3):
        with pytest.raises(site_stats.StatsUnavailable):
            site_stats.cache.get(loader)
    assert len(calls) == 1


def test_endpoint_404_when_not_configured(client, monkeypatch):
    monkeypatch.setattr(settings, "UMAMI_SHARE_ID", "")
    assert client.get("/api/v1/sito/statistiche").status_code == 404


def test_endpoint_serves_numbers_without_login(client, configured, monkeypatch):
    fake = FakeUmami()
    monkeypatch.setattr(site_stats, "_http_get_json", fake)
    response = client.get("/api/v1/sito/statistiche")
    assert response.status_code == 200
    assert response.json()["visitatori"] == 21
    assert response.headers["cache-control"] == "public, max-age=300"
    n = len(fake.calls)
    assert client.get("/api/v1/sito/statistiche").status_code == 200
    assert len(fake.calls) == n  # second call from the cache


def test_endpoint_503_when_umami_is_down(client, configured, monkeypatch):
    monkeypatch.setattr(site_stats, "_http_get_json", FakeUmami(fail=True))
    assert client.get("/api/v1/sito/statistiche").status_code == 503
