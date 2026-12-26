#!/usr/bin/env bash
# Put back the nginx configuration saved by switch.sh (default: the newest
# save) and reload. This only moves traffic: whatever answered on the old port
# must be running again for the site to work (deploy/README.md, "Going back").
set -euo pipefail
BK=${1:-$(ls -d /var/backups/pd-account-prod/nginx-pre-switch-* | sort | tail -1)}
[ -f "$BK/site.conf" ] && [ -f "$BK/site.path" ] || { echo "no saved site config in $BK" >&2; exit 1; }
SITE=$(cat "$BK/site.path")
SNIPPET=/etc/nginx/snippets/pd-account-prod.conf
ZONES=/etc/nginx/conf.d/pd-account-prod-zones.conf
cp -a "$BK/site.conf" "$SITE"
if [ -f "$BK/snippet.conf" ]; then cp -a "$BK/snippet.conf" "$SNIPPET"; else rm -f "$SNIPPET"; fi
if [ -f "$BK/zones.conf" ]; then cp -a "$BK/zones.conf" "$ZONES"; else rm -f "$ZONES"; fi
nginx -t && systemctl reload nginx
echo "nginx configuration restored from $BK"
