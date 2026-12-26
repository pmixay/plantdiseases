"""Shared HTTP identity and etiquette for Wikimedia (and iNaturalist) fetches.

Wikimedia's robot policy (https://w.wiki/4wJS) and API rate limits
(https://www.mediawiki.org/wiki/Wikimedia_APIs/Rate_limits) ask every
automated client to:

- send a ``User-Agent`` of the form ``Name/version (contact) library/version``.
  A client whose agent carries no e-mail or URL is "unidentified" and gets the
  lowest tier, which one species card can exhaust on its own;
- keep at most two media downloads in flight;
- honour ``Retry-After`` on HTTP 429 and not keep knocking while throttled.

Both the species-info lookups and the photo proxy go through here, so they
present one identity and share one view of who is throttling us. The throttle
state is per *service* (Wikimedia's APIs, Wikimedia's media host, iNaturalist),
not global: a 429 from the media host must not stop an iNaturalist download.
"""
from __future__ import annotations

import email.utils
import ipaddress
import logging
import threading
import time
import urllib.parse
from dataclasses import dataclass

try:
    from .config import get_str
except ImportError:  # flat layout (uvicorn run from server/)
    from config import get_str

logger = logging.getLogger("plantdiseases.wikimedia_http")

_CLIENT = "PlantDiseases/1.2"
# Back-off after a 429: the Retry-After (or the default) doubles with every
# consecutive refusal, so a client that is still throttled asks less and less
# often instead of once per window for ever. One success clears the streak.
_DEFAULT_BACKOFF_S = 10.0
_BACKOFF_CAP_S = 900.0
_MAX_DOUBLINGS = 8

_MEDIA_HOSTS = frozenset({"upload.wikimedia.org", "thumb.wikimedia.org"})
_WIKIMEDIA_SUFFIXES = (".wikipedia.org", ".wikimedia.org", ".wikidata.org")


def contact() -> tuple[str, str]:
    """``(contact, origin)`` for the User-Agent. ``origin`` says where it came
    from: ``"configured"`` (``SPECIES_INFO_CONTACT``: a URL or e-mail),
    ``"derived"`` (this deployment's own public address, taken from
    ``ACCOUNT_ISSUER``) or ``"missing"``.

    The derived form exists because a blank setting used to mean an anonymous
    agent, and an anonymous agent is throttled first: a deployment that has a
    public HTTPS address identifies itself with it rather than not at all.
    """
    configured = (get_str("SPECIES_INFO_CONTACT", "") or "").strip()
    if configured:
        return configured, "configured"
    derived = _public_origin((get_str("ACCOUNT_ISSUER", "") or "").strip())
    if derived:
        return derived, "derived"
    return "", "missing"


def _public_origin(url: str) -> str | None:
    """``https://host/`` when ``url`` is an HTTPS URL on a public DNS name."""
    try:
        parsed = urllib.parse.urlsplit(url)
        host = (parsed.hostname or "").lower()
    except (TypeError, ValueError):
        return None
    if parsed.scheme != "https" or "." not in host or host.endswith((".local", ".internal", ".test")):
        return None
    try:
        ipaddress.ip_address(host)
    except ValueError:
        return f"https://{host}/"
    return None  # a bare IP address is not a way to reach anyone


def _library() -> str:
    try:
        import requests  # lazy — the server starts without it
    except Exception:  # pragma: no cover
        return ""
    return f" python-requests/{requests.__version__}"


def user_agent(purpose: str) -> str:
    """``PlantDiseases/<v> (<contact>; plant care app; <purpose>) <library>``:
    the shape Wikimedia's User-Agent policy documents, contact first.

    The contact is deployment config, never hard-coded in the repository; see
    :func:`contact`. Without any, the agent is still descriptive but counts as
    unidentified.
    """
    who, _origin = contact()
    inner = f"{who}; plant care app; {purpose}" if who else f"plant care app; {purpose}"
    return f"{_CLIENT} ({inner}){_library()}"


def retry_after_seconds(value: str | None, now: float | None = None) -> float | None:
    """Seconds to wait from a ``Retry-After`` header (delta-seconds or an
    HTTP date); ``None`` when absent or unparseable."""
    if not value:
        return None
    value = value.strip()
    if value.isdigit():
        return float(value)
    try:
        when = email.utils.parsedate_to_datetime(value)
    except (TypeError, ValueError):
        return None
    if when is None:
        return None
    return max(0.0, when.timestamp() - (time.time() if now is None else now))


# ── per-service throttle state ─────────────────────────────────────────


@dataclass
class _Service:
    until: float = 0.0  # monotonic clock: no request before this
    streak: int = 0  # consecutive 429s
    requests: int = 0
    throttled: int = 0
    last_ok_at: float | None = None  # wall clock, for the staff panel
    last_throttled_at: float | None = None


_lock = threading.Lock()
_services: dict[str, _Service] = {}


def service_of(url: str) -> str:
    """Which rate limit a URL counts against: ``wikimedia_media``,
    ``wikimedia_api``, or the host itself for everything else."""
    try:
        host = (urllib.parse.urlsplit(url).hostname or "").lower()
    except (TypeError, ValueError):
        return "unknown"
    if host in _MEDIA_HOSTS:
        return "wikimedia_media"
    if host.endswith(_WIKIMEDIA_SUFFIXES):
        return "wikimedia_api"
    return host or "unknown"


def backoff_remaining(url: str) -> float:
    """Seconds until the service behind ``url`` may be asked again; 0 if now."""
    with _lock:
        service = _services.get(service_of(url))
        return 0.0 if service is None else max(0.0, service.until - time.monotonic())


def note_throttled(url: str, retry_after_s: float | None) -> float:
    """Record a 429 and return how long to stay away from that service."""
    base = retry_after_s if retry_after_s and retry_after_s > 0 else _DEFAULT_BACKOFF_S
    with _lock:
        service = _services.setdefault(service_of(url), _Service())
        service.requests += 1
        service.throttled += 1
        service.streak += 1
        service.last_throttled_at = time.time()
        wait = min(_BACKOFF_CAP_S, base * 2 ** min(service.streak - 1, _MAX_DOUBLINGS))
        service.until = max(service.until, time.monotonic() + wait)
        first = service.streak == 1
    if first:
        # Once per episode, at a level an operator sees: a throttle is the
        # usual reason species photos stop loading.
        logger.warning(
            "Throttled by %s (HTTP 429); backing off. Identity: %s contact.",
            service_of(url), contact()[1],
        )
    return wait


def note_ok(url: str) -> None:
    """Record an answered request: the service is serving us again."""
    with _lock:
        service = _services.setdefault(service_of(url), _Service())
        service.requests += 1
        service.streak = 0
        service.last_ok_at = time.time()


def status_snapshot() -> dict:
    """Identity and per-service throttle state for the staff panel. Counts are
    per process, since it started; no URL or species name is kept."""
    _who, origin = contact()
    now = time.monotonic()
    with _lock:
        services = {
            name: {
                "backoff_seconds": round(max(0.0, s.until - now), 1),
                "streak": s.streak,
                "requests": s.requests,
                "throttled": s.throttled,
                "last_ok_at": s.last_ok_at,
                "last_throttled_at": s.last_throttled_at,
            }
            for name, s in _services.items()
        }
    return {"contact": origin, "services": services}


def reset_state() -> None:
    """Forget every service's throttle state (tests)."""
    with _lock:
        _services.clear()
