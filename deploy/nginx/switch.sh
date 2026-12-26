#!/usr/bin/env bash
# Point https://<host>/ at the app API container and make sure /id/ reaches the
# account API container. Run it as root after `docker compose up -d` shows both
# healthy (deploy/README.md).
#
#   switch.sh <public host> [app port] [account port]
#
# It saves the nginx configuration, edits the site file, tests the result
# through nginx and puts the saved configuration back if any test fails.
# Safe to run again: a site that already points at the containers is only tested.
set -euo pipefail
HOST=${1:?usage: switch.sh <public host> [app port] [account port]}
APP_PORT=${2:-18200}
ACCOUNT_PORT=${3:-18201}
HERE=$(cd "$(dirname "$0")" && pwd)
SITE=${PD_NGINX_SITE:-/etc/nginx/sites-available/plantdiseases.conf}
SNIPPET=/etc/nginx/snippets/pd-account-prod.conf
ZONES=/etc/nginx/conf.d/pd-account-prod-zones.conf
BK=/var/backups/pd-account-prod/nginx-pre-switch-$(date -u +%Y%m%dT%H%M%SZ)

[ -f "$SITE" ] || { echo "no site file at $SITE (set PD_NGINX_SITE)" >&2; exit 1; }
grep -q "127.0.0.1:${ACCOUNT_PORT}/" "$HERE/pd-account-prod.conf" \
    || { echo "pd-account-prod.conf proxies to another account port than ${ACCOUNT_PORT}" >&2; exit 1; }
curl -fsS -m 8 "http://127.0.0.1:${APP_PORT}/api/health" >/dev/null
curl -fsS -m 8 "http://127.0.0.1:${ACCOUNT_PORT}/ready" >/dev/null
nginx -t

install -d -m 0700 "$BK"
cp -a "$SITE" "$BK/site.conf"
printf '%s\n' "$SITE" > "$BK/site.path"
[ ! -f "$SNIPPET" ] || cp -a "$SNIPPET" "$BK/snippet.conf"
[ ! -f "$ZONES" ] || cp -a "$ZONES" "$BK/zones.conf"

fail() { echo "FAILED: $1, putting the saved nginx configuration back" >&2; "$HERE/rollback.sh" "$BK"; exit 1; }

install -D -m 0644 "$HERE/pd-account-prod.conf" "$SNIPPET"
install -D -m 0644 "$HERE/pd-account-prod-zones.conf" "$ZONES"
python3 "$HERE/edit_site.py" "$SITE" "$APP_PORT" "$SNIPPET" || fail "the site file has an unexpected shape (edit it by hand)"
nginx -t || fail "nginx -t"
systemctl reload nginx

R=(--resolve "${HOST}:443:127.0.0.1" -s -m 20)
code() { curl "${R[@]}" -o /dev/null -w '%{http_code}' "$@"; }
[ "$(code "https://${HOST}/api/health")" = 200 ] || fail "/api/health"
[ "$(code -F "image=@${HERE}/../../server/static/guide/healthy.png" "https://${HOST}/api/analyze")" = 200 ] || fail "/api/analyze"
[ "$(code -X POST "https://${HOST}/api/internal/account-deletions")" = 404 ] || fail "an internal app route is reachable from outside"
[ "$(code -X POST "https://${HOST}/id/v1/internal/auth/verify")" = 404 ] || fail "an internal account route is reachable from outside"
[ "$(code "https://${HOST}/id/ready")" = 200 ] || fail "/id/ready"
curl "${R[@]}" "https://${HOST}/id/.well-known/jwks.json" | grep -q '"keys"' || fail "/id/.well-known/jwks.json"
echo "SWITCHED: / goes to 127.0.0.1:${APP_PORT}, /id/ to 127.0.0.1:${ACCOUNT_PORT}."
echo "Saved configuration: $BK (undo: $HERE/rollback.sh)"
