"""Minimized, consent-gated, errors-only technical telemetry store.

Rows contain only allowlisted enums, coarse buckets, an application version,
and a coarse UTC day. There is no message/exception text, image, location,
account/install/session identifier, request body, raw IP, or IP hash. Connection
addresses are used only by the HTTP layer's in-memory abuse limiter.
"""

from __future__ import annotations

import contextlib
import json
import re
import sqlite3
import threading
from dataclasses import dataclass
from datetime import UTC, date, datetime, timedelta
from pathlib import Path

try:
    from . import sqlite_store
    from .config import get_str
except ImportError:
    import sqlite_store
    from config import get_str


SCHEMA_VERSION = "2"
ALLOWED_STAGES = frozenset(
    {
        "image_prepare",
        "analyze",
        "aqua_inference",
        "crash",
        "community",
        "authentication",
        "startup",
    }
)
ALLOWED_KINDS = frozenset(
    {
        "decode_failed",
        "out_of_memory",
        "internal_error",
        "timeout",
        "no_network",
        "rate_limited",
        "server_starting",
        "unsupported_image",
        "uncaught_exception",
        "http_error",
        "model_unavailable",
        "invalid_envelope",
        "quota_denied",
    }
)
ALLOWED_FAMILIES = frozenset({"aqua", "gamma", "frontier", "unknown"})
ALLOWED_BREADCRUMBS = frozenset(
    {
        "scanner_opened",
        "analyze_started_aqua",
        "analyze_started_gamma",
        "analyze_started_frontier",
        "retry_started",
        "result_opened",
        "community_opened",
    }
)
HTTP_STATUS_BUCKETS = ("1xx", "2xx", "3xx", "4xx", "5xx")
# Ascending, the order ``android_api_bucket`` produces them in.
ANDROID_API_BUCKETS = (
    "below-21",
    "21-25",
    "26-28",
    "29-30",
    "31-32",
    "33-34",
    "35-plus",
)
_APP_VERSION = re.compile(r"[0-9A-Za-z][0-9A-Za-z._+-]{0,31}\Z")

_MODULE_DIR = Path(__file__).resolve().parent
TELEMETRY_DB_PATH = Path(
    get_str("TELEMETRY_DB_PATH", str(_MODULE_DIR / "telemetry.db"))
)

_EXPECTED_COLUMNS = (
    "id",
    "created_day",
    "stage",
    "kind",
    "fatal",
    "http_status_bucket",
    "family",
    "app_version",
    "android_api_bucket",
    "breadcrumbs_json",
)

_SCHEMA = """
CREATE TABLE IF NOT EXISTS error_reports (
    id                    INTEGER PRIMARY KEY AUTOINCREMENT,
    created_day           TEXT NOT NULL,
    stage                 TEXT NOT NULL,
    kind                  TEXT NOT NULL,
    fatal                 INTEGER NOT NULL CHECK(fatal IN (0, 1)),
    http_status_bucket    TEXT,
    family                TEXT,
    app_version           TEXT,
    android_api_bucket    TEXT,
    breadcrumbs_json      TEXT NOT NULL DEFAULT '[]'
);
CREATE INDEX IF NOT EXISTS ix_telemetry_created_day
    ON error_reports(created_day);
CREATE INDEX IF NOT EXISTS ix_telemetry_dimensions
    ON error_reports(stage, kind, family);
"""

_write_lock = threading.RLock()
_init_lock = threading.Lock()
_initialised = False


class TelemetrySchemaError(RuntimeError):
    """The database contains a legacy identifier/free-text schema."""


class TelemetryValueError(ValueError):
    pass


def _connect(
    *, read_only: bool = False
) -> contextlib.AbstractContextManager[sqlite3.Connection]:
    """A short-lived connection (see ``sqlite_store.connect``); read-only ones
    are also ``query_only``."""
    return sqlite_store.connect(
        TELEMETRY_DB_PATH,
        read_only=read_only,
        query_only=read_only,
        row_factory=sqlite3.Row,
    )


def init_db() -> None:
    global _initialised
    with _init_lock:
        if _initialised:
            return
        TELEMETRY_DB_PATH.parent.mkdir(parents=True, exist_ok=True)
        if TELEMETRY_DB_PATH.exists():
            with _connect(read_only=True) as connection:
                existing = connection.execute(
                    "SELECT 1 FROM sqlite_master WHERE type = 'table' "
                    "AND name = 'error_reports'"
                ).fetchone()
                if existing is not None:
                    columns = tuple(
                        str(row["name"])
                        for row in connection.execute(
                            "PRAGMA table_info(error_reports)"
                        )
                    )
                    if columns != _EXPECTED_COLUMNS:
                        raise TelemetrySchemaError(
                            "legacy telemetry requires an explicit privacy audit"
                        )
        with _write_lock, _connect() as connection:
            connection.executescript(_SCHEMA)
        _initialised = True


def _day(value: datetime | None = None) -> str:
    return (value or datetime.now(UTC)).astimezone(UTC).date().isoformat()


def http_status_bucket(value: int | None) -> str | None:
    if value is None:
        return None
    status = int(value)
    if not 100 <= status <= 599:
        raise TelemetryValueError("invalid HTTP status")
    return f"{status // 100}xx"


def android_api_bucket(value: int | None) -> str | None:
    if value is None:
        return None
    api = int(value)
    if not 1 <= api <= 100:
        raise TelemetryValueError("invalid Android API")
    if api < 21:
        return "below-21"
    if api <= 25:
        return "21-25"
    if api <= 28:
        return "26-28"
    if api <= 30:
        return "29-30"
    if api <= 32:
        return "31-32"
    if api <= 34:
        return "33-34"
    return "35-plus"


def _validate(
    *,
    stage: str,
    kind: str,
    family: str | None,
    app_version: str | None,
    breadcrumbs: list[str] | None,
) -> tuple[str | None, str | None, list[str]]:
    if stage not in ALLOWED_STAGES:
        raise TelemetryValueError("stage is not allowlisted")
    if kind not in ALLOWED_KINDS:
        raise TelemetryValueError("kind is not allowlisted")
    family_value = family or None
    if family_value is not None and family_value not in ALLOWED_FAMILIES:
        raise TelemetryValueError("family is not allowlisted")
    version = app_version or None
    if version is not None and _APP_VERSION.fullmatch(version) is None:
        raise TelemetryValueError("app version is invalid")
    trail = list(breadcrumbs or [])
    if len(trail) > 20 or any(item not in ALLOWED_BREADCRUMBS for item in trail):
        raise TelemetryValueError("breadcrumb is not allowlisted")
    return family_value, version, trail


def record_error(
    *,
    stage: str,
    kind: str,
    fatal: bool = False,
    http_status_bucket: str | None = None,
    family: str | None = None,
    app_version: str | None = None,
    android_api_bucket: str | None = None,
    breadcrumbs: list[str] | None = None,
    created_day: str | None = None,
) -> int:
    """Append one minimized report; validation failures never enter SQLite."""
    init_db()
    family_value, version, trail = _validate(
        stage=stage,
        kind=kind,
        family=family,
        app_version=app_version,
        breadcrumbs=breadcrumbs,
    )
    if http_status_bucket is not None and http_status_bucket not in HTTP_STATUS_BUCKETS:
        raise TelemetryValueError("HTTP status bucket is invalid")
    if android_api_bucket is not None and android_api_bucket not in ANDROID_API_BUCKETS:
        raise TelemetryValueError("Android API bucket is invalid")
    day = created_day or _day()
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", day) is None:
        raise TelemetryValueError("created day is invalid")
    with _write_lock, _connect() as connection:
        cursor = connection.execute(
            "INSERT INTO error_reports (created_day, stage, kind, fatal, "
            "http_status_bucket, family, app_version, android_api_bucket, "
            "breadcrumbs_json) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (
                day,
                stage,
                kind,
                int(bool(fatal)),
                http_status_bucket,
                family_value,
                version,
                android_api_bucket,
                json.dumps(trail, separators=(",", ":")),
            ),
        )
    return int(cursor.lastrowid or 0)


def error_counts(*, days: int = 7) -> list[dict]:
    init_db()
    cutoff = (datetime.now(UTC).date() - timedelta(days=max(0, int(days)))).isoformat()
    with _connect(read_only=True) as connection:
        rows = connection.execute(
            "SELECT stage, kind, fatal, family, http_status_bucket, "
            "android_api_bucket, COUNT(*) AS n FROM error_reports "
            "WHERE created_day >= ? GROUP BY stage, kind, fatal, family, "
            "http_status_bucket, android_api_bucket ORDER BY n DESC",
            (cutoff,),
        ).fetchall()
    return [dict(row) for row in rows]


def prune_older_than(days: int, *, now: datetime | None = None) -> int:
    init_db()
    reference = (now or datetime.now(UTC)).astimezone(UTC).date()
    cutoff = (reference - timedelta(days=max(1, int(days)))).isoformat()
    with _write_lock, _connect() as connection:
        cursor = connection.execute(
            "DELETE FROM error_reports WHERE created_day < ?", (cutoff,)
        )
    return int(cursor.rowcount or 0)


# ── Read-only reports for the staff operations panel ─────────────────
#
# Every query below opens a read-only, query_only connection and returns only
# the de-identified columns already stored: enums, buckets, an app version and
# a UTC day. Filters are checked against the same allowlists the writer uses.

REPORT_MAX_DAYS = 30
_GROUP_LIMIT = 200


class TelemetryFilterError(TelemetryValueError):
    """A report filter outside its allowlist; ``field`` names the filter."""

    def __init__(self, field: str) -> None:
        super().__init__(f"{field} is not a valid filter")
        self.field = field


@dataclass(frozen=True, slots=True)
class ReportFilter:
    """Validated filters for the report queries (build with ``report_filter``)."""

    days: int
    stage: str | None = None
    kind: str | None = None
    family: str | None = None
    app_version: str | None = None
    android_api_bucket: str | None = None
    fatal: bool | None = None

    def first_day(self, today: date) -> date:
        return today - timedelta(days=self.days - 1)

    def where(self, today: date) -> tuple[str, list]:
        clauses = ["created_day >= ?", "created_day <= ?"]
        params: list = [self.first_day(today).isoformat(), today.isoformat()]
        for column in ("stage", "kind", "family", "app_version", "android_api_bucket"):
            value = getattr(self, column)
            if value is not None:
                clauses.append(f"{column} = ?")
                params.append(value)
        if self.fatal is not None:
            clauses.append("fatal = ?")
            params.append(int(self.fatal))
        return " AND ".join(clauses), params


def report_filter(
    *,
    days: int = 7,
    stage: str | None = None,
    kind: str | None = None,
    family: str | None = None,
    app_version: str | None = None,
    android_api_bucket: str | None = None,
    fatal: bool | None = None,
) -> ReportFilter:
    """Check every filter against its allowlist; raise ``TelemetryFilterError``."""
    if isinstance(days, bool) or not isinstance(days, int) or not 1 <= days <= REPORT_MAX_DAYS:
        raise TelemetryFilterError("days")
    if stage is not None and stage not in ALLOWED_STAGES:
        raise TelemetryFilterError("stage")
    if kind is not None and kind not in ALLOWED_KINDS:
        raise TelemetryFilterError("kind")
    if family is not None and family not in ALLOWED_FAMILIES:
        raise TelemetryFilterError("family")
    if app_version is not None and _APP_VERSION.fullmatch(app_version) is None:
        raise TelemetryFilterError("app_version")
    if android_api_bucket is not None and android_api_bucket not in ANDROID_API_BUCKETS:
        raise TelemetryFilterError("android_api_bucket")
    return ReportFilter(
        days=days,
        stage=stage,
        kind=kind,
        family=family,
        app_version=app_version,
        android_api_bucket=android_api_bucket,
        fatal=fatal,
    )


def _today(today: date | None) -> date:
    return today or datetime.now(UTC).date()


def error_summary(filters: ReportFilter, *, today: date | None = None) -> dict:
    """Totals, a zero-filled per-day series (oldest first) and breakdowns."""
    init_db()
    day = _today(today)
    where, params = filters.where(day)
    with _connect(read_only=True) as connection:
        totals = connection.execute(
            f"SELECT COUNT(*) AS total, COALESCE(SUM(fatal), 0) AS fatal "
            f"FROM error_reports WHERE {where}",
            params,
        ).fetchone()
        per_day = {
            str(row["created_day"]): (int(row["total"]), int(row["fatal"]))
            for row in connection.execute(
                f"SELECT created_day, COUNT(*) AS total, SUM(fatal) AS fatal "
                f"FROM error_reports WHERE {where} GROUP BY created_day",
                params,
            )
        }

        def breakdown(columns: tuple[str, ...]) -> list[dict]:
            names = ", ".join(columns)
            rows = connection.execute(
                f"SELECT {names}, COUNT(*) AS n FROM error_reports WHERE {where} "
                f"GROUP BY {names} ORDER BY n DESC, {names}",
                params,
            ).fetchall()
            return [{**{c: row[c] for c in columns}, "n": int(row["n"])} for row in rows]

        by_version = breakdown(("app_version",))
        by_stage_kind = breakdown(("stage", "kind"))
        by_api = breakdown(("android_api_bucket",))
        by_family = breakdown(("family",))
    start = filters.first_day(day)
    by_day = []
    for offset in range(filters.days):
        key = (start + timedelta(days=offset)).isoformat()
        total, fatal = per_day.get(key, (0, 0))
        by_day.append({"day": key, "total": total, "fatal": fatal})
    return {
        "days": filters.days,
        "total": int(totals["total"]),
        "fatal": int(totals["fatal"]),
        "by_day": by_day,
        "by_version": by_version,
        "by_stage_kind": by_stage_kind,
        "by_api": by_api,
        "by_family": by_family,
    }


def error_groups(filters: ReportFilter, *, today: date | None = None) -> list[dict]:
    """Identical reports grouped, largest first, at most 200 groups."""
    init_db()
    where, params = filters.where(_today(today))
    columns = (
        "stage, kind, family, app_version, android_api_bucket, fatal, http_status_bucket"
    )
    with _connect(read_only=True) as connection:
        rows = connection.execute(
            f"SELECT {columns}, COUNT(*) AS n, MIN(created_day) AS first_day, "
            f"MAX(created_day) AS last_day FROM error_reports WHERE {where} "
            f"GROUP BY {columns} ORDER BY n DESC, last_day DESC, {columns} LIMIT ?",
            [*params, _GROUP_LIMIT],
        ).fetchall()
    return [
        {
            "stage": row["stage"],
            "kind": row["kind"],
            "family": row["family"],
            "app_version": row["app_version"],
            "android_api_bucket": row["android_api_bucket"],
            "fatal": bool(row["fatal"]),
            "http_status_bucket": row["http_status_bucket"],
            "n": int(row["n"]),
            "first_day": row["first_day"],
            "last_day": row["last_day"],
        }
        for row in rows
    ]


def _breadcrumbs(raw: object) -> list[str]:
    try:
        values = json.loads(str(raw))
    except ValueError:
        return []
    if not isinstance(values, list):
        return []
    return [item for item in values if isinstance(item, str) and item in ALLOWED_BREADCRUMBS]


def error_reports(
    filters: ReportFilter,
    *,
    limit: int = 50,
    before_id: int | None = None,
    today: date | None = None,
) -> dict:
    """Single reports, newest first, paged by ``before_id``."""
    init_db()
    where, params = filters.where(_today(today))
    if before_id is not None:
        where += " AND id < ?"
        params.append(int(before_id))
    page = max(1, min(int(limit), 200))
    with _connect(read_only=True) as connection:
        rows = connection.execute(
            f"SELECT id, created_day, stage, kind, fatal, http_status_bucket, family, "
            f"app_version, android_api_bucket, breadcrumbs_json FROM error_reports "
            f"WHERE {where} ORDER BY id DESC LIMIT ?",
            [*params, page + 1],
        ).fetchall()
    items = [
        {
            "id": int(row["id"]),
            "created_day": row["created_day"],
            "stage": row["stage"],
            "kind": row["kind"],
            "fatal": bool(row["fatal"]),
            "http_status_bucket": row["http_status_bucket"],
            "family": row["family"],
            "app_version": row["app_version"],
            "android_api_bucket": row["android_api_bucket"],
            "breadcrumbs": _breadcrumbs(row["breadcrumbs_json"]),
        }
        for row in rows[:page]
    ]
    next_before_id = items[-1]["id"] if len(rows) > page else None
    return {"items": items, "next_before_id": next_before_id}


def seen_app_versions(*, days: int, today: date | None = None) -> list[str]:
    """Distinct app versions reported in the window, most recently seen first."""
    filters = report_filter(days=days)
    init_db()
    where, params = filters.where(_today(today))
    with _connect(read_only=True) as connection:
        rows = connection.execute(
            f"SELECT app_version FROM error_reports WHERE {where} "
            f"AND app_version IS NOT NULL GROUP BY app_version "
            f"ORDER BY MAX(id) DESC LIMIT 200",
            params,
        ).fetchall()
    return [str(row["app_version"]) for row in rows]


def schema_sql() -> str:
    return _SCHEMA


__all__ = [
    "ALLOWED_BREADCRUMBS",
    "ALLOWED_FAMILIES",
    "ALLOWED_KINDS",
    "ALLOWED_STAGES",
    "ANDROID_API_BUCKETS",
    "HTTP_STATUS_BUCKETS",
    "REPORT_MAX_DAYS",
    "SCHEMA_VERSION",
    "TELEMETRY_DB_PATH",
    "ReportFilter",
    "TelemetryFilterError",
    "TelemetrySchemaError",
    "TelemetryValueError",
    "android_api_bucket",
    "error_counts",
    "error_groups",
    "error_reports",
    "error_summary",
    "http_status_bucket",
    "init_db",
    "prune_older_than",
    "record_error",
    "report_filter",
    "schema_sql",
    "seen_app_versions",
]
