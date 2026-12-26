# Deployment guide

How PlantDiseases runs in production, how to install, update and operate it,
and how the Android release is built. Architecture and the API table are in
[`README.md`](../README.md); open work is in [`docs/ROADMAP.md`](../docs/ROADMAP.md).

**Both services run only in Docker.** The app API and the account API are two
containers of one Compose stack. There is no systemd unit, virtualenv or start
script for either service, and CI never deploys.

## 1. What runs where

```
phone / browser
      | HTTPS
nginx on the host (TLS, /privacy.html)
      |- /      -> 127.0.0.1:18200 -> prod-app-api      (scans, community, /admin/)
      '- /id/   -> 127.0.0.1:18201 -> prod-account-api  (sign-in, sessions, quotas, push)
                                          |
                                    prod-postgres (private network, no host port)
```

| Container | Image | Runs as | State |
|---|---|---|---|
| `prod-app-api` | built from `server/` | uid 10001 | one host directory mounted at `/data`; model bundle mounted read-only |
| `prod-account-api` | built from `account-server/` | uid 10002 | PostgreSQL |
| `prod-postgres` | pinned `postgres` image | image default | volume `<prefix>_postgres` |
| `prod-account-role-provision`, `prod-account-migrate` | one-shot, on every `up` | | database roles, schema migration, grants |
| `prod-keys-provision` | one-shot, only by name | | signing key, encryption key, internal token |

Both API containers have a read-only root, no capabilities and bounded memory.
On the host itself there is only nginx and the deletion alert timer (§8.4).

## 2. The one configuration

There is exactly one production configuration, in three parts:

| Part | Where | Holds |
|---|---|---|
| **Settings** | [`compose.yml`](compose.yml), committed, used unchanged from the checkout on the host | every setting of both services |
| **Host values** | one env file on the host, `/etc/pd-account-prod/account-prod.env` (mode 0600, root). Template: [`production.env.example`](production.env.example) | host name, ports, network, image tags, directories, database passwords, Yandex client id, mail settings |
| **Keys** | owner-only files in secret directories on the host | API keys, the mail password, the Firebase key |

Rules that keep it one configuration:

- A setting is changed by editing `compose.yml`, committing, pulling on the
  host and running `up -d`. Nothing is edited on the host except the env file.
- The app API reads no `config.json` in a container: the image contains none.
  (The loader in `server/config.py` still accepts one, for running the code
  outside Docker during development.)
- A setting that `compose.yml` does not name runs at its code default. To
  change one, add it to the `environment:` block of the service (the name is the
  UPPERCASE name in the code, `grep -n 'config.get' server/*.py` lists them).
- Keys never go into the env file or `compose.yml`. A key is a file with mode
  0400 owned by the container's user; a missing or group-readable file switches
  that integration off without stopping the service.

All commands below use this shorthand (plain `docker compose`, no wrapper):

```bash
dc() { docker compose --env-file /etc/pd-account-prod/account-prod.env \
       -f /opt/pd-account-prod/repo/deploy/compose.yml "$@"; }
```

### Files in this directory

| File | Purpose |
|---|---|
| `compose.yml` | The production stack and its settings. |
| `compose.build.yml` | Build overlay: builds both images from the checkout. |
| `production.env.example` | Template of the host env file. |
| `provision_keys.py` | Used by `prod-keys-provision`: writes the three key files once, never overwrites. |
| `postgres-init/10-account-roles.sh` | Database roles (`account_migrator`, `account_runtime`, `account_backup`); runs on every `up`. |
| `converge-runtime-grants.py` | Table grants for the runtime role; runs after each migration. |
| `nginx/` | `/id/` routing and its rate-limit zone, the privacy page location, `switch.sh` and `rollback.sh` (§7). |
| `alerts/` | Stuck account deletion alert (§8.4). |
| `local/` | Mock stack for development on one machine (§9). |
| `release-policy-gates.json` | The owner's approvals of the privacy disclosures (contact, deleted-actor retention, mail and push providers). A record only: no test or service reads it. Change it together with `privacy.html`. |

## 3. Installing on a new host

Needs: Docker Engine with the Compose plugin, nginx, a TLS certificate for the
public host, about 6 GB of free memory (the app container is capped at 4 GB)
and outbound HTTPS. The `gamma` model runs on CPU.

1. **Checkout.** One checkout is the only copy of the deploy files:

   ```bash
   git clone https://github.com/pmixay/plantdiseases /opt/pd-account-prod/repo
   ```

2. **Env file.** Copy `production.env.example` to
   `/etc/pd-account-prod/account-prod.env` (mode 0600, root) and fill it in:
   the public host, four database passwords (`openssl rand -hex 32` each), the
   Yandex client id and the two image names (step 5).

3. **Directories.**

   ```bash
   install -d -m 0755 /etc/pd-account-prod/rustore-secrets      # must exist, may stay empty
   install -d -m 0755 /etc/pd-account-prod/app-secrets /etc/pd-account-prod/push-secrets \
                      /etc/pd-account-prod/mail-secrets
   install -d -o 10001 -g 10001 -m 0750 /var/lib/plantdiseases  # PROD_APP_DATA_DIR
   ```

4. **Model bundle.** Extract one complete notebook archive into a fresh
   `PROD_MODELS_DIR` (default `/opt/pd-account-prod/models`), keeping its
   nested paths. Details in §4.

5. **Build the images** from the checkout and name them after the commit. Put
   the two names in the env file first (`PROD_ACCOUNT_IMAGE`, `PROD_APP_IMAGE`,
   for example `pdis-app-api:prod-$(git rev-parse --short=12 HEAD)`), then:

   ```bash
   dc -f /opt/pd-account-prod/repo/deploy/compose.build.yml build prod-account-api prod-app-api
   ```

6. **Keys of the account service** (once per host; it refuses to overwrite):

   ```bash
   dc --profile provision-keys run --rm prod-keys-provision
   ```

7. **Check the bundle and start.**

   ```bash
   dc run --rm --no-deps prod-app-api python tools/verify_bundle.py /app/models
   dc up -d
   dc ps            # both APIs "healthy"; the two one-shot services "exited (0)"
   ```

8. **nginx** (§7): create the site file, then `nginx/switch.sh <public host>`.

9. **First admin.** Sign in once in the app, then give that nickname the admin
   role (§8.3). Everything else is done from the staff panel.

10. **Integrations** (§5): put the key files in place. Each one starts working
    after `dc up -d` once its file exists.

## 4. Model bundle

Model artefacts are never committed and never downloaded by the server.
Training, calibration and export happen only in
[`server/train_notebook.ipynb`](../server/train_notebook.ipynb). The server
starts only from one complete notebook bundle: `bundle_manifest.json` binds
every file by path, size and SHA-256, and a missing file, changed bytes, files
from two runs or a class list that does not match the classifier stop the
container at boot. There is no demo or fallback model.

- `PROD_MODELS_DIR` on the host is mounted read-only at `/app/models`.
- A `combined` bundle carries the on-device model in `aqua/`
  (`aqua_classifier.tflite`, `classes.json`). The app API serves it from there
  (`AQUA_STATIC_DIR: /app/models/aqua`) at `/api/aqua/manifest` and
  `/api/aqua/model`; nothing is copied anywhere else.
- The optional live scan detector is a group in the same model bundle.
  The [notebook export](../docs/LIVE_DETECTOR_EXPORT.md) produces
  `live/detector_320.tflite`, `live/detector_640.tflite`, `live/classes.json`
  and `live/live_manifest.json`. The app API uses `LIVE_STATIC_DIR: /app/models/live`
  for the `/api/live/manifest` and `/api/live/model` routes. Without the group
  live scan is unavailable, for staff too (`live_scan` in `/api/capabilities`).
  The preflight rejects a partial group or mismatched digests. Verify the
  complete bundle before deployment. Who may use live scan is a separate switch
  (§8.6).
- The iPhone needs the same detector and Aqua as Core ML packs. They are not part
  of the bundle: build `aqua.json`, `aqua.pack`, `detector.json` and
  `detector.pack` from it on a private worker
  ([iPhone guide](../ios/README.md#inference-and-verification)), put the four files
  into a directory of their own that uid 10001 can read, and name it in
  `LIVE_COREML_DIR` in the env file. It is mounted read-only at `/app/live-coreml`.
  Never change files in place. The packs are bound to one bundle, and the server
  refuses them beside any other. Without them the iPhone has neither live scan nor
  Aqua on the phone; Android and the server's own scans are not affected.
  `/api/capabilities` says `"coreml":true` in `live_scan` when both can be served.
- Disease guide photos are part of the image (`server/static/guide/`).
- `frontier` is off unless the env file sets `PROD_FRONTIER_ENABLED=true`.
  Its own notebook bundle (`TRAIN_MODE='frontier'`) is extracted into
  `frontier/` inside `PROD_MODELS_DIR`, the server's default
  `FRONTIER_MODELS_DIR` (`/app/models/frontier`); the gamma bundle's check
  ignores that folder. Verify it with
  `dc run --rm --no-deps prod-app-api python tools/verify_bundle.py /app/models/frontier`.
  A 336 px Frontier scan can take several seconds on the CPU. It shares the
  one worker (`INFER_WORKERS`) with Gamma. A missing or broken
  frontier bundle only logs an error: gamma keeps serving and frontier
  requests answer HTTP 200 with `available:false`.

Size the app for the largest crop batch, including flipped images. Both
classifiers free their temporary buffers after each run. The worker asks
glibc to return free pages after every Frontier photo and after Gamma batches
larger than two inputs, counting flips. Small Gamma runs can reuse those
pages during live scans. Model weights and the fixed detector workspaces stay
loaded. Check both peak and idle memory when changing bundles.

To replace the model: extract the new archive into a new directory (and the
frontier bundle into its `frontier/`, if frontier is on), build the iPhone's
packs from the new bundle into another new directory, point `PROD_MODELS_DIR`
and `LIVE_COREML_DIR` at the two, run the verifier from step 7 and `dc up -d`.
Then compare `live_scan` in `/api/capabilities` with what it said before:
`"coreml":false` means that the packs are missing or belong to the old bundle, and
every iPhone removes its Aqua until they are replaced. Keep the previous
directories until the new ones have served real scans.

## 5. Integrations

Every integration is **on by default** and degrades to "not configured"
without its key. None of them can stop a container from starting.

| Integration | Turns on when | Switch off on purpose |
|---|---|---|
| AI features: Plant Doctor, species content, care-plan polish, AI first look at forum reports | `app-secrets/llm.key` exists and the gateway answers | `PROD_LLM_BASE_URL=` (blank) in the env file |
| AI first look at forum reports (alone) | with the AI features | `MODERATION_AI_ENABLED: "false"` in `compose.yml` |
| Species identification (PlantNet) | `app-secrets/plantnet.key` exists | `PROD_PLANTNET_KEY_FILE=` (blank) |
| Push wake-ups (FCM) | `push-secrets/fcm-service-account.json` exists | `FCM_SERVICE_ACCOUNT_FILE=` (blank) |
| Country totals (GeoLite2) | `<data dir>/geoip/GeoLite2-City.mmdb` exists | `PROD_GEOIP_DB_PATH=` (blank) |
| Consented scan photos for retraining | always (`TRAINING_CAPTURE_ENABLED: "true"`) | set it to `"false"` in `compose.yml` |
| Consented error reports | always (`TELEMETRY_ENABLED: "true"`) | set it to `"false"` in `compose.yml` |
| Email sign-in | the switch and all mail settings are in the env file (§5.4) | `EMAIL_PASSWORD_AUTH_ENABLED=false` |

A line that is absent or commented out in the env file keeps the default. An
uncommented blank value switches the integration off.

Key files of the app API live in `/etc/pd-account-prod/app-secrets`
(uid 10001), those of the account API in `push-secrets` and `mail-secrets`
(uid 10002). Create one like this, then restart the service that reads it (a
key file needs only a restart; a changed env file or `compose.yml` needs
`dc up -d`):

```bash
install -m 0600 /dev/null /etc/pd-account-prod/app-secrets/llm.key
# write the key into the file with an editor, then:
chown 10001:10001 /etc/pd-account-prod/app-secrets/llm.key
chmod 0400 /etc/pd-account-prod/app-secrets/llm.key
dc restart prod-app-api
```

### 5.1 AI features: the LLM gateway (codex-lb)

The app API speaks the OpenAI Chat Completions API to one backend. In
production that is a [codex-lb](https://github.com/Soju06/codex-lb) gateway on
the same host. The default address is `http://<PROD_EDGE_GATEWAY>:2455/v1`,
the address under which a container reaches the host.

- **codex-lb must listen on the edge gateway address** (`172.31.250.1` by
  default), not only on `127.0.0.1`: a container cannot reach the host's
  loopback. Keep port 2455 closed to the outside in the host firewall.
- **API-key auth must be on** in the codex-lb dashboard. With it off codex-lb
  refuses every client that is not local, and a container is not local. Create
  a key there and save it as `app-secrets/llm.key`.
- Model ids are `LLM_MODEL` (all AI features), `CHAT_MODEL_PLUS` and
  `CHAT_MODEL_PRO` (Plant Doctor for paying members). Each must be an id the
  gateway lists at `GET /v1/models`. A refused member model falls back to
  `LLM_MODEL` for that turn.
- A gateway on another machine: set `PROD_LLM_BASE_URL` in the env file.

Without a working backend `/api/care-plan` still returns a complete rule-based
plan, and chat and the species AI sections answer `available:false`.

**AI first look at forum reports.** Every reported post or answer is judged
once in a background worker by the same backend. Sent: the reported title and
text, up to four of its photos and the report categories. Never sent: account
or actor ids, nicknames, emails, addresses or who reported. A clear
`no_violation` closes the reports like a moderator's "keep" and is logged as an
automatic action; everything else stays in the queue with the verdict
attached. The AI never removes, hides or sanctions. Moderators review its
closes in the staff panel and can reopen them.

Answers are cached on disk under `/data/ai_cache` (7 days, species profiles 30
days) and expired entries are deleted, so a prompt or model change can take
that long to show.

### 5.2 Species identification (PlantNet)

Key from <https://my.plantnet.org/account/doc>, saved as
`app-secrets/plantnet.key`. Spending is bounded by the account service's
shared daily budget (`PLANTNET_DAILY_ATTEMPT_LIMIT: "500"` in `compose.yml`,
the free tier): raise it together with `PLANTNET_DAILY_COST_LIMIT_MICROS` for
a paid plan. Species info and photos (Wikipedia, Wikidata, Commons,
iNaturalist) need no key; `PROD_SPECIES_INFO_CONTACT` names a contact to
Wikimedia, and a blank value uses the public address of the deployment.

### 5.3 Push wake-ups (FCM)

A community answer reaches a phone two ways. The app checks for news itself
every half hour, which needs nothing. With FCM the account service also sends
a wake-up at once. The wake-up carries a type and the pseudonymous community
actor, never post, answer or nickname text. The account service is the only
holder of device tokens (stored encrypted) and the only sender; the app API
holds no Firebase credential and only reports which actors have new activity.

To turn it on:

1. Publish the current `privacy.html` (§7): it names Firebase Cloud Messaging,
   and that must be public before the first wake-up. The owner's approval of
   that text is recorded in `release-policy-gates.json` (`push_provider`).
2. Firebase console, the project whose values the APK is built with (§10.2):
   Project settings, Service accounts, Generate new private key. Save the JSON
   as `/etc/pd-account-prod/push-secrets/fcm-service-account.json`, mode 0400,
   owner uid 10002, and delete the downloaded copy.
3. `dc restart prod-account-api`.
4. Check: `curl -s http://127.0.0.1:18201/ready` says
   `"push_delivery": "configured"` (`unavailable`: the file is missing or
   rejected; `disabled`: switched off). The staff panel's status page shows
   registered devices and waiting wake-ups; a reason such as
   `fcm_sender_mismatch` means the key belongs to another Firebase project
   than the APK.

Only app builds that send `wakeups: true` are registered, so a build released
before the receiver existed is never stored or woken. Without the key file
registration answers 503 and the half-hourly check carries on.

### 5.4 Email sign-in (SMTP)

Email and password is the second sign-in method next to Yandex ID. Set in the
env file:

| Variable | Notes |
|---|---|
| `EMAIL_PASSWORD_AUTH_ENABLED` | `true` to offer it. |
| `SMTP_HOST`, `SMTP_PORT` | Port `465` uses TLS from the start; any other port must offer STARTTLS. |
| `SMTP_USER`, `SMTP_FROM` | Login and sender, such as `PlantDiseases <no-reply@example.com>`. |
| `SMTP_PASSWORD_FILE` | `/run/mail-secrets/smtp-password`: the file `mail-secrets/smtp-password` on the host, mode 0400, owner uid 10002. |

Anything missing leaves the email routes at `503 email_auth_unavailable` with
a startup line naming the setting; Yandex sign-in is unaffected. `/ready`
reports `mail_delivery`. Production sends through Yandex Mail
(`smtp.yandex.ru`, port 465, an app password in the file), and both privacy
policies name it: another provider needs the policies changed first. The
mailbox can keep a copy of each sent code with the member's address; account
deletion does not reach those, so delete them when a member asks. Send limits
per address from one IP, per IP and in total are the `EMAIL_CODE_*` values in
`compose.yml` (details: `account-server/README.md`). Keep
`EMAIL_CODE_GLOBAL_HARD_DAILY_LIMIT` below the mailbox's own daily limit (Yandex
Mail: 300 over SMTP, then sending stops for 24 hours) and not below
`EMAIL_CODE_GLOBAL_DAILY_LIMIT`, or the account service refuses to start.

### 5.5 Country totals (GeoLite2)

The anonymous usage totals count a country and region per daily report and
scan. The client address is looked up in memory in an offline MaxMind
GeoLite2-City file and dropped: it is never stored, logged or sent anywhere.
Without the file the totals say `unknown`.

```bash
install -d -o 10001 -g 10001 /var/lib/plantdiseases/geoip
export MAXMIND_ACCOUNT_ID=... MAXMIND_LICENSE_KEY=...      # from an owner-only file
dc run --rm --no-deps -e MAXMIND_ACCOUNT_ID -e MAXMIND_LICENSE_KEY prod-app-api \
    python tools/fetch_geoip.py /data/geoip/GeoLite2-City.mmdb
```

The server reopens the file within a minute of it being replaced, so no
restart is needed. Run the same command weekly from cron or a systemd timer:
MaxMind's licence asks for each update to be installed and for old copies to
be deleted within 30 days. The required attribution is in the privacy
policies and on the panel's Geo page.

### 5.6 Consented data: scan photos and error reports

Both need the member's opt-in in the app; without it nothing is stored.

- **Scan photos for retraining** (`training.db`, `training_images/`):
  detector crops only, no account, device or address data. Healthy results are
  subsampled (1 in 10), each class is capped per day, unreviewed samples are
  deleted after 90 days and the store is capped at 20000 images.
- **Error reports** (`telemetry.db`): enums, app version and day only, kept 30
  days.

The numbers are the code defaults (`TRAINING_*`, `TELEMETRY_*`); the privacy
policy states them, so change both together.

## 6. Updating and going back

```bash
cd /opt/pd-account-prod/repo && git pull
# set the new image names in the env file, then:
dc -f deploy/compose.build.yml build prod-account-api prod-app-api
dc run --rm --no-deps prod-app-api python tools/verify_bundle.py /app/models
dc up -d
dc ps
```

`up -d` runs the role script, the migration and the grants before the account
API starts, and the app API starts only after the account API is healthy.
Deploy both images from the same commit: the staff panel and the phone app
expect the two services to match.

**Changing quotas.** The daily limits and their `ENTITLEMENT_QUOTA_POLICY_VERSION`
are in `deploy/compose.yml`; change the version with any limit. A new metered
feature (such as `live_scan`) also needs its database migration and the account
API that knows it before the app API asks for it. `up -d` keeps that order.
When restarting by hand, bring up `prod-account-api` first, then `prod-app-api`:
an app API ahead of the account API gets its consume calls refused, and the
feature answers 503 until the account API is updated.

**Going back.** Put the previous image names in the env file and `dc up -d`.
The previous images stay on the host until `docker image prune`. A database
migration is not undone by this: an older account image refuses a newer
schema. Before going back across a migration, run the downgrade with the
**new** image (`dc run --rm prod-account-migrate python -m alembic downgrade
<previous revision>`); the revision list is `account-server/migrations/`.
There is no database backup job (owner's decision), so a downgrade that drops
a table loses its rows.

## 7. nginx, TLS and the client address

nginx on the host terminates TLS and is the only public listener. The site
file is the host's own and is not in the repository:

```nginx
# /etc/nginx/sites-available/plantdiseases.conf
server {
    listen 80;
    server_name plants.example.com;
    return 301 https://$host$request_uri;
}

# Log $uri, not $request: query strings stay out of the access log.
log_format plantdiseases '$remote_addr [$time_local] "$request_method $uri" '
                         '$status $body_bytes_sent $request_time';

server {
    listen 443 ssl http2;
    server_name plants.example.com;
    access_log /var/log/nginx/plantdiseases.access.log plantdiseases;
    # ssl_certificate lines: certbot --nginx -d plants.example.com

    client_max_body_size 15m;     # above the 12 MB request cap
    proxy_read_timeout   60s;     # a live scan may take longer, but it sends a line every 8 s

    include /etc/nginx/snippets/pd-privacy.conf;

    location / {
        proxy_pass         http://127.0.0.1:18200;
        proxy_set_header   Host              $host;
        proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto $scheme;
    }
}
```

```bash
install -D -m 0644 deploy/nginx/pd-privacy.conf /etc/nginx/snippets/pd-privacy.conf
install -D -m 0644 privacy.html /var/www/pdis/privacy.html      # again whenever it changes
deploy/nginx/switch.sh plants.example.com
```

`switch.sh` installs the `/id/` snippet and its rate-limit zone, points
`location /` at the app container, clears the internal token header, reloads
nginx and tests through it: health, a real scan, `/id/ready`, the key set, and
that both internal route trees answer 404 from outside. If a test fails it
puts the saved configuration back. `rollback.sh` does the same by hand. It is
safe to run again after any nginx change.

**Client address.** Every abuse control (rate limit, daily allowances, the
in-memory country lookup) keys on the client address, taken from
`X-Forwarded-For`. The header is trusted only from `PROD_TRUSTED_PROXIES`,
which must be the address the containers see nginx under: the edge gateway
(`172.31.250.1`). The app walks the header right to left and skips trusted
hops, so a value the client sent itself never wins. If that setting is wrong,
every visitor shares one bucket and gets 429. Check after a change: the Rate
limiter row of the staff panel's status page shows its number of buckets (one
per client), and that number must grow with real traffic. With a CDN in front, add its ranges with
`set_real_ip_from` and `real_ip_header` in nginx. The client address is never
written to the application log.

**Live scan answers are a stream.** `/api/live/confirm` sends a line per judged
leaf, and at least one every 8 seconds. It turns nginx's buffering off for that
answer with `X-Accel-Buffering: no`, so never name that header in
`proxy_ignore_headers`.

## 8. Operating

### 8.1 Health and logs

| Check | Meaning |
|---|---|
| `GET /api/health` | 200 once the models are loaded; 503 `Pipeline not ready` before. |
| `GET /api/capabilities` | Model families and their availability; `live_scan` says whether live scan can run, who may use it and, in `coreml`, whether the iPhone's packs can be served. |
| `GET /api/aqua/manifest` | `available:false` when the bundle has no on-device model. |
| `GET /id/ready` | Account API: database, providers, `push_delivery`, `mail_delivery`. |

```bash
dc ps
dc logs -f --tail 100 prod-app-api
dc logs -f --tail 100 prod-account-api
```

The app API also writes a rotating file log to `/data/logs` (on the host:
`/var/lib/plantdiseases/logs`). Each request is logged as method, route
template, status and duration. Neither API serves `/docs` or `/openapi.json`
in production; the contracts are the committed `server/openapi.json` and
`account-server/openapi.json`. There is no metrics endpoint: the staff panel's
status and limits pages are the operations view.

### 8.2 Staff panel (`/admin/`)

The panel is part of the app image: a built bundle in `server/admin_panel/`,
committed, copied into the image as it is (no Node at deploy; CI rebuilds it
and fails when the committed bundle differs from the source in
`server/admin_web/`). It is a client of the staff routes, so the server's role
checks apply to everything it shows.

Staff sign in with Yandex ID in the browser. To turn that on, once: in the
Yandex OAuth console open the app the phone already uses and add a **Web
services** platform with the redirect URL `https://<public host>/admin/`. The
client id is the `YANDEX_CLIENT_ID` of the env file; `compose.yml` passes it
to the panel. Until the platform is added `/admin/` loads and the sign-in
fails at Yandex.

The browser reaches the account API at `/id/` on the same host. Staff stay
signed in on that browser through an `HttpOnly`, `Secure`, `SameSite=Strict`
cookie scoped to `/id/v1/auth/web`; the page itself holds only the 15-minute
access token. The sign-in ends after 30 days without a visit, after 180 days
at most, on Sign out, or when the session is revoked. It needs HTTPS.

Moderation (reports, hidden content, appeals, shared scans, sanctions, image
bans, the audit log, roles) and, for admins, operations (status, error
reports, limits, training data, usage, plan grants) all live there. There is
no command-line moderation tool.

### 8.3 Staff roles

An admin is created only on the host; admins then grant expert and moderator
roles from the panel.

```bash
dc exec prod-account-api python manage_roles.py list
dc exec prod-account-api python manage_roles.py grant --nickname Fern --role admin
dc exec prod-account-api python manage_roles.py revoke --nickname Fern --role admin
```

### 8.4 Stuck account deletion alert

A deleted member's public content is removed by a queued job before the
private rows are erased. A job that keeps failing leaves that content public,
so a timer checks both queues every 15 minutes and messages Telegram (counts
and error codes only).

```bash
install -m 0755 deploy/alerts/pd-deletion-check.sh /usr/local/sbin/pd-deletion-check
install -m 0644 deploy/alerts/pd-deletion-check.service deploy/alerts/pd-deletion-check.timer \
    /etc/systemd/system/
install -d -m 0700 /etc/pd-alerts
# /etc/pd-alerts/telegram.env, mode 0600: TELEGRAM_BOT_TOKEN=... and TELEGRAM_CHAT_ID=...
systemctl daemon-reload && systemctl enable --now pd-deletion-check.timer
/usr/local/sbin/pd-deletion-check       # prints "ok: no stuck deletion jobs"
```

A host that keeps the checkout or the env file elsewhere sets `PD_COMPOSE_FILE`
and `PD_ENV_FILE` in `telegram.env`.

### 8.5 Data and backups

| What | Where |
|---|---|
| App state: community, training samples, error reports, usage totals, caches, logs | `PROD_APP_DATA_DIR` (`/var/lib/plantdiseases`) |
| Accounts | volume `<prefix>_postgres` |
| Signing key, encryption key | volume `<prefix>_account_keys` |
| Internal service token | volume `<prefix>_internal_token` |

There is no backup job (owner's decision). Losing the account keys volume
signs every member out and makes the stored encrypted values (email
addresses, device tokens) unreadable. `docker compose down -v` deletes the
three volumes: never run it on the production stack.

### 8.6 Live scan: opening and closing it

Live scan ships closed: only staff admins may use it. The server decides, and
the apps follow what `/api/capabilities` says, so opening and closing need no
app release. Opening it is the owner's decision.

**Check first**

1. The closed test is done and its numbers are accepted
   ([live scan §4.7](../docs/LIVE_SCAN.md), [audit](../docs/LIVE_SCAN_AUDIT.md)).
2. `curl -s https://<public host>/api/capabilities` has
   `"live_scan":{"available":true,"access":"admin","coreml":true}`. If `available`
   is false, the bundle has no valid `live/` group (§4) or the server does not run
   Gamma. If `coreml` is false, `LIVE_COREML_DIR` is not set or its packs do not
   belong to this bundle (§4), and iPhones will not show the entry when you open.
   To see which pack it is, ask `/api/aqua/coreml/manifest` (public) and
   `/api/live/coreml/manifest` (with a staff admin's token until live scan is open):
   the refused one answers `{"available":false}`.
3. The account API is from the same commit and knows the `live_scan` allowance
   (§6). A staff admin has finished a scan on the public host on both phone
   systems, and the leaves arrived one after another, not all at once. All at
   once means nginx holds the stream back (§7).
4. The app versions in the stores and the hosted `privacy.html` (§7) describe
   live scan.
5. The host has room. A scan is up to 24 Gamma analyses (eight leaves from three sides), and up to two
   Frontier ones when Frontier is on, on the one worker (`INFER_WORKERS`) that
   photo scans use too. They take turns photo by photo, but each scan keeps one
   of the four places (`INFER_MAX_INFLIGHT`, at most two for one address) until
   it is judged, 75 seconds at most, and with all four taken every new scan
   answers 503. Each scan also spends one PlantNet lookup of the day's budget.
6. The daily cap of one public address is raised (`PROD_LIVE_DAILY_QUOTA`). It
   counts requests, two for each scan, guests and members together, so the
   default of 60 is 30 scans for everyone behind one mobile carrier or office
   address, and only two days' worth of one Pro member. 300 is 150 scans.

**Open**

```bash
# in the env file: PROD_LIVE_SCAN_ACCESS=all and PROD_LIVE_DAILY_QUOTA=300
dc up -d prod-app-api
curl -s https://<public host>/api/capabilities | grep -o '"live_scan":{[^}]*}'
```

The answer must say `"access":"all"`, and `"coreml":true` for iPhones. Any other word
in the env file leaves live scan closed and logs a warning.

Allowances:

- **Guests:** 1 scan a day for one public address, not for one phone. Behind a
  mobile carrier's shared address the first guest of the day uses it up and the
  others are asked to sign in. The number is a code default: to change it, add
  `GUEST_LIVE_SCAN_DAILY_QUOTA` to the `environment:` block of `prod-app-api`.
- **Members:** by plan, `live_scan` in the `ENTITLEMENT_*` lines of
  `deploy/compose.yml`.
- **One address:** the cap of step 6, on top of both. A retry of a scan and a
  scan refused for its allowance do not count.

For the first days watch the status page of the staff panel, the 503 answers of
`/api/live/confirm` in `dc logs prod-app-api`, and its `Live pass job failed`
lines: a scan that runs out of time has already been answered with 200, so only
the line shows it. `Daily live quota reached` lines mean the cap of step 6 is
too low for the traffic.

**Close**

Remove the line (or set `admin`) and run `dc up -d prod-app-api` again. Guests
and members are refused from that moment and the apps take the entry away.
Scans already saved on phones stay there.

Both restart the app API. A scan being judged at that moment is lost with its
unit, because answers are kept in memory only, so pick a quiet hour.

**Tuning.** `PROD_LIVE_TRACK_TEMPERATURE` softens (above 1) or sharpens (below 1)
what the phones think of a leaf before the server has judged it. Take the value
from the last cell of `server/train_notebook.ipynb` (§7b), which fits it on labelled
passes and says whether to use it ([audit](../docs/LIVE_SCAN_AUDIT.md)). It is
also read at start and reaches the phones with the next detector check.

**Reports.** The phones of staff admins send a report of every finished live scan by
themselves: timings, votes and answers, no photo and no account
([live scan §4.6](../docs/LIVE_SCAN.md)). They are in `/data/live_reports`
(`LIVE_REPORT_DIR`), one JSON file per scan, the newest 2,000 for at most 180 days.
Delete the directory's files at any time, nothing else reads them.

## 9. Local mock stack

For development on one machine: PostgreSQL, mock sign-in providers and a
weight-free pipeline. Synthetic data only, never a production fallback.

```bash
cd deploy/local
cp env.example .env
docker compose up -d --build
python check_integration.py --account-url http://127.0.0.1:18001 \
    --app-url http://127.0.0.1:18000 --image ../../server/static/guide/healthy.png
docker compose down -v
```

`check_integration.py` (needs `requests`) signs two mock members up, shares a
scan, checks that a guest write is refused, deletes the account and checks
that its content is gone. An app build for this stack:

```bash
cd android && ./gradlew :app:assembleDebug -PAPP_API_BASE_URL=http://10.0.2.2:18000/ \
    -PACCOUNT_API_BASE_URL=http://10.0.2.2:18001/ -PACCOUNT_REAL_OAUTH=false
```

## 10. Android release

Every build targets the production server: the endpoints are fixed in
`android/app/build.gradle.kts` and there is no in-app override or staging
variant. Only a local mock-stack build overrides them (§9).

### 10.1 Signing

The release keystore lives on the owner's machine, in an offline backup and in
four repository secrets (`RELEASE_KEYSTORE_BASE64`, `RELEASE_STORE_PASSWORD`,
`RELEASE_KEY_ALIAS`, `RELEASE_KEY_PASSWORD`), never in Git. The permanent
certificate SHA-256 is
`ef9563c5db397924c1f81239b9ed5fa1e9b233f034ce10eb75f16efd36a26367`: it is the
fingerprint registered with Yandex for `com.plantdiseases.app`, and CI fails a
build whose APK carries another one. To sign on the owner's machine instead,
put `RELEASE_STORE_FILE` and the three values in `~/.gradle/gradle.properties`.

### 10.2 FCM client values

`FCM_APP_ID`, `FCM_API_KEY`, `FCM_PROJECT_ID`, `FCM_SENDER_ID` (from the
Firebase project's `google-services.json`: `mobilesdk_app_id`,
`api_key[0].current_key`, `project_id`, `project_number`) are passed to the CI
Gradle step from repository secrets of the same names. They ship inside every
APK and are not secret: restrict the Android API key in Google Cloud Console
to the package and signing certificate. Without them the app builds and push
stays dormant. The server-side key is §5.3 and must belong to the same
Firebase project.

### 10.3 The signed CI build

Every push to a CI branch that touches Android runs lint, the unit tests and
`assembleRelease`, signs with the permanent key, verifies the certificate with
`apksigner` and uploads the bare APK as the `app-release.apk` artifact (kept 7
days). To ship, take the artifact of the green run of the exact commit and
keep its SHA-256 with the release record. Every branch in the workflow's
trigger list builds with the key, so keep that list to branches the owner
controls.

Email sign-in is compiled in by default; `-PEMAIL_PASSWORD_AUTH_ENABLED=false`
builds without it. Checkout is closed in the app, and the app has no store payment
SDK, so a build takes no RuStore Console ids.

### 10.4 RuStore updates

Publish an APK with a higher `versionCode`, signed with the same key, in the
[RuStore Console](https://console.rustore.ru). The in-app update flow works
only on a device where the app was installed from RuStore.

## 11. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| App container restarts, log shows `BundleLoadError`, `DetectorLoadError` or `ClassifierLoadError` | Missing file, changed bytes, mixed runs or a class list that does not match the classifier | Extract one complete notebook archive into a fresh directory and run the verifier (§3, step 7). Never repair a manifest by hand. |
| `/api/health` stays 503 | Models still loading, or the load failed | `dc logs prod-app-api` |
| App container restarts, log shows a permission error under `/data` | The state directory is not owned by uid 10001 | `chown -R 10001:10001 /var/lib/plantdiseases` |
| `Secret file is unavailable or unsafe; disabling integration` | Key file missing, not mode 0400, or owned by another uid | §5 |
| Chat answers `available:false` although `llm.key` exists | The gateway is not reachable from the container, or its key auth is off | §5.1. From the container: `dc exec prod-app-api python -c "import urllib.request,os; urllib.request.urlopen(os.environ['LLM_BASE_URL'].rstrip('/')+'/models', timeout=5)"`. `HTTP Error 401` means the gateway is reachable and wants the key; a timeout or `Connection refused` means it is not listening on the edge gateway address. |
| `Push delivery is off: FCM_SERVICE_ACCOUNT_FILE rejected` | Key file missing or unsafe | §5.3 |
| Everyone gets 429 at once | `PROD_TRUSTED_PROXIES` is not the address the containers see nginx under | §7 |
| A prompt or model change shows no effect | Server-side answer cache (7 to 30 days) and the app's own (7 days) | Delete the matching directory under `<data dir>/ai_cache` |
| The on-device model never downloads | The bundle has no `aqua/` files | `curl /api/aqua/manifest`; deploy a `combined` bundle |
| App container killed and restarted under load | Memory cap reached | Raise `PROD_APP_MEMORY` in the env file |
| `switch.sh` says the site file has an unexpected shape | It expects exactly one loopback `proxy_pass` and one `location /` in the site file | Edit the site by hand as in §7 |
