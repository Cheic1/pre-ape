"""Public visit numbers for the presentation site, read from Umami.

Umami is reached through a **share link** (Umami → Siti → Modifica →
Condividi): its code goes in ``UMAMI_SHARE_ID``. A share link is read-only,
so no Umami password is stored here. Flow (Umami 3.x API):

1. ``GET {api}/api/share/{code}`` → ``{"token": …, "websiteId": …}``
2. ``GET {api}/api/websites/{id}/stats|metrics`` with the headers
   ``x-umami-share-token`` and ``x-umami-share-context``.

Only aggregate totals leave this module (visitors, views, Accedi clicks,
traffic channels): never paths with queries, cities or single sessions.
Results are cached in memory so a busy homepage does not hammer Umami.
"""
from __future__ import annotations

import json
import logging
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from typing import Any, Callable, Dict, List, Optional

from app.core.config import settings

logger = logging.getLogger(__name__)

PERIOD_DAYS = 30
CACHE_SECONDS = 15 * 60
RETRY_SECONDS = 2 * 60
TIMEOUT_SECONDS = 5

# Umami channel ids → label shown on the site. Unknown ids fall in "Altro".
CHANNEL_LABELS = {
    "direct": "Accesso diretto",
    "organicSearch": "Ricerca su Google e altri motori",
    "paidSearch": "Annunci sui motori di ricerca",
    "organicSocial": "Social",
    "paidSocial": "Social (sponsorizzati)",
    "referral": "Link da altri siti",
    "email": "Email",
    "sms": "SMS",
    "organicVideo": "Video",
    "paidVideo": "Video",
    "organicShopping": "Altro",
    "paidShopping": "Altro",
    "paidAds": "Altro",
    "display": "Altro",
}

Fetch = Callable[[str, Dict[str, str]], Any]


class StatsUnavailable(Exception):
    """Umami not configured, unreachable or answering something unexpected."""


def api_base(cfg=settings) -> str:
    """Umami address: UMAMI_API_URL, else the origin of UMAMI_SCRIPT_URL."""
    if cfg.UMAMI_API_URL:
        return cfg.UMAMI_API_URL.rstrip("/")
    parts = urllib.parse.urlsplit(cfg.UMAMI_SCRIPT_URL or "")
    if parts.scheme in ("http", "https") and parts.netloc:
        return f"{parts.scheme}://{parts.netloc}"
    return ""


def is_configured(cfg=settings) -> bool:
    return bool(cfg.UMAMI_SHARE_ID and api_base(cfg))


def _http_get_json(url: str, headers: Dict[str, str]) -> Any:
    req = urllib.request.Request(url, headers={"Accept": "application/json", **headers})
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        raise StatsUnavailable(f"Umami ha risposto {exc.code} su {urllib.parse.urlsplit(url).path}") from exc
    except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
        raise StatsUnavailable(f"Umami non raggiungibile: {exc}") from exc


def _count(value: Any) -> int:
    # Umami 3 returns plain numbers; 2.x returned {"value": n, "prev": m}.
    if isinstance(value, dict):
        value = value.get("value", 0)
    try:
        return max(0, int(value or 0))
    except (TypeError, ValueError):
        return 0


def collect(cfg=settings, fetch: Fetch = _http_get_json, now: Optional[float] = None) -> Dict[str, Any]:
    """Ask Umami for the last PERIOD_DAYS days. Raises StatsUnavailable."""
    base = api_base(cfg)
    if not (cfg.UMAMI_SHARE_ID and base):
        raise StatsUnavailable("statistiche pubbliche non configurate")
    share = fetch(f"{base}/api/share/{urllib.parse.quote(cfg.UMAMI_SHARE_ID, safe='')}", {})
    if not isinstance(share, dict) or not share.get("token") or not share.get("websiteId"):
        raise StatsUnavailable("link di condivisione Umami non valido")
    website = urllib.parse.quote(str(share["websiteId"]), safe="")
    headers = {"x-umami-share-token": str(share["token"]), "x-umami-share-context": "1"}

    end_ms = int((now if now is not None else time.time()) * 1000)
    start_ms = end_ms - PERIOD_DAYS * 86_400_000
    window = f"startAt={start_ms}&endAt={end_ms}"

    stats = fetch(f"{base}/api/websites/{website}/stats?{window}", headers)
    channels = fetch(f"{base}/api/websites/{website}/metrics?{window}&type=channel", headers)
    events = fetch(f"{base}/api/websites/{website}/metrics?{window}&type=event", headers)
    if not isinstance(stats, dict) or not isinstance(channels, list) or not isinstance(events, list):
        raise StatsUnavailable("risposta di Umami inattesa")

    grouped: Dict[str, int] = {}
    for row in channels:
        if isinstance(row, dict):
            label = CHANNEL_LABELS.get(str(row.get("x")), "Altro")
            grouped[label] = grouped.get(label, 0) + _count(row.get("y"))
    sources: List[Dict[str, Any]] = [
        {"nome": name, "visite": n}
        for name, n in sorted(grouped.items(), key=lambda kv: (kv[0] == "Altro", -kv[1]))
        if n > 0
    ]
    accedi = sum(_count(r.get("y")) for r in events if isinstance(r, dict) and r.get("x") == "Accedi")

    return {
        "giorni": PERIOD_DAYS,
        "visitatori": _count(stats.get("visitors")),
        "visite": _count(stats.get("visits")),
        "pagine_viste": _count(stats.get("pageviews")),
        "clic_accedi": accedi,
        "provenienze": sources,
        "aggiornato_il": datetime.fromtimestamp(end_ms / 1000, tz=timezone.utc).isoformat(timespec="seconds"),
    }


class _Cache:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.data: Optional[Dict[str, Any]] = None
        self.next_try = 0.0

    def reset(self) -> None:
        with self._lock:
            self.data, self.next_try = None, 0.0

    def get(self, loader: Callable[[], Dict[str, Any]]) -> Dict[str, Any]:
        """Fresh data every CACHE_SECONDS; on failure keep serving the last
        good numbers and retry after RETRY_SECONDS."""
        with self._lock:
            if time.monotonic() < self.next_try:
                if self.data is None:
                    raise StatsUnavailable("Umami non disponibile, nuovo tentativo a breve")
                return self.data
            try:
                self.data = loader()
                self.next_try = time.monotonic() + CACHE_SECONDS
            except StatsUnavailable as exc:
                logger.warning("Statistiche del sito: %s", exc)
                self.next_try = time.monotonic() + RETRY_SECONDS
                if self.data is None:
                    raise
            return self.data


cache = _Cache()


def public_stats(cfg=settings) -> Dict[str, Any]:
    # _http_get_json looked up at call time, so tests can swap it
    return cache.get(lambda: collect(cfg, fetch=_http_get_json))
