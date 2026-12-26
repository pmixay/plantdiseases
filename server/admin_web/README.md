# PD panel (staff panel source)

The React source of the staff panel served at `/admin/`. It is a client of the
existing APIs only: Yandex ID sign-in in the browser, the account service's
browser-session exchange/refresh/logout (`/v1/auth/web/...`), then
`/api/community/admin/...` (moderation) and `/api/admin/...` (operations,
admin role only) with the account access token.
Every permission check is the server's; the panel only hides what the caller's
roles do not allow (`src/lib/roles.ts` mirrors `server/account_roles.py`).

Stack: Vite, React 18, TypeScript (strict), `lucide-react` icons. Charts are a
small dependency-free SVG layer in `src/charts/`.

## Layout

| Path | What |
|---|---|
| `src/api/` | Typed API layer: `http.ts` (session, refresh, fetch), `signin.ts` (Yandex implicit flow), `moderation.ts`, `ops.ts`, `metrics.ts` (usage metrics), `types.ts` |
| `src/lib/` | Role rules, formatting, theme, the `useLoad` hook, `range.ts` (the range the metrics pages share, kept per tab) |
| `src/ui/` | Buttons, tooltips, segmented choice, cards, drawer, dialogs, toasts, brand, `groups.tsx` (collapsible status blocks with slim rows) |
| `src/charts/` | `StackedBars`/`BarChart`, `LineArea`/`ShareArea`, `ShareBars`, `Donut`, `BarList`, `StatTile` + `Sparkline`, `WorldMap` |
| `src/pages/` | One file per page; `metricsShared.tsx` holds what the metrics pages share |
| `src/styles/` | `tokens.css` holds every colour for the light and dark themes |
| `public/fonts/` | Self-hosted Montserrat and Benzin (see its README) |

The Insights pages (Overview, Usage, Scans, Diseases, Geo, Community) read the
`/api/admin/usage|scans|diseases|geo|community` routes, whose shapes are
`server/routes_admin_usage.py`. Operations pages (Status, Limits) use one
collapsible block per group: groups with a problem start open, the choice is
kept for the tab, and a row's details show on hover or keyboard focus.

### Colour

Categorical series use the fixed slots `s1` to `s8` (checked for colour-blind
separation in both themes; a ninth series folds into "Other"). Buckets with an
order use the one-hue ramp `o1` to `o5`; the world map uses `--seq-1` to
`--seq-5` on a log scale with round breaks. Never a second y-axis: a share next
to counts gets its own small chart.

### World map

`src/charts/world.ts` is generated, not hand-written: country outlines from
Natural Earth 1:110m (public domain) via `world-atlas@2.0.2`
`countries-110m.json`, Antarctica left out, projected with `d3-geo`
`geoNaturalEarth1` to a 960 wide box, one decimal, keyed by ISO 3166-1 alpha-2
(numeric ids mapped with `i18n-iso-countries`; Kosovo is `XK`, Northern Cyprus
is drawn as `CY`, Somaliland as `SO`). The generator ran once outside the
build; none of those packages is a dependency. Country names come from the
browser's `Intl.DisplayNames`.

## Develop

```bash
npm ci
npm run dev        # http://localhost:5173/admin/
```

The dev server proxies `/api` and `/admin/config.json` to a local app API
(`PD_API`, default `http://127.0.0.1:8000`) and `/id` to a local account
service (`PD_ACCOUNT`, default `http://127.0.0.1:18001`). Sign-in needs
`ADMIN_PANEL_YANDEX_CLIENT_ID` on the API and a Yandex OAuth app that lists
the dev URL as a redirect URL. The account service refuses a browser-session
call from an origin it does not know, so list the dev URL in its
`CORS_ORIGINS` (`http://localhost:5173`); the dev proxy rewrites the session
cookie's path to sit under `/id`.

## Build

```bash
npm run typecheck
npm run build      # writes ../admin_panel (index.html, assets/, fonts/)
```

**The built bundle in `server/admin_panel/` is committed.** The server image
copies that folder as it is (`server/Dockerfile`), so neither the image nor the
deploy needs Node. Any change here means: rebuild, and commit the source and
the bundle together. CI rebuilds the panel and fails when the committed bundle
differs from what the source builds, so never edit `server/admin_panel/` by
hand. Dependency versions are pinned exactly and `package-lock.json` is
committed, which keeps the build reproducible.

## Rules the code keeps

- The page is served under a strict Content-Security-Policy
  (`server/routes_admin_panel.py`): no inline script or style, nothing from
  another origin. Fonts, icons and the Yandex mark are local.
- The refresh token never reaches the page. The account service sets it as an
  `HttpOnly`, `Secure`, `SameSite=Strict` cookie that only its
  `/v1/auth/web/...` routes receive; `src/api/http.ts` holds the short-lived
  access token (per tab) and renews it from that cookie, so a new tab or a
  reopened browser is signed in. Only that one call sends a cookie
  (`credentials: "same-origin"`); every other fetch sends none. Tabs take
  turns rotating the cookie (Web Locks) and a rotation whose reply was lost is
  replayed with the same id, because two different rotations of one refresh
  token end the session as token reuse.
- Member content is rendered as text only. No `dangerouslySetInnerHTML`, no
  `innerHTML`, no `eval` (`server/tests/test_admin_panel.py` checks).
- Every API path is a literal in `src/api/`; the same test matches each one
  against the app's OpenAPI schema, so a call to a route that does not exist
  fails the server tests.
- English only. No middle dot, em dash or en dash in UI text. Text uses the
  main ink colour; grey is for disabled controls only.
- Operations data is day-granular and carries no identity: do not add
  per-user counts.
- Small cells stay hidden: a geo or per-country count under 5 arrives as
  `null` (with `hidden: true`) and is shown as "< 5" with a tooltip, never
  estimated.
- The Geo page shows the GeoIP licence notice the server sends (`attribution`)
  with its link, as the data licence requires.
