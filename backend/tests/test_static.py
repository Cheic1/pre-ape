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


# "AI" in capitals only: "ai" is an Italian preposition.
_AI_WORDS = r"\bAI\b|\bLLM\b|(?i:intelligenza artificiale|consulente sugli interventi)"


@pytest.mark.parametrize("base_url, model, shown", [
    ("", "modello", False),  # how the AI is switched off in production
    ("http://ai.example.test/v1", "", False),
    ("http://ai.example.test/v1", "modello", True),
])
def test_site_mentions_ai_only_when_it_is_on(tmp_path, monkeypatch, base_url, model, shown):
    import re

    from app.core import advisor
    from app.core.config import settings

    monkeypatch.setattr(settings, "LLM_BASE_URL", base_url)
    monkeypatch.setattr(settings, "LLM_MODEL", model)
    assert advisor.is_enabled() is shown
    client = _stats_client(tmp_path, monkeypatch, "info@example.test")
    for path in ("/", "/demo", "/chi-sono", "/privacy"):
        body = client.get(path).text
        found = re.findall(_AI_WORDS, body)
        assert bool(found) is (shown and path == "/"), (path, found)
    home = client.get("/").text
    assert home.count('<article class="card">') == home.count("</article>") == (8 if shown else 7)
    assert "Visure e planimetrie caricate sono cifrate." in home
    for script in ("demo.js", "demo-data.js"):
        text = (REPO_SITE / script).read_text(encoding="utf-8")
        assert not re.search(_AI_WORDS, text)


def test_search_console_tag(tmp_path, monkeypatch):
    from app.core.config import settings

    _build_static(tmp_path)
    (tmp_path / "index.html").write_text("<html><head></head>sito</html>")
    monkeypatch.setattr(settings, "GOOGLE_SITE_VERIFICATION", 'abc"><script>')
    body = _load_main(monkeypatch, tmp_path).get("/").text
    assert '<meta name="google-site-verification" content="abc&quot;&gt;&lt;script&gt;">' in body


@pytest.mark.parametrize("page", ["index", "demo", "chi-sono"])
def test_shared_link_preview(page):
    """WhatsApp & co. need title, description and an absolute image URL."""
    import re

    raw = (REPO_SITE / f"{page}.html").read_text(encoding="utf-8")
    og = dict(re.findall(r'<meta property="og:([a-z:_]+)" content="([^"]+)">', raw))
    assert og["title"] and og["description"]
    canonical = re.search(r'<link rel="canonical" href="([^"]+)">', raw).group(1)
    assert og["url"] == canonical
    site = "https://preape.cheic2.it/"
    assert og["image"].startswith(site)
    image = REPO_SITE / og["image"].removeprefix(site)
    assert image.stat().st_size < 300_000  # WhatsApp drops heavier previews
    from PIL import Image

    with Image.open(image) as im:
        assert im.size == (int(og["image:width"]), int(og["image:height"]))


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
