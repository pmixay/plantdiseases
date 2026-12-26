"""Server-side proxy + disk cache for external plant photos.

The popular carousel and species cards show Wikipedia lead images. Handing the
raw ``upload.wikimedia.org`` URLs straight to the app makes the photos slow or
blank on networks where Wikimedia is throttled/blocked (notably Russia).
Instead the server fetches each photo once, caches the bytes on disk, and
serves them from its own domain — reliable everywhere and cheap on repeat
(304 revalidation via main._cached_image_response).

Guards:
- only Wikimedia/Wikipedia hosts are ever fetched (SSRF — the source URL rides
  in from server-resolved Wikipedia metadata, but the proxy endpoint is public);
- only raster images Glide can render (JPEG/PNG/WebP/GIF) are cached — Wikipedia
  mixes in SVGs, which the app can't decode;
- thumbnail widths are snapped to the ladder Wikimedia will actually render
  (see ``normalize_thumb_url``), with the full-size original as a fallback;
- Wikimedia's robot policy: an identifying User-Agent (``wikimedia_http``), at
  most two downloads in flight, and ``Retry-After`` honoured on HTTP 429: a
  throttled request backs that service off (longer with every repeat) instead
  of retrying the multi-MB original straight away, and the photo is queued to
  be fetched once the throttle lifts, so the next look at the card finds it.

Best-effort throughout: any miss returns ``None`` so the card falls back to its
placeholder, exactly as it did before this proxy existed.
"""
from __future__ import annotations

import contextlib
import hashlib
import logging
import queue
import re
import threading
import time
import urllib.parse
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

try:
    from . import wikimedia_http
    from .config import get_str
    from .wikimedia_http import retry_after_seconds, user_agent
except ImportError:  # flat layout (uvicorn run from server/)
    import wikimedia_http
    from config import get_str
    from wikimedia_http import retry_after_seconds, user_agent

logger = logging.getLogger("plantdiseases.plant_photos")

_TIMEOUT_S = 6.0
_MAX_BYTES = 16 * 1024 * 1024  # 16 MB — Wikimedia Commons originals routinely run 6-11 MB
# LRU cap; oldest-by-mtime evicted on write. species_info now hands us
# width-normalised renders (a few hundred KB) rather than multi-MB originals,
# so the same disk budget holds far more species — raised to match.
_CACHE_MAX_FILES = 1500
# The public proxy lets callers choose which allowlisted assets enter the
# cache, so count and source+variant bytes are independently bounded.
_CACHE_MAX_BYTES = 512 * 1024 * 1024
_USER_AGENT = user_agent("photo proxy")

# Wikimedia's media rules: at most two downloads in flight. A request that
# can't get a slot within the wait gives up (the card shows its placeholder)
# rather than queueing unboundedly behind a slow upstream.
_MAX_CONCURRENT_DOWNLOADS = 2
_SLOT_WAIT_S = 15.0
_download_slots = threading.BoundedSemaphore(_MAX_CONCURRENT_DOWNLOADS)
# HTTP 429: the throttling service is left alone for its Retry-After, doubling
# with every repeat (wikimedia_http keeps that state per service, so a throttled
# Wikimedia does not stop an iNaturalist photo). A request meeting a back-off
# of up to _INLINE_RETRY_MAX_S waits it out and goes ahead (Wikimedia's own
# throttle answers ``Retry-After: 10``); a longer one, or a second 429, fails
# fast, the card shows its placeholder and the photo goes to the warm-up queue
# to be fetched once the back-off ends. The app gives proxied photos a matching
# timeout (ServerConfig.PHOTO_TIMEOUT_MS).
_INLINE_RETRY_MAX_S = 10.0
# Per-thread: was the download just attempted refused with 429 (or skipped
# during a back-off)? get_or_fetch then skips the original-file fallback.
_fetch_state = threading.local()
# Background warming: photos a species card is about to show are fetched into
# the cache one at a time, spaced out, so the card's burst of requests finds
# them cached instead of meeting Wikimedia's throttle. A photo that was
# throttled stays in the queue (as ``(url, attempt)``) and is tried again after
# each back-off, up to _WARM_MAX_ATTEMPTS, instead of staying missing until
# someone happens to ask for it again.
_WARM_QUEUE_MAX = 64
_WARM_SPACING_S = 1.0
_WARM_MAX_ATTEMPTS = 6
_warm_queue: queue.Queue[tuple[str, int]] = queue.Queue(maxsize=_WARM_QUEUE_MAX)
_warm_pending: set[str] = set()
_warm_lock = threading.Lock()
_warm_thread: threading.Thread | None = None

# Only these exact hosts are fetched. The endpoint is public, so a suffix-wide
# allowlist would unnecessarily trust every present and future Wikimedia
# subdomain. These are the only hosts emitted by species_info's lookups.
# ``thumb.wikimedia.org`` is where the Wikipedia/Commons APIs now point their
# thumbnail URLs (it serves the same bytes as upload.wikimedia.org); leaving it
# off the list dropped EVERY lead image the REST summary returned.
# ``static.inaturalist.org`` hosts the CC-licensed iNaturalist photos used as a
# fallback when Wikimedia has no photo of a species.
_ALLOWED_HOSTS = frozenset({
    "upload.wikimedia.org",
    # Wikipedia's REST summary now hands out lead images on this host (same
    # path layout and bytes as upload.wikimedia.org, plus utm_* tracking
    # parameters). canonical_media_url() folds it back onto upload.
    "thumb.wikimedia.org",
    "static.inaturalist.org",
    "en.wikipedia.org",
    "ru.wikipedia.org",
})
_REDIRECT_STATUSES = frozenset({301, 302, 303, 307, 308})
_MAX_REDIRECTS = 5

_DEFAULT_DIR = Path(__file__).resolve().parent / "plant_photo_cache"
PHOTO_CACHE_DIR = Path(get_str("PLANT_PHOTO_CACHE_DIR", str(_DEFAULT_DIR)))

_write_lock = threading.Lock()

# extension → media type for the raster formats Glide renders.
_EXT_MEDIA = {
    "jpg": "image/jpeg", "png": "image/png", "webp": "image/webp", "gif": "image/gif",
}


def is_allowed_url(url: str) -> bool:
    """True for an HTTPS URL on an exact, expected Wikimedia host."""
    try:
        parsed = urllib.parse.urlparse(url)
        port = parsed.port
    except (TypeError, ValueError):
        return False
    if parsed.scheme != "https" or not parsed.hostname:
        return False
    host = parsed.hostname.lower()
    return (
        host in _ALLOWED_HOSTS
        and port in (None, 443)
        and parsed.username is None
        and parsed.password is None
        # Fragments are never sent to the origin. Accepting them would let one
        # source fan out into unlimited cache keys and repeated downloads.
        and not parsed.fragment
    )


_MEDIA_HOSTS = frozenset({"upload.wikimedia.org", "thumb.wikimedia.org"})


def canonical_media_url(url: str) -> str:
    """Fold a Wikimedia media URL onto one spelling: ``thumb.wikimedia.org``
    becomes ``upload.wikimedia.org`` and the query (Wikipedia's utm_* tracking
    parameters; media files take none) is dropped. One photo then has one cache
    key whichever form Wikipedia returned. Other URLs are returned unchanged."""
    try:
        parsed = urllib.parse.urlsplit(url)
        host = (parsed.hostname or "").lower()
    except (TypeError, ValueError):
        return url
    if host not in _MEDIA_HOSTS:
        return url
    return urllib.parse.urlunsplit(
        ("https", "upload.wikimedia.org", parsed.path, "", ""),
    )


def proxy_path(url: str | None) -> str | None:
    """App-facing relative path that proxies ``url`` through this server, or
    ``None`` when the URL is empty / not an allowed host (the caller keeps the
    ``None`` → client shows its placeholder). The client prepends the API base
    URL, matching the ``api/community/thumb/…`` convention."""
    if not url or not is_allowed_url(url):
        return None
    url = canonical_media_url(url)
    return "api/plant-photo?u=" + urllib.parse.quote(url, safe="")


def name_proxy_path(name: str, locale: str) -> str:
    """App-facing path that lets the proxy *fully resolve* a species photo from
    its scientific name (Wikipedia lookup + byte cache happen server-side). Used
    for the popular carousel so a species that only just became popular (a fresh
    scan) still resolves a photo on demand, without the bundle having to pin a
    URL at build time. Every production caller pins ``locale="en"`` by design —
    the lead image is the same photo whatever the UI language — so the parameter
    exists for the by-name lookup's benefit, not the caller's."""
    return (
        "api/plant-photo?name=" + urllib.parse.quote(name, safe="")
        + "&locale=" + urllib.parse.quote(locale or "en", safe="")
    )


# Wikimedia renders thumbnails only at a fixed ladder of widths and, since
# phab:T414805, rejects a *direct* request for any other width with HTTP 400
# ("Use thumbnail sizes listed on
# https://www.mediawiki.org/wiki/Common_thumbnail_sizes"). Hotlinking is
# precisely what this module does, so an off-ladder width is not a smaller
# photo — it is no photo at all.
#
# species_info now only ever asks for ladder widths, but URLs also reach us
# second-hand and we cannot re-issue those: an installed app caches
# /api/species-info for 7 days, so its stored `?u=…/1024px-…` links keep
# arriving here long after the server is fixed, and Wikipedia's own media-list
# srcset hands back whatever width it likes. Snapping in the one place every
# photo URL passes through heals all of them at once.
_STANDARD_THUMB_WIDTHS = (20, 40, 60, 120, 250, 330, 500, 960, 1280, 1920, 3840)
_THUMB_WIDTH_RE = re.compile(r"/(\d+)px-")


def normalize_thumb_url(url: str) -> str:
    """Snap a ``/NNNpx-`` Wikimedia thumbnail width up to the nearest width
    Wikimedia will actually render. Returned unchanged when the URL carries no
    width or already uses a ladder step."""
    match = _THUMB_WIDTH_RE.search(url)
    if match is None:
        return url
    width = int(match.group(1))
    if width in _STANDARD_THUMB_WIDTHS:
        return url
    snapped = next(
        (w for w in _STANDARD_THUMB_WIDTHS if w >= width), _STANDARD_THUMB_WIDTHS[-1],
    )
    return f"{url[:match.start()]}/{snapped}px-{url[match.end():]}"


def _original_from_thumb(url: str) -> str | None:
    """The full-size file behind a Wikimedia thumbnail URL
    (``…/commons/thumb/a/ab/Name.jpg/960px-Name.jpg`` →
    ``…/commons/a/ab/Name.jpg``), or ``None`` when ``url`` is not a thumbnail.

    Last resort only — originals are routinely 6-11 MB, which is why we ask for
    a render in the first place. But which widths Wikimedia will render is
    theirs to change (it just did), and a photo that arrives slowly beats a
    card stuck on its placeholder.
    """
    parsed = urllib.parse.urlparse(url)
    parts = parsed.path.split("/")
    if "thumb" not in parts or _THUMB_WIDTH_RE.search(url) is None:
        return None
    cut = parts.index("thumb")
    # Drop the "thumb" marker and the trailing "NNNpx-Name.ext" render segment.
    rest = parts[cut + 1:-1]
    if not rest:
        return None
    # Originals are only served from upload.wikimedia.org, never from the
    # thumbnail host the render URL may carry.
    host = "upload.wikimedia.org" if parsed.hostname == "thumb.wikimedia.org" else parsed.netloc
    return urllib.parse.urlunparse(
        parsed._replace(netloc=host, path="/".join(parts[:cut] + rest), query=""),
    )


def _digest(url: str) -> str:
    return hashlib.sha256(url.encode("utf-8")).hexdigest()[:32]


def _existing(url: str) -> Path | None:
    digest = _digest(url)
    for ext in _EXT_MEDIA:
        path = PHOTO_CACHE_DIR / f"{digest}.{ext}"
        if path.is_file():
            return path
    return None


def _sniff(data: bytes) -> str | None:
    """Return the file extension for a known raster format, else ``None``."""
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    if data[:3] == b"\xff\xd8\xff":
        return "jpg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "png"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "gif"
    return None


def media_type_for(path: Path) -> str:
    return _EXT_MEDIA.get(path.suffix.lstrip(".").lower(), "application/octet-stream")


def _prune() -> None:
    """Keep source and derived caches bounded, dropping oldest sources first."""
    sources: list[tuple[Path, float, int]] = []
    for path in PHOTO_CACHE_DIR.glob("*.*"):
        try:
            if path.is_file():
                info = path.stat()
                sources.append((path, info.st_mtime, info.st_size))
        except OSError:
            continue
    sources.sort(key=lambda item: item[1])

    variant_dir = PHOTO_CACHE_DIR / ".webp"
    variants: dict[str, list[tuple[Path, int]]] = {}
    source_stems = {path.stem for path, _mtime, _size in sources}
    for path in variant_dir.glob("*.webp"):
        try:
            if not path.is_file():
                continue
            size = path.stat().st_size
        except OSError:
            continue
        source_stem = path.name.split(".", 1)[0]
        if source_stem not in source_stems:
            # Derived files have no value once their source was evicted. This
            # also cleans variants orphaned by older count-only deployments.
            with contextlib.suppress(OSError):
                path.unlink()
            continue
        variants.setdefault(source_stem, []).append((path, size))

    total_bytes = sum(size for _path, _mtime, size in sources) + sum(
        size for entries in variants.values() for _path, size in entries
    )
    while sources and (
        len(sources) > _CACHE_MAX_FILES or total_bytes > _CACHE_MAX_BYTES
    ):
        path, _mtime, size = sources.pop(0)
        try:
            path.unlink()
            total_bytes -= size
        except OSError:
            continue
        for variant, variant_size in variants.pop(path.stem, []):
            try:
                variant.unlink()
                total_bytes -= variant_size
            except OSError:
                continue


def prune_cache() -> None:
    """Serialize a full source+variant budget pass with cache writers."""
    with _write_lock:
        _prune()


def get_or_fetch(url: str) -> Path | None:
    """Path to the on-disk cached image for ``url``, fetching + caching on first
    use. ``None`` when the URL isn't allowed, the fetch fails/oversizes, or the
    bytes aren't a raster image Glide can render. A photo that could not be
    fetched because upstream is throttling is queued to be fetched later."""
    path, throttled = _fetch_into_cache(url)
    if path is None and throttled:
        warm([url])
    return path


def retry_after(url: str) -> int:
    """Whole seconds until the service behind ``url`` may be asked again (0 when
    it is not throttling us): the ``Retry-After`` of a photo that is missing
    for now."""
    if not is_allowed_url(url):
        return 0
    remaining = wikimedia_http.backoff_remaining(canonical_media_url(url))
    return int(remaining) + 1 if remaining > 0 else 0


def _fetch_into_cache(url: str) -> tuple[Path | None, bool]:
    """``(path, throttled)``: the cached image for ``url`` (fetched on a miss),
    and whether a miss was upstream telling us to slow down."""
    if not is_allowed_url(url):
        return None, False
    # Before anything touches the cache, so an off-ladder width and its snapped
    # form share one cache entry instead of the former permanently missing.
    url = normalize_thumb_url(canonical_media_url(url))
    hit = _existing(url)
    if hit is not None:
        with contextlib.suppress(OSError):
            hit.touch()  # bump mtime for the LRU prune
        return hit, False
    _fetch_state.throttled = False
    data = _download(url)
    throttled = bool(getattr(_fetch_state, "throttled", False))
    if data is None and not throttled:
        # The render was refused (or has gone away) but the file behind it
        # hasn't. Cached under the thumbnail's digest either way, so this
        # costs one extra fetch on a miss and nothing on a hit. Not after a
        # 429: Wikimedia asked us to slow down, and the original is the
        # heaviest request we could make.
        original = _original_from_thumb(url)
        data = _download(original) if original else None
        throttled = bool(getattr(_fetch_state, "throttled", False))
    if data is None:
        return None, throttled
    ext = _sniff(data)
    if ext is None:
        return None, False  # SVG / non-image — the app can't decode it
    out = PHOTO_CACHE_DIR / f"{_digest(url)}.{ext}"
    try:
        with _write_lock:
            PHOTO_CACHE_DIR.mkdir(parents=True, exist_ok=True)
            tmp = out.with_name(out.name + ".tmp")
            tmp.write_bytes(data)
            tmp.replace(out)
            _prune()
    except OSError:
        logger.info("Plant photo cache write failed")
        return None, False
    return out, False


@dataclass(frozen=True)
class _Throttled:
    """An HTTP 429 from upstream, with its Retry-After in seconds (if any)."""

    retry_after_s: float | None


def _backoff_remaining(url: str) -> float:
    """Seconds the service behind ``url`` still asks us to stay away."""
    return wikimedia_http.backoff_remaining(url)


def warm(urls: Iterable[str | None]) -> None:
    """Fetch these photos into the cache in the background, one at a time.

    Never blocks the caller: URLs already cached, already queued or outside
    the allowlist are skipped, and a full queue drops the rest (the photo is
    then fetched on demand as before).
    """
    for url in urls:
        if not url or not is_allowed_url(url):
            continue
        key = normalize_thumb_url(canonical_media_url(url))
        if _existing(key) is not None:
            continue
        with _warm_lock:
            if key in _warm_pending:
                continue
            try:
                _warm_queue.put_nowait((key, 0))
            except queue.Full:
                return
            _warm_pending.add(key)
            _ensure_warm_worker()


def _ensure_warm_worker() -> None:
    global _warm_thread
    if _warm_thread is None or not _warm_thread.is_alive():
        _warm_thread = threading.Thread(target=_warm_worker, name="plant-photo-warm", daemon=True)
        _warm_thread.start()


def _warm_worker() -> None:
    while True:
        key, attempt = _warm_queue.get()
        again = False
        try:
            wait = _backoff_remaining(key)
            if wait > 0:
                time.sleep(wait)
            path, throttled = _fetch_into_cache(key)
            # Still throttled: keep the photo queued for the next window, so
            # one refusal does not leave the card on its placeholder for good.
            again = path is None and throttled and attempt + 1 < _WARM_MAX_ATTEMPTS
        except Exception:  # never let one photo stop the worker
            logger.info("Plant photo warm-up failed")
        if again:
            try:
                _warm_queue.put_nowait((key, attempt + 1))
            except queue.Full:
                again = False
        if not again:
            with _warm_lock:
                _warm_pending.discard(key)
        time.sleep(_WARM_SPACING_S)


def _download(url: str) -> bytes | None:
    """Fetch ``url`` within Wikimedia's etiquette. Any 429 backs that service
    off for its Retry-After (longer on a repeat); a request arriving during a
    short back-off waits it out (no slot held while sleeping) and is retried
    once, a long one fails fast. At most two downloads are in flight. ``None``
    on any miss."""
    _fetch_state.throttled = False
    for attempt in range(2):
        remaining = _backoff_remaining(url)
        if remaining > _INLINE_RETRY_MAX_S:
            _fetch_state.throttled = True
            return None
        if remaining > 0:
            time.sleep(remaining)
        if not _download_slots.acquire(timeout=_SLOT_WAIT_S):
            logger.info("Plant photo fetch skipped: download slots busy")
            return None
        try:
            result = _download_once(url)
        finally:
            _download_slots.release()
        if not isinstance(result, _Throttled):
            if result is not None:
                wikimedia_http.note_ok(url)
            return result
        wikimedia_http.note_throttled(url, result.retry_after_s)
        logger.info("Plant photo fetch throttled upstream; backing off")
        if attempt == 0 and _backoff_remaining(url) <= _INLINE_RETRY_MAX_S:
            continue
        break
    _fetch_state.throttled = True
    return None


def _download_once(url: str) -> bytes | _Throttled | None:
    try:
        import requests  # lazy — only this path needs it
    except Exception:  # pragma: no cover
        return None
    try:
        current_url = url
        # Follow redirects ourselves. requests' default auto-follow would issue
        # the next request before we could validate its destination, allowing a
        # public Wikimedia URL to bounce this proxy into an internal service.
        for redirect_count in range(_MAX_REDIRECTS + 1):
            if not is_allowed_url(current_url):
                logger.info("Plant photo URL is outside the fetch allowlist")
                return None
            with requests.get(
                current_url,
                headers={"User-Agent": _USER_AGENT},
                timeout=_TIMEOUT_S,
                stream=True,
                allow_redirects=False,
            ) as resp:
                if resp.status_code == 429:
                    return _Throttled(retry_after_seconds(resp.headers.get("Retry-After")))
                if resp.status_code in _REDIRECT_STATUSES:
                    location = resp.headers.get("Location")
                    if not isinstance(location, str) or not location.strip():
                        logger.info("Plant photo redirect had no destination")
                        return None
                    destination = urllib.parse.urljoin(current_url, location.strip())
                    # Validate before the next requests.get call, not after it.
                    if not is_allowed_url(destination):
                        logger.info("Plant photo redirected off allowlist; skipping")
                        return None
                    if redirect_count >= _MAX_REDIRECTS:
                        logger.info("Plant photo exceeded redirect limit")
                        return None
                    current_url = destination
                    continue

                resp.raise_for_status()
                buf = bytearray()
                for chunk in resp.iter_content(64 * 1024):
                    buf.extend(chunk)
                    if len(buf) > _MAX_BYTES:
                        logger.info("Plant photo exceeded cache size limit")
                        return None
                return bytes(buf)
        return None  # unreachable: the last iteration always returns above
    except Exception:  # network blip / timeout / HTTP error — all non-fatal
        logger.info("Plant photo fetch failed; card falls back to placeholder")
        return None
