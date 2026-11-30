"""Anonymous usage statistics for the staff admin panel (docs/USAGE_METRICS.md §6).

Every route here is admin-only (``deps.admin_required``: 401 without an
account, 403 ``admin_required`` without the admin role, 503
``roles_unavailable`` when roles cannot be read), takes ``days`` (1..465,
default 30) and answers with ``Cache-Control: no-store``. They only read the
daily totals in ``usage_metrics``: no request row, IP, IP hash, account,
actor or installation id exists there to leak.

Conventions shared by every answer:

- the range is the last ``days`` UTC days, today included; ``by_day`` style
  lists are oldest day first and zero-filled;
- ``active`` figures are sums of daily totals (active device-days), not
  distinct devices; ``wau`` / ``mau`` count the first report of each week /
  month, which is one per device;
- rates are ``0.0`` when nothing was counted;
- small cells: a geo cell (``/admin/geo``) under ``SMALL_CELL`` is returned as
  ``null`` with ``hidden: true`` on its row (a share that would reveal it is
  ``null`` too); a ``/admin/diseases`` ``by_country`` cell under it is left
  out of ``top`` (and a country left with none is left out).

On ``/admin/scans`` ``diagnosed`` and ``abstained`` add server and on-device
(Aqua) scans; ``failed`` is the server outcomes that ended without a verdict
(rejected upload, quota, busy, timeout, error).
"""

from __future__ import annotations

import asyncio
from collections import Counter, defaultdict
from collections.abc import Iterable
from datetime import UTC, date, datetime, timedelta

from fastapi import APIRouter, Depends, Query
from fastapi.responses import JSONResponse

# Collaborators owned by their own modules (tests patch them there).
try:
    from . import geoip, usage_metrics
except ImportError:
    import geoip
    import usage_metrics

_NO_STORE = {"Cache-Control": "no-store"}
SMALL_CELL = 5
MAX_DAYS = usage_metrics.MAX_DAYS
TOP_SPECIES = 20
TOP_CLASSES_PER_COUNTRY = 5
ANALYZE_OUTCOMES = (
    "diagnosed", "abstained", "rejected_upload", "quota", "busy", "timeout", "error",
)
IDENTIFY_OUTCOMES = (
    "identified", "not_a_plant", "no_match", "quota", "not_configured", "error",
)
IDENTIFY_ORGANS = ("leaf", "flower", "fruit", "bark", "habit", "auto")
_FAILED = frozenset(ANALYZE_OUTCOMES) - {"diagnosed", "abstained"}
_UNKNOWN = usage_metrics.UNKNOWN

Row = usage_metrics.Row


# ── helpers ─────────────────────────────────────────────────────────────


def day_range(days: int, *, today: date | None = None) -> list[str]:
    """The last ``days`` UTC days, oldest first, today included."""
    last = today or datetime.now(UTC).date()
    return [(last - timedelta(days=offset)).isoformat() for offset in range(days - 1, -1, -1)]


def _load(metrics: Iterable[str], days: list[str]) -> dict[str, list[Row]]:
    found: dict[str, list[Row]] = defaultdict(list)
    for row in usage_metrics.rows(metrics, days[0], days[-1]):
        found[row[1]].append(row)
    return found


def _ranked(counter: Counter, key: str, *, order: Iterable[str] | None = None) -> list[dict]:
    """``[{key: name, n}]``: in ``order`` (zero-filled) then any other name by count."""
    items: list[dict] = []
    seen: set[str] = set()
    for name in order or ():
        items.append({key: name, "n": int(counter.get(name, 0))})
        seen.add(name)
    rest = sorted(
        ((name, n) for name, n in counter.items() if name not in seen and n > 0),
        key=lambda pair: (-pair[1], pair[0]),
    )
    items.extend({key: name, "n": int(n)} for name, n in rest)
    return items


def _rate(hit: int, total: int) -> float:
    return round(hit / total, 4) if total > 0 else 0.0


def _misc(rows: list[Row], dimension: str) -> Counter:
    counted: Counter = Counter()
    for _day, _metric, k1, k2, _k3, n in rows:
        if k1 == dimension:
            counted[k2] += n
    return counted


def _iso_week(day: str) -> str:
    year, week, _weekday = date.fromisoformat(day).isocalendar()
    return f"{year}-W{week:02d}"


def _hide(n: int) -> int | None:
    return n if n >= SMALL_CELL else None


# ── /admin/usage ────────────────────────────────────────────────────────


def usage_payload(days: int, *, today: date | None = None) -> dict:
    span = day_range(days, today=today)
    data = _load(
        (
            "active", "active_locale", "active_week", "active_month", "freq7", "freq28",
            "opens_prev_day", "install", "accounts_active", "accounts_signup",
        ),
        span,
    )
    active_by_day: Counter = Counter()
    accounts_by_day: Counter = Counter()
    versions: Counter = Counter()
    versions_by_day: dict[str, Counter] = defaultdict(Counter)
    api: Counter = Counter()
    for day, _metric, version, signed, bucket, n in data["active"]:
        active_by_day[day] += n
        if signed == "1":
            accounts_by_day[day] += n
        versions[version] += n
        versions_by_day[day][version] += n
        api[bucket] += n
    installs_by_day: Counter = Counter()
    installs_by_version: Counter = Counter()
    for day, _metric, version, _country, _region, n in data["install"]:
        installs_by_day[day] += n
        installs_by_version[version] += n
    by_day = []
    for day in span:
        active = int(active_by_day[day])
        accounts = int(accounts_by_day[day])
        by_day.append({
            "day": day,
            "active": active,
            "guests": active - accounts,
            "accounts": accounts,
            "account_share": _rate(accounts, active),
            "installs": int(installs_by_day[day]),
        })
    weeks: dict[str, int] = {}
    months: dict[str, int] = {}
    for day in span:
        weeks.setdefault(_iso_week(day), 0)
        months.setdefault(day[:7], 0)
    for day, _metric, _version, _signed, _k3, n in data["active_week"]:
        weeks[_iso_week(day)] = weeks.get(_iso_week(day), 0) + n
    for day, _metric, _version, _signed, _k3, n in data["active_month"]:
        months[day[:7]] = months.get(day[:7], 0) + n
    total_active = sum(versions.values())

    def frequency(metric: str, top: int) -> list[dict]:
        counted: Counter = Counter()
        for _day, _m, value, _k2, _k3, n in data[metric]:
            counted[value] += n
        return [
            {"days_active": value, "n": int(counted.get(str(value), 0))}
            for value in range(1, top + 1)
        ]

    opens: Counter = Counter()
    for _day, _metric, bucket, _k2, _k3, n in data["opens_prev_day"]:
        opens[bucket] += n
    locales: Counter = Counter()
    for _day, _metric, locale, _k2, _k3, n in data["active_locale"]:
        locales[locale] += n
    history: dict[str, dict[str, int]] = {day: {"d1": 0, "d7": 0, "d30": 0} for day in span}
    for day, _metric, window, _k2, _k3, n in data["accounts_active"]:
        if day in history and window in ("1", "7", "30"):
            history[day]["d" + window] = int(n)
    snapshot_days = sorted({row[0] for row in data["accounts_active"]})
    current = history[snapshot_days[-1]] if snapshot_days else {"d1": 0, "d7": 0, "d30": 0}
    signups: Counter = Counter()
    for day, _metric, _k1, _k2, _k3, n in data["accounts_signup"]:
        signups[day] += n
    return {
        "days": days,
        "by_day": by_day,
        "wau": [{"week": week, "active": int(n)} for week, n in sorted(weeks.items())],
        "mau": [{"month": month, "active": int(n)} for month, n in sorted(months.items())],
        "versions": [
            {"app_version": item["app_version"], "active": item["n"],
             "share": _rate(item["n"], total_active)}
            for item in _ranked(versions, "app_version")
        ],
        "versions_by_day": [
            {"day": day, "versions": dict(sorted(versions_by_day[day].items()))}
            for day in span
        ],
        "android_api": _ranked(api, "bucket"),
        "freq7": frequency("freq7", 7),
        "freq28": frequency("freq28", 28),
        "opens_prev_day": _ranked(opens, "bucket", order=usage_metrics.OPENS_BUCKETS),
        "installs_by_version": _ranked(installs_by_version, "app_version"),
        "locale": _ranked(locales, "locale", order=usage_metrics.LOCALES),
        "accounts_active": {
            **current,
            "history": [{"day": day, **history[day]} for day in span],
        },
        "signups_by_day": [{"day": day, "n": int(signups[day])} for day in span],
    }


# ── /admin/scans ────────────────────────────────────────────────────────


def scans_payload(days: int, *, today: date | None = None) -> dict:
    span = day_range(days, today=today)
    data = _load(("scan", "scan_class", "scan_misc", "aqua_scan", "identify"), span)
    server_by_day: Counter = Counter()
    aqua_by_day: Counter = Counter()
    diagnosed_by_day: Counter = Counter()
    abstained_by_day: Counter = Counter()
    failed_by_day: Counter = Counter()
    outcomes: Counter = Counter()
    families: Counter = Counter()
    callers: Counter = Counter()
    for day, _metric, outcome, family, caller, n in data["scan"]:
        server_by_day[day] += n
        outcomes[outcome] += n
        families[family or _UNKNOWN] += n
        callers[caller] += n
        if outcome == "diagnosed":
            diagnosed_by_day[day] += n
        elif outcome == "abstained":
            abstained_by_day[day] += n
        elif outcome in _FAILED:
            failed_by_day[day] += n
    for day, _metric, outcome, _class, _version, n in data["aqua_scan"]:
        aqua_by_day[day] += n
        if outcome == "diagnosed":
            diagnosed_by_day[day] += n
        elif outcome == "abstained":
            abstained_by_day[day] += n
    confidence: Counter = Counter()
    for _day, _metric, _class, _family, bucket, n in data["scan_class"]:
        confidence[bucket] += n
    misc = data["scan_misc"]
    cache = _misc(misc, "cache_hit")
    species = _misc(misc, "species_resolved")
    identify_by_day: Counter = Counter()
    identify_outcomes: Counter = Counter()
    organs: Counter = Counter()
    for day, _metric, outcome, organ, _caller, n in data["identify"]:
        identify_by_day[day] += n
        identify_outcomes[outcome] += n
        organs[organ] += n
    return {
        "days": days,
        "by_day": [
            {
                "day": day,
                "server": int(server_by_day[day]),
                "aqua": int(aqua_by_day[day]),
                "diagnosed": int(diagnosed_by_day[day]),
                "abstained": int(abstained_by_day[day]),
                "failed": int(failed_by_day[day]),
            }
            for day in span
        ],
        "outcomes": _ranked(outcomes, "outcome", order=ANALYZE_OUTCOMES),
        "abstention_reasons": _ranked(_misc(misc, "abstention_reason"), "reason"),
        "families": _ranked(families, "family"),
        "fallbacks": _ranked(_misc(misc, "fallback_reason"), "reason"),
        "callers": _ranked(callers, "caller", order=("guest", "account", "api_key")),
        "confidence": _ranked(confidence, "bucket", order=usage_metrics.CONFIDENCE_BUCKETS),
        "latency": _ranked(
            _misc(misc, "latency"), "bucket", order=usage_metrics.LATENCY_BUCKETS
        ),
        "cache_hit_rate": _rate(cache.get("1", 0), cache.get("1", 0) + cache.get("0", 0)),
        "species_resolved_rate": _rate(
            species.get("yes", 0), species.get("yes", 0) + species.get("no", 0)
        ),
        "conformal_sizes": [
            {"size": item["bucket"], "n": item["n"]}
            for item in _ranked(
                _misc(misc, "conformal_size"), "bucket", order=usage_metrics.CONFORMAL_SIZES
            )
        ],
        "versions": _ranked(_misc(misc, "app_version"), "app_version"),
        "identify": {
            "by_day": [{"day": day, "n": int(identify_by_day[day])} for day in span],
            "outcomes": _ranked(identify_outcomes, "outcome", order=IDENTIFY_OUTCOMES),
            "organs": _ranked(organs, "organ", order=IDENTIFY_ORGANS),
        },
    }


# ── /admin/diseases ─────────────────────────────────────────────────────


def diseases_payload(days: int, *, today: date | None = None) -> dict:
    span = day_range(days, today=today)
    data = _load(("scan_class", "aqua_scan", "scan_class_geo", "scan_species"), span)
    server: Counter = Counter()
    aqua: Counter = Counter()
    by_day: dict[str, Counter] = defaultdict(Counter)
    by_family: dict[str, Counter] = defaultdict(Counter)
    confidence: dict[str, Counter] = defaultdict(Counter)
    for day, _metric, name, family, bucket, n in data["scan_class"]:
        server[name] += n
        by_day[day][name] += n
        by_family[family or _UNKNOWN][name] += n
        confidence[name][bucket] += n
    for day, _metric, outcome, name, _version, n in data["aqua_scan"]:
        if outcome != "diagnosed" or not name:
            continue
        aqua[name] += n
        by_day[day][name] += n
        by_family["aqua"][name] += n
    totals = server + aqua
    grand = sum(totals.values())
    countries: dict[str, Counter] = defaultdict(Counter)
    for _day, _metric, country, name, _k3, n in data["scan_class_geo"]:
        if country and country != _UNKNOWN:
            countries[country][name] += n
    by_country = []
    for country, counted in sorted(
        countries.items(), key=lambda pair: (-sum(pair[1].values()), pair[0])
    ):
        top = [
            {"class": name, "n": int(n)}
            for name, n in sorted(counted.items(), key=lambda pair: (-pair[1], pair[0]))
            if n >= SMALL_CELL
        ][:TOP_CLASSES_PER_COUNTRY]
        if top:
            by_country.append({"country": country, "top": top})
    species: Counter = Counter()
    for _day, _metric, name, class_name, _k3, n in data["scan_species"]:
        species[(name, class_name)] += n
    return {
        "days": days,
        "classes": [
            {
                "class": name,
                "server": int(server.get(name, 0)),
                "aqua": int(aqua.get(name, 0)),
                "total": int(n),
                "share": _rate(n, grand),
            }
            for name, n in sorted(totals.items(), key=lambda pair: (-pair[1], pair[0]))
        ],
        "by_day": [
            {"day": day, "classes": dict(sorted(by_day[day].items()))} for day in span
        ],
        "by_family": [
            {"family": family, "classes": dict(sorted(counted.items()))}
            for family, counted in sorted(by_family.items())
        ],
        "confidence_by_class": [
            {
                "class": name,
                "buckets": {
                    bucket: int(confidence[name].get(bucket, 0))
                    for bucket in usage_metrics.CONFIDENCE_BUCKETS
                },
            }
            for name in sorted(confidence)
        ],
        "by_country": by_country,
        "top_species": [
            {"species": name, "class": class_name, "n": int(n)}
            for (name, class_name), n in sorted(
                species.items(), key=lambda pair: (-pair[1], pair[0])
            )[:TOP_SPECIES]
        ],
    }


# ── /admin/geo ──────────────────────────────────────────────────────────


def geo_payload(days: int, *, today: date | None = None) -> dict:
    span = day_range(days, today=today)
    data = _load(("active_geo", "install", "scan_geo"), span)
    active: Counter = Counter()
    installs: Counter = Counter()
    scans: Counter = Counter()
    region_active: Counter = Counter()
    region_installs: Counter = Counter()
    region_scans: Counter = Counter()
    for _day, _metric, country, region, _k3, n in data["active_geo"]:
        active[country] += n
        region_active[(country, region)] += n
    for _day, _metric, _version, country, region, n in data["install"]:
        installs[country] += n
        region_installs[(country, region)] += n
    for _day, _metric, country, region, _outcome, n in data["scan_geo"]:
        scans[country] += n
        region_scans[(country, region)] += n
    total_active = sum(active.values())

    def cells(n_active: int, n_installs: int, n_scans: int) -> dict:
        shown = {
            "active": _hide(n_active),
            "installs": _hide(n_installs),
            "scans": _hide(n_scans),
        }
        hidden = any(value is None for value in shown.values())
        return {**shown, "hidden": hidden}

    known = sorted(
        {country for country in (*active, *installs, *scans) if country and country != _UNKNOWN},
        key=lambda country: (-active.get(country, 0), -scans.get(country, 0), country),
    )
    countries = []
    for country in known:
        row = {"country": country, **cells(
            active.get(country, 0), installs.get(country, 0), scans.get(country, 0)
        )}
        row["share"] = (
            _rate(active.get(country, 0), total_active) if row["active"] is not None else None
        )
        countries.append(row)
    region_keys = sorted(
        {
            key for key in (*region_active, *region_installs, *region_scans)
            if key[0] and key[0] != _UNKNOWN
        },
        key=lambda key: (-region_active.get(key, 0), -region_scans.get(key, 0), key),
    )
    regions = [
        {
            "country": country,
            "region": region,
            **cells(
                region_active.get((country, region), 0),
                region_installs.get((country, region), 0),
                region_scans.get((country, region), 0),
            ),
        }
        for country, region in region_keys
    ]
    unknown = sum(n for country, n in active.items() if not country or country == _UNKNOWN)
    return {
        "days": days,
        "available": geoip.available(),
        "attribution": geoip.ATTRIBUTION,
        "countries": countries,
        "regions": regions,
        "unknown_share": _rate(unknown, total_active),
    }


# ── /admin/community ────────────────────────────────────────────────────

_COMMUNITY_FIELDS = (
    ("posts", "community_posts"),
    ("answers", "community_answers"),
    ("likes", "community_likes"),
    ("reactions", "community_reactions"),
    ("reports", "community_reports"),
    ("follows", "community_follows"),
    ("shared_scans", "community_shared_scans"),
    ("active_authors", "community_active_authors"),
)


def community_payload(days: int, *, today: date | None = None) -> dict:
    span = day_range(days, today=today)
    data = _load([metric for _field, metric in _COMMUNITY_FIELDS] + ["community_mod_action"], span)
    per_day: dict[str, Counter] = defaultdict(Counter)
    for field, metric in _COMMUNITY_FIELDS:
        for day, *_keys, n in data[metric]:
            per_day[day][field] += n
    space_posts: Counter = Counter()
    space_answers: Counter = Counter()
    kinds: Counter = Counter()
    for _day, _metric, space, kind, _k3, n in data["community_posts"]:
        space_posts[space] += n
        kinds[kind] += n
    for _day, _metric, space, _k2, _k3, n in data["community_answers"]:
        space_answers[space] += n
    actions: Counter = Counter()
    for _day, _metric, action, _k2, _k3, n in data["community_mod_action"]:
        actions[action] += n
    by_day: list[dict[str, int | str]] = [
        {"day": day, **{field: int(per_day[day][field]) for field, _m in _COMMUNITY_FIELDS}}
        for day in span
    ]
    totals = {
        field: sum(int(per_day[day][field]) for day in span) for field, _m in _COMMUNITY_FIELDS
    }
    spaces = sorted(
        set(space_posts) | set(space_answers),
        key=lambda space: (-space_posts.get(space, 0), -space_answers.get(space, 0), space),
    )
    return {
        "days": days,
        "by_day": by_day,
        "totals": totals,
        "by_space": [
            {
                "space": space,
                "posts": int(space_posts.get(space, 0)),
                "answers": int(space_answers.get(space, 0)),
            }
            for space in spaces
        ],
        "by_kind": _ranked(kinds, "kind", order=("question", "scan", "recovery", "tip")),
        "mod_actions": _ranked(actions, "action"),
    }


# ── routes ──────────────────────────────────────────────────────────────


def register(router: APIRouter, m) -> None:
    guarded = [Depends(m.community_bearer), Depends(m.deps.admin_required(m))]

    async def answer(build, days: int) -> JSONResponse:
        content = await asyncio.get_running_loop().run_in_executor(None, build, days)
        return JSONResponse(content=content, headers=_NO_STORE)

    @router.get("/admin/usage", dependencies=guarded)
    async def admin_usage(days: int = Query(30, ge=1, le=MAX_DAYS)):
        """Admin only. Daily active devices, versions, frequency, installs, accounts."""
        return await answer(m.routes_admin_usage.usage_payload, days)

    @router.get("/admin/scans", dependencies=guarded)
    async def admin_scans(days: int = Query(30, ge=1, le=MAX_DAYS)):
        """Admin only. Server and on-device scan totals and identify outcomes."""
        return await answer(m.routes_admin_usage.scans_payload, days)

    @router.get("/admin/diseases", dependencies=guarded)
    async def admin_diseases(days: int = Query(30, ge=1, le=MAX_DAYS)):
        """Admin only. Diagnosed classes by day, family, confidence and country."""
        return await answer(m.routes_admin_usage.diseases_payload, days)

    @router.get("/admin/geo", dependencies=guarded)
    async def admin_geo(days: int = Query(30, ge=1, le=MAX_DAYS)):
        """Admin only. Countries and regions (cells under 5 hidden), GeoLite2 attribution."""
        return await answer(m.routes_admin_usage.geo_payload, days)

    @router.get("/admin/community", dependencies=guarded)
    async def admin_community(days: int = Query(30, ge=1, le=MAX_DAYS)):
        """Admin only. Community activity per day from the nightly snapshots."""
        return await answer(m.routes_admin_usage.community_payload, days)


__all__ = [
    "SMALL_CELL",
    "community_payload",
    "day_range",
    "diseases_payload",
    "geo_payload",
    "register",
    "scans_payload",
    "usage_payload",
]
