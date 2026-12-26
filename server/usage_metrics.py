"""Anonymous usage totals: one row per UTC day, metric and dimension values.

The store holds daily totals only:
there is no row per request, device, account or IP, and no identifier of any
kind. A key is a short enum, bucket, app version, class name, country code or
region name. No IP address, IP hash, account, actor or installation id and no
free text is ever written; a key that parses as an IP address is refused.

Schema (the only table)::

    daily_counts(day TEXT 'YYYY-MM-DD', metric TEXT, k1 TEXT, k2 TEXT, k3 TEXT,
                 n INTEGER, PRIMARY KEY (day, metric, k1, k2, k3))

An unused key is the empty string. Rows older than
``USAGE_METRICS_RETENTION_DAYS`` are dropped by the daily prune loop.

Metrics and their keys (k1, k2, k3):

An ``app_version`` key is always ``<versionName>+<versionCode>`` (``1.9+19``)
or ``unknown``: from the report body for the daily report, from the
``X-App-Version`` header for scans and identifications. ``country`` is an ISO
code or ``unknown``; ``region`` a first-level subdivision name or empty.

Daily report (``POST /api/usage/daily``), counted on the day it arrives:

- ``active``: app_version, signed_in (``1``/``0``), android_api_bucket
- ``active_geo``: country, region
- ``active_locale``: locale (``en``/``ru``/``other``)
- ``active_week``: app_version, signed_in (first report of the ISO week)
- ``active_month``: app_version, signed_in (first report of the month)
- ``freq7``: active days in the last 7 (``1``..``7``)
- ``freq28``: active days in the last 28 (``1``..``28``)
- ``opens_prev_day``: bucket (``1``, ``2-3``, ``4-6``, ``7-10``, ``11+``)
- ``install``: app_version, country, region
- ``aqua_scan``: outcome (``diagnosed``/``abstained``/``other``), class,
  app_version; counted on the day the on-device scans were made

Server scans (``/api/analyze``):

- ``scan``: outcome, family, caller
- ``scan_class``: class, family, confidence bucket (diagnosed scans)
- ``scan_geo``: country, region, outcome
- ``scan_class_geo``: country, class (diagnosed scans)
- ``scan_species``: species (scientific name from PlantNet), class
- ``scan_misc``: dimension name, value. Dimensions: ``abstention_reason``,
  ``requested_family``, ``fallback_reason``, ``cache_hit`` (``1``/``0``),
  ``latency``, ``species_resolved`` (``yes``/``no``), ``app_version``,
  ``locale``, ``conformal_size`` (``1``/``2``/``3+``), ``severity``

Identification (``/api/identify``):

- ``identify``: outcome, organ, caller
- ``identify_misc``: dimension name (``app_version``, ``country``), value

LLM completions (``ai_services.record_prompt_cache``, read by the staff
panel's "Prompt cache" check):

- ``llm_cache``: feature (``doctor``/``species``/``care_plan``/``moderation``/
  ``other``), field (``requests``, ``eligible`` (prompt long enough to cache),
  ``hits``, ``input_tokens``, ``cached_tokens``); counts only

Nightly snapshots (set, not added; see ``usage_snapshot``):

- ``accounts_active``: window (``1``, ``7``, ``30``)
- ``accounts_signup``, ``accounts_deleted``: no keys
- ``community_posts``: space, kind
- ``community_answers``: space
- ``community_likes``, ``community_reactions``, ``community_reports``,
  ``community_follows``, ``community_active_authors``: no keys
- ``community_mod_action``: action
- ``community_shared_scans``: no keys (scans shared to the community map)
- ``snapshot_done``: source (``accounts``/``community``), a marker that the
  day was snapshotted

Writes on the request path go through :func:`add`, which only updates an
in-memory buffer; :func:`flush` writes the buffer in one transaction, off the
event loop (:func:`schedule_flush`). Readers flush first.
"""

from __future__ import annotations

import asyncio
import contextlib
import ipaddress
import logging
import re
import sqlite3
import threading
from collections import Counter
from collections.abc import Iterable
from datetime import UTC, date, datetime, timedelta
from pathlib import Path

try:
    from . import sqlite_store
    from .config import get_str
except ImportError:
    import sqlite_store
    from config import get_str

logger = logging.getLogger("plantdiseases")

_MODULE_DIR = Path(__file__).resolve().parent
USAGE_METRICS_DB_PATH = Path(
    get_str("USAGE_METRICS_DB_PATH", str(_MODULE_DIR / "usage_metrics.db"))
)

MAX_DAYS = 465
KEY_MAX_LENGTH = 64
_MAX_PENDING = 50_000
_METRIC = re.compile(r"[a-z][a-z0-9_]{0,39}\Z")
_DAY = re.compile(r"\d{4}-\d{2}-\d{2}\Z")
_EXPECTED_COLUMNS = ("day", "metric", "k1", "k2", "k3", "n")

_SCHEMA = """
CREATE TABLE IF NOT EXISTS daily_counts (
    day    TEXT    NOT NULL,
    metric TEXT    NOT NULL,
    k1     TEXT    NOT NULL DEFAULT '',
    k2     TEXT    NOT NULL DEFAULT '',
    k3     TEXT    NOT NULL DEFAULT '',
    n      INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (day, metric, k1, k2, k3)
);
"""

# (metric, k1, k2, k3, n); trailing keys may be left out.
Increment = tuple
# (day, metric, k1, k2, k3, n)
Row = tuple[str, str, str, str, str, int]

_write_lock = threading.RLock()
_initialised_for: str | None = None
_pending_lock = threading.Lock()
_pending: Counter[tuple[str, str, str, str, str]] = Counter()
_flush_scheduled = False


class UsageSchemaError(RuntimeError):
    """The database file holds a table that is not the documented schema."""


def _connect(
    *, read_only: bool = False
) -> contextlib.AbstractContextManager[sqlite3.Connection]:
    return sqlite_store.connect(
        USAGE_METRICS_DB_PATH,
        read_only=read_only,
        query_only=read_only,
        busy_timeout_ms=5000,
    )


def init_db() -> None:
    """Create the table. Keyed by path, so a test that redirects it is seen.

    Guarded by the write lock alone: flush() calls this while holding it, so a
    second lock here could be taken in the opposite order and deadlock.
    """
    global _initialised_for
    key = str(USAGE_METRICS_DB_PATH)
    if _initialised_for == key:
        return
    with _write_lock:
        if _initialised_for == key:
            return
        USAGE_METRICS_DB_PATH.parent.mkdir(parents=True, exist_ok=True)
        with _connect() as connection:
            connection.executescript(_SCHEMA)
            columns = tuple(
                str(row[1]) for row in connection.execute("PRAGMA table_info(daily_counts)")
            )
            if columns != _EXPECTED_COLUMNS:
                raise UsageSchemaError("usage metrics schema is not the documented one")
        _initialised_for = key


def today() -> str:
    return datetime.now(UTC).date().isoformat()


def clean_key(value: object) -> str:
    """A storable key: short, printable, and never an IP address."""
    text = "".join(ch for ch in str(value if value is not None else "") if ch.isprintable())
    text = text.strip()[:KEY_MAX_LENGTH]
    if text:
        try:
            ipaddress.ip_address(text)
        except ValueError:
            return text
        return "invalid"
    return text


def _normalise(day: str, item: Increment) -> tuple[tuple[str, str, str, str, str], int] | None:
    if len(item) < 2 or len(item) > 5:
        return None
    metric = item[0]
    amount = item[-1]
    if not isinstance(metric, str) or _METRIC.fullmatch(metric) is None:
        return None
    if isinstance(amount, bool) or not isinstance(amount, int) or amount <= 0:
        return None
    keys = [clean_key(key) for key in item[1:-1]]
    keys += [""] * (3 - len(keys))
    return (day, metric, keys[0], keys[1], keys[2]), amount


def add(increments: Iterable[Increment], *, day: str | None = None) -> None:
    """Buffer ``n = n + value`` for each item. Memory only; never raises."""
    try:
        chosen = day or today()
        if _DAY.fullmatch(chosen) is None:
            return
        prepared = [
            entry for entry in (_normalise(chosen, item) for item in increments)
            if entry is not None
        ]
        with _pending_lock:
            if len(_pending) > _MAX_PENDING:
                return
            for key, amount in prepared:
                _pending[key] += amount
    except Exception:  # noqa: BLE001 - counting never breaks a request
        logger.warning("Usage metrics buffer update failed")


def flush() -> int:
    """Write the buffered increments in one transaction. Blocking; never raises."""
    global _flush_scheduled
    # The write lock is taken before the buffer is: a reader's flush then
    # waits for a flush already in progress, so it never reads the database
    # while a batch it no longer sees in the buffer is still being written.
    with _write_lock:
        with _pending_lock:
            _flush_scheduled = False
            if not _pending:
                return 0
            batch = list(_pending.items())
            _pending.clear()
        try:
            init_db()
            with _connect() as connection:
                connection.execute("BEGIN IMMEDIATE")
                connection.executemany(
                    "INSERT INTO daily_counts (day, metric, k1, k2, k3, n) "
                    "VALUES (?, ?, ?, ?, ?, ?) "
                    "ON CONFLICT(day, metric, k1, k2, k3) DO UPDATE SET n = n + excluded.n",
                    [(*key, amount) for key, amount in batch],
                )
        except Exception:  # noqa: BLE001 - fixed message; the batch is dropped
            logger.warning("Usage metrics write failed")
            return 0
        return len(batch)


def schedule_flush() -> None:
    """Flush on the default thread pool, at most one flush queued at a time.

    Outside an event loop (a worker thread, a test) it flushes inline.
    """
    global _flush_scheduled
    try:
        with _pending_lock:
            if _flush_scheduled or not _pending:
                return
            _flush_scheduled = True
        try:
            loop = asyncio.get_running_loop()
        except RuntimeError:
            flush()
            return
        loop.run_in_executor(None, flush)
    except Exception:  # noqa: BLE001 - counting never breaks a request
        with _pending_lock:
            _flush_scheduled = False
        logger.warning("Usage metrics flush could not be scheduled")


def discard_pending() -> None:
    """Drop the buffer (tests)."""
    global _flush_scheduled
    with _pending_lock:
        _pending.clear()
        _flush_scheduled = False


def replace_day(day: str, metrics: Iterable[str], rows: Iterable[Increment]) -> None:
    """Set the day's totals for ``metrics`` to exactly ``rows`` (a snapshot).

    Idempotent: every existing row of those metrics on that day is replaced.
    """
    if _DAY.fullmatch(day) is None:
        raise ValueError("invalid day")
    names = sorted(set(metrics))
    if any(_METRIC.fullmatch(name) is None for name in names):
        raise ValueError("invalid metric")
    totals: Counter[tuple[str, str, str, str, str]] = Counter()
    for item in rows:
        entry = _normalise(day, item)
        if entry is not None and entry[0][1] in names:
            totals[entry[0]] += entry[1]
    init_db()
    with _write_lock, _connect() as connection:
        connection.execute("BEGIN IMMEDIATE")
        connection.executemany(
            "DELETE FROM daily_counts WHERE day = ? AND metric = ?",
            [(day, name) for name in names],
        )
        connection.executemany(
            "INSERT INTO daily_counts (day, metric, k1, k2, k3, n) VALUES (?, ?, ?, ?, ?, ?)",
            [(*key, amount) for key, amount in totals.items()],
        )


def rows(
    metrics: Iterable[str], first_day: str, last_day: str, *, flush_first: bool = True
) -> list[Row]:
    """Every stored row of ``metrics`` between the two days, inclusive."""
    names = sorted(set(metrics))
    if not names:
        return []
    if flush_first:
        flush()
    init_db()
    marks = ", ".join("?" for _ in names)
    with _connect(read_only=True) as connection:
        found = connection.execute(
            f"SELECT day, metric, k1, k2, k3, n FROM daily_counts "
            f"WHERE day >= ? AND day <= ? AND metric IN ({marks}) "
            f"ORDER BY day, metric, k1, k2, k3",
            [first_day, last_day, *names],
        ).fetchall()
    return [
        (str(day), str(metric), str(k1), str(k2), str(k3), int(n))
        for day, metric, k1, k2, k3, n in found
    ]


def days_with(metric: str, k1: str, first_day: str, last_day: str) -> set[str]:
    """Days in the range that hold a row for ``metric`` with this ``k1``."""
    init_db()
    with _connect(read_only=True) as connection:
        found = connection.execute(
            "SELECT DISTINCT day FROM daily_counts "
            "WHERE metric = ? AND k1 = ? AND day >= ? AND day <= ?",
            (metric, k1, first_day, last_day),
        ).fetchall()
    return {str(row[0]) for row in found}


def prune_older_than(days: int, *, now: datetime | None = None) -> int:
    """Drop totals older than ``days`` days; returns the rows removed."""
    init_db()
    reference: date = (now or datetime.now(UTC)).astimezone(UTC).date()
    cutoff = (reference - timedelta(days=max(1, int(days)))).isoformat()
    with _write_lock, _connect() as connection:
        cursor = connection.execute("DELETE FROM daily_counts WHERE day < ?", (cutoff,))
    return int(cursor.rowcount or 0)


# ── dimension helpers ────────────────────────────────────────────────

UNKNOWN = "unknown"
APP_VERSION_HEADER = "x-app-version"
_CLIENT_APP_VERSION = re.compile(r"[0-9A-Za-z][0-9A-Za-z._-]{0,23}\+[0-9]{1,9}\Z")
CONFIDENCE_BUCKETS = ("<50", "50-70", "70-85", "85-95", "95+")
LATENCY_BUCKETS = ("<1s", "1-2s", "2-4s", "4-8s", "8s+")
OPENS_BUCKETS = ("1", "2-3", "4-6", "7-10", "11+")
CONFORMAL_SIZES = ("1", "2", "3+")
LOCALES = ("en", "ru", "other")
_TOKEN = re.compile(r"[a-z0-9][a-z0-9_.+-]{0,39}\Z")


def parse_app_version(value: object) -> str:
    """``X-App-Version`` (``<versionName>+<versionCode>``) or ``unknown``."""
    if isinstance(value, str) and _CLIENT_APP_VERSION.fullmatch(value) is not None:
        return value
    return UNKNOWN


def confidence_bucket(confidence: float) -> str:
    percent = float(confidence) * 100.0
    if percent < 50:
        return "<50"
    if percent < 70:
        return "50-70"
    if percent < 85:
        return "70-85"
    if percent < 95:
        return "85-95"
    return "95+"


def latency_bucket(seconds: float) -> str:
    if seconds < 1:
        return "<1s"
    if seconds < 2:
        return "1-2s"
    if seconds < 4:
        return "2-4s"
    if seconds < 8:
        return "4-8s"
    return "8s+"


def opens_bucket(opens: int) -> str | None:
    """Bucket of app starts on the previous active day; ``None`` for none."""
    if opens <= 0:
        return None
    if opens == 1:
        return "1"
    if opens <= 3:
        return "2-3"
    if opens <= 6:
        return "4-6"
    if opens <= 10:
        return "7-10"
    return "11+"


def conformal_size(size: int) -> str:
    return "3+" if size >= 3 else str(max(1, int(size)))


def locale_bucket(value: object) -> str:
    text = str(value or "").strip().lower()
    if text.startswith("ru"):
        return "ru"
    if text.startswith("en"):
        return "en"
    return "other"


def token(value: object, default: str = UNKNOWN) -> str:
    """A lower-case enum-like value, or ``default`` when it is not one."""
    text = str(value or "").strip().lower()
    return text if _TOKEN.fullmatch(text) is not None else default


def client_version(name: str, build: int) -> str:
    """The ``<versionName>+<versionCode>`` dimension, as ``X-App-Version`` has it."""
    return parse_app_version(f"{name}+{build}")


def daily_report_increments(
    *,
    app_version: str,
    signed_in: bool,
    android_api_bucket: str,
    locale: str,
    first_in_week: bool,
    first_in_month: bool,
    active_days_7: int,
    active_days_28: int,
    opens_prev_day: int,
    install: bool,
    country: str,
    region: str,
) -> list[Increment]:
    """Today's totals for one validated daily report (§2, §5). Counts only."""
    signed = "1" if signed_in else "0"
    rows: list[Increment] = [
        ("active", app_version, signed, android_api_bucket, 1),
        ("active_geo", country, region, 1),
        ("active_locale", locale_bucket(locale), 1),
        ("freq7", str(int(active_days_7)), 1),
        ("freq28", str(int(active_days_28)), 1),
    ]
    if first_in_week:
        rows.append(("active_week", app_version, signed, 1))
    if first_in_month:
        rows.append(("active_month", app_version, signed, 1))
    bucket = opens_bucket(int(opens_prev_day))
    if bucket is not None:
        rows.append(("opens_prev_day", bucket, 1))
    if install:
        rows.append(("install", app_version, country, region, 1))
    return rows


def aqua_day_increments(
    *, app_version: str, scans: int, abstained: int, classes: dict[str, int]
) -> list[Increment]:
    """One reported on-device day as ``aqua_scan`` totals (diagnosed per class,
    abstained, and ``other`` for scans neither covers)."""
    rows: list[Increment] = [
        ("aqua_scan", "diagnosed", name, app_version, int(n))
        for name, n in sorted(classes.items())
        if n > 0
    ]
    if abstained > 0:
        rows.append(("aqua_scan", "abstained", "", app_version, int(abstained)))
    other = int(scans) - int(abstained) - sum(int(n) for n in classes.values())
    if other > 0:
        rows.append(("aqua_scan", "other", "", app_version, other))
    return rows


def schema_sql() -> str:
    return _SCHEMA


__all__ = [
    "APP_VERSION_HEADER",
    "CONFIDENCE_BUCKETS",
    "CONFORMAL_SIZES",
    "KEY_MAX_LENGTH",
    "LATENCY_BUCKETS",
    "LOCALES",
    "MAX_DAYS",
    "OPENS_BUCKETS",
    "UNKNOWN",
    "USAGE_METRICS_DB_PATH",
    "UsageSchemaError",
    "add",
    "aqua_day_increments",
    "clean_key",
    "client_version",
    "confidence_bucket",
    "conformal_size",
    "daily_report_increments",
    "days_with",
    "discard_pending",
    "flush",
    "init_db",
    "latency_bucket",
    "locale_bucket",
    "opens_bucket",
    "parse_app_version",
    "prune_older_than",
    "replace_day",
    "rows",
    "schedule_flush",
    "schema_sql",
    "today",
    "token",
]
