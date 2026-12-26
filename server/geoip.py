"""Offline country and region lookup for the anonymous usage totals.

``GEOIP_DB_PATH`` points to an MMDB file (MaxMind GeoLite2-City),
provisioned out of band and never committed (``tools/fetch_geoip.py``). The
lookup runs in process memory against that local file: no address is sent
anywhere. An address is used for one lookup and dropped; it is never written
to disk, logged or hashed. The small result cache is keyed by network prefix
(/24 for IPv4, /48 for IPv6), never by address.

Unset, missing or unreadable all mean ``("unknown", "")`` for every lookup;
the status page then shows the component disabled or degraded.
"""

from __future__ import annotations

import ipaddress
import logging
import threading
import time
from collections import OrderedDict
from pathlib import Path
from typing import Any

try:
    from .config import get_str
except ImportError:
    from config import get_str

logger = logging.getLogger("plantdiseases")

GEOIP_DB_PATH = get_str("GEOIP_DB_PATH", "").strip()
ATTRIBUTION = (
    "This product includes GeoLite2 data created by MaxMind, "
    "available from https://www.maxmind.com"
)
UNKNOWN = "unknown"
UNKNOWN_PLACE = (UNKNOWN, "")
CACHE_MAX_ENTRIES = 4096
RECHECK_SECONDS = 60.0
_REGION_MAX_LENGTH = 64

_lock = threading.Lock()
_reader: Any = None
_reader_key: tuple[str, int, int] | None = None
_checked_at = 0.0
_cache: OrderedDict[str, tuple[str, str]] = OrderedDict()


def _open_reader(path: str) -> Any:
    import maxminddb

    return maxminddb.open_database(path)


def _file_key(path: str) -> tuple[str, int, int] | None:
    try:
        stat = Path(path).stat()
    except OSError:
        return None
    return path, int(stat.st_mtime_ns), int(stat.st_size)


def _current_reader() -> Any:
    """The open reader, reopened when the file is replaced; ``None`` without one."""
    global _reader, _reader_key, _checked_at
    path = GEOIP_DB_PATH
    if not path:
        return None
    now = time.monotonic()
    with _lock:
        if (
            _reader_key is not None
            and _reader_key[0] == path
            and now - _checked_at < RECHECK_SECONDS
        ):
            return _reader
        _checked_at = now
        key = _file_key(path)
        if key is not None and key == _reader_key:
            return _reader
        previous = _reader
        _reader = None
        _reader_key = (path, -1, -1) if key is None else key
        _cache.clear()
        if previous is not None:
            try:
                previous.close()
            except Exception:  # noqa: BLE001 - closing is best effort
                pass
        if key is None:
            return None
        try:
            _reader = _open_reader(path)
        except Exception:  # noqa: BLE001 - geo degrades to unknown
            logger.warning("GeoIP database could not be opened")
        return _reader


def _prefix(address: ipaddress.IPv4Address | ipaddress.IPv6Address) -> str:
    bits = 24 if address.version == 4 else 48
    return str(ipaddress.ip_network(f"{address}/{bits}", strict=False))


def _place(record: Any) -> tuple[str, str]:
    if not isinstance(record, dict):
        return UNKNOWN_PLACE
    country = record.get("country")
    code = country.get("iso_code") if isinstance(country, dict) else None
    if not (isinstance(code, str) and len(code) == 2 and code.isascii() and code.isalpha()):
        return UNKNOWN_PLACE
    region = ""
    subdivisions = record.get("subdivisions")
    if isinstance(subdivisions, list) and subdivisions and isinstance(subdivisions[0], dict):
        names = subdivisions[0].get("names")
        name = names.get("en") if isinstance(names, dict) else None
        if isinstance(name, str):
            region = "".join(ch for ch in name if ch.isprintable()).strip()[:_REGION_MAX_LENGTH]
    return code.upper(), region


def lookup(client_ip: str | None) -> tuple[str, str]:
    """``(ISO country code, first-level region name)`` or ``("unknown", "")``.

    Never raises and never keeps, logs or returns the address.
    """
    try:
        reader = _current_reader()
        if reader is None or not client_ip:
            return UNKNOWN_PLACE
        try:
            address = ipaddress.ip_address(client_ip)
        except ValueError:
            return UNKNOWN_PLACE
        mapped = getattr(address, "ipv4_mapped", None)
        if mapped is not None:
            address = mapped
        if not address.is_global:
            return UNKNOWN_PLACE
        prefix = _prefix(address)
        with _lock:
            cached = _cache.get(prefix)
            if cached is not None:
                _cache.move_to_end(prefix)
                return cached
        place = _place(reader.get(str(address)))
        with _lock:
            _cache[prefix] = place
            while len(_cache) > CACHE_MAX_ENTRIES:
                _cache.popitem(last=False)
        return place
    except Exception:  # noqa: BLE001 - fixed message, never the address
        logger.warning("GeoIP lookup failed")
        return UNKNOWN_PLACE


def available() -> bool:
    """Whether lookups can currently answer from a database."""
    return _current_reader() is not None


def status() -> dict:
    """``state`` (disabled / degraded / up) and details for the status page."""
    if not GEOIP_DB_PATH:
        return {"state": "disabled", "configured": False}
    reader = _current_reader()
    if reader is None:
        return {"state": "degraded", "configured": True}
    details: dict[str, object] = {"state": "up", "configured": True}
    try:
        metadata = reader.metadata()
        details["database_type"] = str(metadata.database_type)[:64]
        details["build_date"] = time.strftime(
            "%Y-%m-%d", time.gmtime(int(metadata.build_epoch))
        )
    except Exception:  # noqa: BLE001 - metadata is informational
        details["build_date"] = None
    return details


def reset() -> None:
    """Forget the reader and the cache (tests, or after changing the path)."""
    global _reader, _reader_key, _checked_at
    with _lock:
        previous = _reader
        _reader = None
        _reader_key = None
        _checked_at = 0.0
        _cache.clear()
    if previous is not None:
        try:
            previous.close()
        except Exception:  # noqa: BLE001 - closing is best effort
            pass


__all__ = [
    "ATTRIBUTION",
    "GEOIP_DB_PATH",
    "UNKNOWN",
    "UNKNOWN_PLACE",
    "available",
    "lookup",
    "reset",
    "status",
]
