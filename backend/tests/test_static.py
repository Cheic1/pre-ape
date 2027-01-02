"""Serving the web build (single origin, STATIC_DIR): presentation site on
"/", Flutter app on "/app/"."""
import importlib.util
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

MAIN = Path(__file__).resolve().parent.parent / "main.py"
REPO_SITE = Path(__file__).resolve().parents[2] / "site"

SITE_INDEX = (
    "<html>sito<!--contatto--><a href='mailto:{{SITE_CONTACT_EMAIL}}'>"
    "{{SITE_CONTACT_EMAIL}}</a><!--/contatto--><a href='/app/'>Accedi</a></html>"
)


def _load_main(monkeypatch, static_dir, contact=""):
    monkeypatch.setenv("STATIC_DIR", str(static_dir))
    from app.core.config import settings

    monkeypatch.setattr(settings, "SITE_CONTACT_EMAIL", contact)
    spec = importlib.util.spec_from_file_location("main_with_static", MAIN)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return TestClient(module.app)


def _build_static(root: Path):
    (root / "index.html").write_text(SITE_INDEX)
    (root / "404.html").write_text("<html>non trovata</html>")
    (root / "site.css").write_text("body{}")
    app_dir = root / "app"
    (app_dir / "assets").mkdir(parents=True)
    (app_dir / "index.html").write_text('<html><base href="/app/">app</html>')
    (app_dir / "main.dart.js").write_text("console.log('v2')")
    (app_dir / "assets" / "AssetManifest.json").write_text("{}")


@pytest.fixture
def static_client(tmp_path, monkeypatch):
    _build_static(tmp_path)
    return _load_main(monkeypatch, tmp_path)


@pytest.mark.parametrize(
    "path",
    ["/", "/index.html", "/site.css", "/app/", "/app/index.html", "/app/main.dart.js",
     "/app/assets/AssetManifest.json", "/app/qualsiasi/rotta"],
)
def test_web_build_is_never_served_stale(static_client, path):
    """Flutter file names have no content hash: every file must be revalidated,
    or after a deploy the browser keeps running the old main.dart.js."""
    response = static_client.get(path)
    assert response.status_code == 200
    assert response.headers["cache-control"] == "no-cache"


def test_root_is_the_presentation_site_with_login_button(static_client):
    body = static_client.get("/").text
    assert "sito" in body
    assert "href='/app/'" in body


def test_app_routes_fall_back_to_the_flutter_index(static_client):
    for path in ("/app/", "/app/qualsiasi/rotta"):
        assert "app</html>" in static_client.get(path).text


def test_app_without_slash_redirects(static_client):
    response = static_client.get("/app", follow_redirects=False)
    assert response.status_code == 308
    assert response.headers["location"] == "/app/"


def test_unknown_site_path_is_a_404_page(static_client):
    response = static_client.get("/pagina-che-non-esiste")
    assert response.status_code == 404
    assert "non trovata" in response.text


def test_no_path_traversal_out_of_static_dir(static_client, tmp_path):
    (tmp_path.parent / "segreto.txt").write_text("x")
    for path in ("/app/../../segreto.txt", "/../segreto.txt", "/app/%2e%2e/%2e%2e/segreto.txt"):
        assert "x" != static_client.get(path).text


def test_contact_box_hidden_without_email(static_client):
    body = static_client.get("/").text
    assert "{{" not in body
    assert "mailto" not in body


def test_contact_box_filled_and_escaped(tmp_path, monkeypatch):
    _build_static(tmp_path)
    client = _load_main(monkeypatch, tmp_path, contact='info@example.test"><script>')
    body = client.get("/").text
    assert "mailto:info@example.test&quot;&gt;&lt;script&gt;" in body
    assert "<script>" not in body
    assert "{{" not in body


def test_api_paths_do_not_fall_back_to_index(static_client):
    assert static_client.get("/api/v1/nope").status_code == 404


def test_head_is_answered_like_get(static_client):
    response = static_client.head("/app/main.dart.js")
    assert response.status_code == 200
    assert response.headers["cache-control"] == "no-cache"
    assert response.content == b""


def test_head_on_presentation_site(static_client):
    response = static_client.head("/")
    assert response.status_code == 200


def test_health_answers_head(static_client):
    assert static_client.head("/health").status_code == 200


def test_repo_site_has_login_button_and_no_leftover_placeholders():
    """The real `site/` dir: Accedi points at the app and, with no contact
    email configured, no {{…}} placeholder survives."""
    import importlib

    main = importlib.import_module("main")
    raw = (REPO_SITE / "index.html").read_text(encoding="utf-8")
    rendered = main._render_site_index(raw, "")
    assert 'href="/app/"' in rendered
    assert "Accedi" in rendered
    assert "{{" not in rendered
    assert "non sostituisce" in rendered  # stima preliminare, non un APE
    assert 'href="/chi-sono"' in rendered
    assert 'href="/demo"' in rendered
    for asset in ("chi-sono.html", "demo.html", "demo.js", "demo-data.js", "site.css", "favicon.svg", "404.html", "flutter_service_worker.js"):
        assert (REPO_SITE / asset).is_file()
    for img in ("passo1_dati", "passo2_involucro", "passo3_classe", "interventi"):
        assert (REPO_SITE / "img" / f"{img}.jpg").is_file()


def test_site_pages_have_clean_urls(tmp_path, monkeypatch):
    _build_static(tmp_path)
    (tmp_path / "chi-sono.html").write_text("<html>chi sono</html>")
    client = _load_main(monkeypatch, tmp_path)
    assert "chi sono" in client.get("/chi-sono").text
    assert "chi sono" in client.get("/chi-sono.html").text
    assert client.get("/chi-sono-no").status_code == 404


def _stats_client(tmp_path, monkeypatch, contact):
    from app.core.config import settings

    static = tmp_path / "static"
    static.mkdir()
    _build_static(static)
    for page in ("index", "chi-sono", "demo", "privacy"):
        (static / f"{page}.html").write_text((REPO_SITE / f"{page}.html").read_text(encoding="utf-8"))
    monkeypatch.setattr(settings, "UMAMI_SCRIPT_URL", "https://visite.example.test/script.js")
    monkeypatch.setattr(settings, "UMAMI_WEBSITE_ID", "id-di-prova")
    return _load_main(monkeypatch, static, contact=contact)


def test_statistics_on_site_pages_but_never_in_the_app(tmp_path, monkeypatch):
    client = _stats_client(tmp_path, monkeypatch, "info@example.test")
    for path in ("/", "/chi-sono", "/demo", "/demo.html", "/privacy"):
        body = client.get(path).text
        assert body.count('data-website-id="id-di-prova"') == 1, path
        assert 'href="/privacy"' in body
        assert 'data-umami-event="Accedi"' in body
        assert "{{" not in body
    assert "umami" not in client.get("/app/").text
    assert "info@example.test" in client.get("/privacy").text


def test_no_statistics_without_a_contact_for_the_privacy_notice(tmp_path, monkeypatch):
    client = _stats_client(tmp_path, monkeypatch, "")
    for path in ("/", "/chi-sono", "/demo"):
        body = client.get(path).text
        assert "data-website-id" not in body
        assert "/privacy" not in body
    assert client.get("/privacy").status_code == 404
    assert client.get("/privacy.html").status_code == 404


def test_search_console_tag(tmp_path, monkeypatch):
    from app.core.config import settings

    _build_static(tmp_path)
    (tmp_path / "index.html").write_text("<html><head></head>sito</html>")
    monkeypatch.setattr(settings, "GOOGLE_SITE_VERIFICATION", 'abc"><script>')
    body = _load_main(monkeypatch, tmp_path).get("/").text
    assert '<meta name="google-site-verification" content="abc&quot;&gt;&lt;script&gt;">' in body


def test_sitemap_lists_existing_pages():
    import re

    urls = re.findall(r"<loc>https://preape\.cheic2\.it/([^<]*)</loc>", (REPO_SITE / "sitemap.xml").read_text())
    assert urls and all((REPO_SITE / f"{u or 'index'}.html").is_file() for u in urls)
    assert "sitemap.xml" in (REPO_SITE / "robots.txt").read_text()


def test_demo_page_numbers_come_from_the_engine():
    """site/demo-data.js must match what the engine computes today.
    When it fails: cd backend && python -m app.esempi.demo_sito"""
    from app.esempi.demo_sito import genera

    assert (REPO_SITE / "demo-data.js").read_text(encoding="utf-8") == genera()


def test_demo_page_images_exist_and_tour_matches_the_numbers():
    import re

    page = (REPO_SITE / "demo.html").read_text(encoding="utf-8")
    images = re.findall(r'src="/(img/[^"]+)"', page)
    assert len(images) == 7
    assert all((REPO_SITE / i).is_file() for i in images)
    data = (REPO_SITE / "demo-data.js").read_text(encoding="utf-8")
    assert "classe F, con una spesa stimata di 1.295 €" in page
    assert '"classe": "F",\n  "ep": 144.6,\n  "spesa": 1295' in data


def test_public_numbers_section_only_with_a_share_link(tmp_path, monkeypatch):
    """«Il sito in numeri» (and its line in /privacy) appears only when the
    statistics are on AND Umami has a share link for the public totals."""
    from app.core.config import settings

    monkeypatch.setattr(settings, "UMAMI_SHARE_ID", "")
    client = _stats_client(tmp_path, monkeypatch, "info@example.test")
    assert 'id="numeri"' not in client.get("/").text
    assert "numeri.js" not in client.get("/").text
    assert "Il sito in numeri" not in client.get("/privacy").text

    monkeypatch.setattr(settings, "UMAMI_SHARE_ID", "CodiceProva123")
    client = _load_main(monkeypatch, tmp_path / "static", contact="info@example.test")
    home = client.get("/").text
    assert '<section id="numeri" class="section section--alt" hidden>' in home
    assert '<script defer src="/numeri.js"></script>' in home
    assert "Il sito in numeri" in client.get("/privacy").text


def test_public_numbers_need_the_statistics_switch(tmp_path, monkeypatch):
    from app.core.config import settings

    monkeypatch.setattr(settings, "UMAMI_SHARE_ID", "CodiceProva123")
    client = _stats_client(tmp_path, monkeypatch, "")  # no contact = statistics off
    assert 'id="numeri"' not in client.get("/").text


def test_repo_site_numbers_script_exists():
    js = (REPO_SITE / "numeri.js").read_text(encoding="utf-8")
    assert "/api/v1/sito/statistiche" in js
    assert "innerHTML" not in js  # values go in with textContent only
