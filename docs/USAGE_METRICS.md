# Usage metrics

The design of the anonymous usage statistics behind the staff panel's Overview,
Usage, Scans, Diseases, Geo and Community pages. It is the shared contract for
the Android client, the app server, the account service, the privacy policy and
the panel. Change it together with all of them.

## Principles

- **Counts only.** The server stores daily totals per dimension, never a row per
  request, device, account or IP. No identifier is created for guests.
- **No consent prompt.** Counting is anonymous and always on; the privacy policy
  describes it (owner decision).
- **IP for geo, never stored.** The client IP is looked up in an offline GeoIP
  database in process memory to get a country and region, the matching totals are
  incremented, and the IP is dropped. Neither the IP nor a hash of it is written
  to disk or logs. Lookups use a local file: no IP is sent to a third party.
- **Retention:** 465 days for every stored total.
- **Small cells:** any geo breakdown with fewer than 5 in a cell is shown as
  "< 5" (counts hidden) by the admin API, never returned raw.

## 1. App version on every app API request

The Android client adds `X-App-Version: <versionName>+<versionCode>` (for
example `1.9+19`) to every request to the app API (not to the account service).
The server parses it with a strict pattern (`^[0-9A-Za-z][0-9A-Za-z._-]{0,23}\+[0-9]{1,9}$`);
anything else counts as `unknown`. It is used only as a dimension of the daily
totals below.

## 2. Daily active signal

`POST /api/usage/daily`, no authentication header, JSON body:

```json
{
  "schema": 1,
  "app_version": "1.9",
  "app_build": 19,
  "android_api": 34,
  "signed_in": true,
  "locale": "ru",
  "first_in_week": false,
  "first_in_month": false,
  "active_days_7": 4,
  "active_days_28": 11,
  "opens_prev_day": 3,
  "install": false,
  "aqua_days": [
    {"day": "2026-11-27", "scans": 2, "abstained": 0,
     "classes": {"leaf_spot": 1, "healthy": 1}}
  ]
}
```

Client rules (Android):
- Sent once per UTC day, on the first app start (process start or return to
  foreground) of that day, with WorkManager retry when offline (unique work,
  network constraint). Workers get DI through `di/AppEntryPoint.kt` (no
  HiltWorkerFactory). A report is marked sent only after a 2xx.
- `first_in_week` / `first_in_month`: the first report of the ISO week / calendar
  month (UTC), from locally stored last-reported week and month.
- `active_days_7` / `active_days_28`: number of distinct UTC days with at least one
  app start in the last 7 / 28 days including today, from a locally stored list of
  dates (at most 28 kept). Never sent as a list.
- `opens_prev_day`: number of app starts (process start or return to foreground
  after 30 minutes in the background) on the most recent earlier active day,
  capped at 50; `0` when there is none.
- `install`: `true` exactly once, on the first report of a fresh install. Fresh
  means no local "install reported" flag AND the package was never updated
  (`firstInstallTime == lastUpdateTime`) or was first installed less than 7 days
  ago. Updates of existing installs never report `install` (they have an old
  `firstInstallTime`). Backups are disabled in the manifest, so the flag is not
  restored onto a new device.
- `aqua_days`: on-device (Aqua) scans per completed UTC day not yet reported, at
  most 7 days back: total `scans`, `abstained` (rejected / not a plant / image
  quality) and diagnosed `classes` counts. Today is never included.
- No account token, installation id, or any other identifier is sent.

Server rules:
- Validates strictly (`extra="forbid"`): `schema` 1; version and build as in §1;
  `android_api` 1..100 bucketed like telemetry; `locale` `en`/`ru`/other;
  integers within their ranges; `aqua_days` up to 7 entries, days within the last
  8 days, classes from the in-head class list plus `not_a_plant`, counts 0..500.
  A well-formed class the server head does not know (the Aqua bundle is
  versioned separately) is counted as `other` instead of rejecting the day; only
  a malformed key is a 422.
- In-memory per-IP cap of 50 reports per UTC day (NAT shares IPs), like the other
  write caps; over the cap answers 200 with `recorded: false`.
- Response `{"ok": true, "recorded": true|false}`; the Kotlin DTO is
  `UsageDailyResponse(ok: Boolean, recorded: Boolean)` and the route is in
  `tests/app_contract.py` ROUTES.

## 3. Server-side scan and identify analytics

Counted at the point the outcome is known (`server/analysis.py`), for every
`/api/analyze` and `/api/identify` request that reaches validation, including
cache hits (flagged) and failures.

Dimensions: outcome (`diagnosed`, `abstained`, `rejected_upload`, `quota`,
`busy`, `timeout`, `error`), abstention reason, class, confidence bucket
(`<50`, `50-70`, `70-85`, `85-95`, `95+`), served family, requested family and
fallback reason, cache hit, latency bucket (`<1s`, `1-2s`, `2-4s`, `4-8s`,
`8s+`), species resolved (yes/no), caller (`guest`, `account`, `api_key`), app
version (§1), locale, country and region (§4), conformal set size (`1`, `2`,
`3+`), severity. Identify: outcome (`identified`, `not_a_plant`, `no_match`,
`quota`, `not_configured`, `error`), organ, caller, version, country.

## 4. Geo

`GEOIP_DB_PATH` (config) points to an offline MaxMind **GeoLite2-City** MMDB file
read with the `maxminddb` package. It is provisioned out of band like the Aqua
model, never committed; missing or unreadable means geo is `unknown` everywhere
and the status page shows the component degraded. A helper
`server/tools/fetch_geoip.py` downloads the current file from MaxMind with the
operator's account id and license key (`MAXMIND_ACCOUNT_ID`,
`MAXMIND_LICENSE_KEY` from the environment, never committed); `geoipupdate`
works too. The GeoLite2 EULA requires the attribution "This product includes
GeoLite2 data created by MaxMind, available from https://www.maxmind.com" (shown
in the privacy policy and the panel's Geo page) and replacing the file when
MaxMind publishes an update (weekly), deleting old copies within 30 days. Stored
granularity: ISO country code and first-level subdivision name. The IP comes
from `_client_ip()` (trusted proxies honoured).

## 5. Storage

`server/usage_metrics.py`, SQLite at `USAGE_METRICS_DB_PATH`:

```
daily_counts(day TEXT 'YYYY-MM-DD', metric TEXT, k1 TEXT, k2 TEXT, k3 TEXT,
             n INTEGER, PRIMARY KEY (day, metric, k1, k2, k3))
```

Upserted `n = n + 1` (or `+ value`), empty string for an unused key. Pruned by the
daily prune loop after `USAGE_METRICS_RETENTION_DAYS` (465). Metric names and
their keys are listed in the module docstring; examples:

| metric | k1 | k2 | k3 |
|---|---|---|---|
| `active` | app_version | signed_in (`1`/`0`) | android_api_bucket |
| `active_geo` | country | region | |
| `active_week` / `active_month` | app_version | signed_in | |
| `freq7` / `freq28` | active_days value | | |
| `opens_prev_day` | bucket (`1`, `2-3`, `4-6`, `7-10`, `11+`) | | |
| `install` | app_version | country | region |
| `aqua_scan` | outcome | class | app_version |
| `scan` | outcome | family | caller |
| `scan_class` | class | family | confidence bucket |
| `scan_geo` | country | region | outcome |
| `scan_misc` | dimension name | value | |
| `identify` | outcome | organ | caller |
| `accounts_active` | window (`1`, `7`, `30`) | | |
| `accounts_signup` / `accounts_deleted` | | | |
| `community_*` | as needed | | |

Account and community figures are snapshotted nightly by the prune loop: active
accounts from the account service (`sessions.last_used_at` within 1/7/30 days,
via the internal ops summary), signups and deletions per day, and community
activity per day from the forum tables.

## 6. Admin API (admin role only, `Cache-Control: no-store`)

All take `days` (1..465, default 30); lists are oldest day first and zero-filled.

- `GET /api/admin/usage` -> `{days, by_day: [{day, active, guests, accounts,
  account_share, installs}], wau: [{week, active}], mau: [{month, active}],
  versions: [{app_version, active, share}], versions_by_day: [{day, versions:
  {v: n}}], android_api: [{bucket, n}], freq7: [{days_active, n}], freq28:
  [{days_active, n}], opens_prev_day: [{bucket, n}], installs_by_version:
  [{app_version, n}], locale: [{locale, n}], accounts_active: {d1, d7, d30,
  history: [{day, d1, d7, d30}]}, signups_by_day: [{day, n}]}`
- `GET /api/admin/scans` -> `{days, by_day: [{day, server, aqua, diagnosed,
  abstained, failed}], outcomes: [{outcome, n}], abstention_reasons: [{reason,
  n}], families: [{family, n}], fallbacks: [{reason, n}], callers: [{caller, n}],
  confidence: [{bucket, n}], latency: [{bucket, n}], cache_hit_rate: float,
  species_resolved_rate: float, conformal_sizes: [{size, n}], versions:
  [{app_version, n}], identify: {by_day: [{day, n}], outcomes: [{outcome, n}],
  organs: [{organ, n}]}}`
- `GET /api/admin/diseases` -> `{days, classes: [{class, server, aqua, total,
  share}], by_day: [{day, classes: {class: n}}], by_family: [{family, classes:
  {class: n}}], confidence_by_class: [{class, buckets: {bucket: n}}],
  by_country: [{country, top: [{class, n}]}], top_species: [{species, class, n}]}`
  (by_country cells under 5 hidden)
- `GET /api/admin/geo` -> `{days, available: bool, countries: [{country, active,
  installs, scans, share}], regions: [{country, region, active, installs,
  scans}], unknown_share: float}` (cells under 5 returned as `null` with
  `hidden: true`)
- `GET /api/admin/community` -> `{days, by_day: [{day, posts, answers, likes,
  reactions, reports, follows, shared_scans, active_authors}], totals: {...},
  by_space: [{space, posts, answers}], by_kind: [{kind, n}], mod_actions:
  [{action, n}]}`

### Implementation notes (server)

Additions and readings of the contract above, as built; nothing in it changes:

- `GET /api/admin/geo` also returns `attribution` (the GeoLite2 EULA text
  above) for the panel's Geo page. Every country and region row carries
  `hidden` (`true` when any of its cells is under 5); a hidden `active` also
  hides that row's `share`.
- `by_country` cells under 5 in `/api/admin/diseases` are left out of `top`
  (a country with none left is left out).
- Every `app_version` key is `<versionName>+<versionCode>` (the §1 format):
  the daily report's `app_version` and `app_build` are joined that way.
- `active` figures summed over a range are device-days; `wau` / `mau` are the
  `first_in_week` / `first_in_month` reports. `shared_scans` counts scans
  shared to the community map (`community_scans`).
- On `/api/admin/scans`, `diagnosed` and `abstained` add server and Aqua scans;
  `failed` is the server outcomes without a verdict.
- `active_days_7` / `active_days_28` are 1..7 / 1..28 (today is always active)
  and `active_days_7` may not exceed `active_days_28`.
- The status page shows `geoip` disabled when `GEOIP_DB_PATH` is unset and
  degraded when it is set but missing or unreadable.

## 7. Privacy policy

`android/app/src/main/assets/privacy_policy.html` and root `privacy.html`, EN and
RU together, must say: the app sends its version on requests and one anonymous
daily usage report (contents as in §2) with no identifier; the server derives an
approximate country and region from the request IP using an offline database in
memory and stores neither the IP nor a hash; only daily totals are kept, for 465
days; account session times also feed aggregate active-account counts. The old
sentences "we never derive location from your IP address" and "IP ... used only in
process memory for rate limiting" change accordingly. MaxMind GeoLite2 attribution goes
in the policy and the panel.
