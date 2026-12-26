"""Nightly account and community snapshots for the usage totals.

Called by the daily prune loop. Each source is set (not added) per UTC day,
so a second pass over the same day changes nothing:

- **accounts**: active accounts in the last 1/7/30 days (the figure the
  account service reports now, stored on today), signups and deletions per
  day, all from the account service's internal ops summary (counts only);
- **community**: per-day counts read from the forum tables (posts, answers,
  likes, reactions, reports, follows, scans shared to the community map,
  moderator actions and the number of distinct authors). Only counts leave the query: no actor id, token,
  nickname, title or body is selected into the store.

Yesterday (the last completed day) and today are refreshed on every pass. An
older day within ``BACKFILL_DAYS`` is filled once, when it has no
``snapshot_done`` marker (the server was down that night), and then left
alone: later deletions in the source tables must not shrink history.

Every source fails soft: a missing account service or an unreadable community
database skips that source and never fails the prune pass.
"""

from __future__ import annotations

import logging
import sqlite3
import time
from collections.abc import Iterable
from datetime import UTC, date, datetime, timedelta

try:
    from . import account_ops, community, sqlite_store, usage_metrics
except ImportError:
    import account_ops
    import community
    import sqlite_store
    import usage_metrics

logger = logging.getLogger("plantdiseases")

BACKFILL_DAYS = 30
MARKER = "snapshot_done"
ACCOUNT_METRICS = ("accounts_active", "accounts_signup", "accounts_deleted")
COMMUNITY_METRICS = (
    "community_posts",
    "community_answers",
    "community_likes",
    "community_reactions",
    "community_reports",
    "community_follows",
    "community_active_authors",
    "community_mod_action",
    "community_shared_scans",
)


def _days_to_write(source: str, today: date) -> list[date]:
    """Today, yesterday, and older days in the window never snapshotted."""
    window = [today - timedelta(days=offset) for offset in range(BACKFILL_DAYS)]
    done = usage_metrics.days_with(
        MARKER, source, window[-1].isoformat(), today.isoformat()
    )
    return [
        day for index, day in enumerate(window)
        if index < 2 or day.isoformat() not in done
    ]


def snapshot_accounts(today: date) -> bool:
    client = account_ops.ops_summary_client
    if client is None:
        return False
    try:
        summary = client.summary()
    except account_ops.OpsSummaryUnavailable:
        return False
    active = summary.get("active_accounts")
    signups = summary.get("signups_by_day")
    deletions = summary.get("deletions_by_day")
    if active is None or signups is None or deletions is None:
        return False  # an account service that predates these counts
    per_day: dict[str, list[tuple]] = {}
    for metric, items in (("accounts_signup", signups), ("accounts_deleted", deletions)):
        for item in items:
            if item["n"] > 0:
                per_day.setdefault(item["day"], []).append((metric, item["n"]))
    known_days = {item["day"] for item in signups} | {item["day"] for item in deletions}
    for day in _days_to_write("accounts", today):
        key = day.isoformat()
        if key not in known_days:
            continue
        if day == today:
            rows = [
                *per_day.get(key, []),
                *(
                    ("accounts_active", window, active[name])
                    for name, window in (("d1", "1"), ("d7", "7"), ("d30", "30"))
                    if active[name] > 0
                ),
            ]
            _replace(day, "accounts", ACCOUNT_METRICS, rows)
        else:
            # A past day keeps the active figure taken on that day.
            _replace(day, "accounts", ("accounts_signup", "accounts_deleted"),
                     per_day.get(key, []))
    return True


def _replace(day: date, source: str, metrics: Iterable[str], rows: list[tuple]) -> None:
    key = day.isoformat()
    usage_metrics.replace_day(key, metrics, rows)
    if source not in usage_metrics.days_with(MARKER, source, key, key):
        usage_metrics.add([(MARKER, source, 1)], day=key)
        usage_metrics.flush()


def _bounds(day: date) -> tuple[int, int]:
    start = int(datetime.combine(day, datetime.min.time(), tzinfo=UTC).timestamp())
    return start, start + 86_400


def community_day_rows(connection: sqlite3.Connection, day: date) -> list[tuple]:
    """The community totals of one UTC day, as usage increments. Counts only."""
    start, end = _bounds(day)
    span = (start, end)
    rows: list[tuple] = []
    for space, kind, n in connection.execute(
        "SELECT space, kind, COUNT(*) FROM forum_posts "
        "WHERE created_at >= ? AND created_at < ? GROUP BY space, kind",
        span,
    ):
        rows.append(("community_posts", str(space), str(kind), int(n)))
    for space, n in connection.execute(
        "SELECT COALESCE(p.space, ''), COUNT(*) FROM forum_answers a "
        "LEFT JOIN forum_posts p ON p.id = a.post_id "
        "WHERE a.is_ai = 0 AND a.created_at >= ? AND a.created_at < ? "
        "GROUP BY COALESCE(p.space, '')",
        span,
    ):
        rows.append(("community_answers", str(space), int(n)))
    for metric, table in (
        ("community_likes", "forum_post_likes"),
        ("community_reactions", "forum_answer_reactions"),
        ("community_reports", "forum_reports"),
        ("community_follows", "forum_space_follows"),
    ):
        n = connection.execute(
            f"SELECT COUNT(*) FROM {table} WHERE created_at >= ? AND created_at < ?", span
        ).fetchone()[0]
        if n:
            rows.append((metric, int(n)))
    authors = connection.execute(
        "SELECT COUNT(*) FROM ("
        "SELECT author_actor_id FROM forum_posts "
        "WHERE created_at >= ? AND created_at < ? "
        "UNION SELECT author_actor_id FROM forum_answers "
        "WHERE is_ai = 0 AND author_actor_id IS NOT NULL "
        "AND created_at >= ? AND created_at < ?)",
        (*span, *span),
    ).fetchone()[0]
    if authors:
        rows.append(("community_active_authors", int(authors)))
    has_scans = connection.execute(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'community_scans'"
    ).fetchone()
    if has_scans is not None:
        shared = connection.execute(
            "SELECT COUNT(*) FROM community_scans WHERE created_at >= ? AND created_at < ?",
            span,
        ).fetchone()[0]
        if shared:
            rows.append(("community_shared_scans", int(shared)))
    has_actions = connection.execute(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'forum_mod_actions'"
    ).fetchone()
    if has_actions is not None:
        for action, n in connection.execute(
            "SELECT action, COUNT(*) FROM forum_mod_actions "
            "WHERE created_at >= ? AND created_at < ? GROUP BY action",
            span,
        ):
            rows.append(("community_mod_action", usage_metrics.token(action), int(n)))
    return rows


def snapshot_community(today: date) -> bool:
    path = community.COMMUNITY_DB_PATH
    if not path.is_file():
        return False
    try:
        with sqlite_store.connect(path, read_only=True, query_only=True) as connection:
            has_forum = connection.execute(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'forum_posts'"
            ).fetchone()
            if has_forum is None:
                return False
            per_day = {
                day: community_day_rows(connection, day)
                for day in _days_to_write("community", today)
            }
    except sqlite3.Error:
        return False
    for day, rows in per_day.items():
        _replace(day, "community", COMMUNITY_METRICS, rows)
    return True


def run(*, now: float | None = None) -> dict[str, bool]:
    """One snapshot pass. Blocking (network + SQLite); never raises."""
    today = datetime.fromtimestamp(now if now is not None else time.time(), tz=UTC).date()
    result = {"accounts": False, "community": False}
    for name, step in (("accounts", snapshot_accounts), ("community", snapshot_community)):
        try:
            result[name] = step(today)
        except Exception:  # noqa: BLE001 - a snapshot never fails the prune pass
            logger.warning("Usage snapshot failed for %s", name)
    return result


__all__ = [
    "ACCOUNT_METRICS",
    "BACKFILL_DAYS",
    "COMMUNITY_METRICS",
    "community_day_rows",
    "run",
    "snapshot_accounts",
    "snapshot_community",
]
