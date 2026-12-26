"""Test helper: put a shared scan straight into the community store."""

from __future__ import annotations

import time

import community
import community_scans
from countries import to_iso_alpha2


def seed_scan(
    *,
    scan_id: str,
    account_actor_id: str,
    country: str,
    region: str = "",
    city: str | None = None,
    lat: float | None = None,
    lon: float | None = None,
    disease: str,
    confidence: float | None = None,
    species: str | None = None,
    species_score: float | None = None,
    image_bytes: bytes | None = None,
    locale: str | None = None,
    nickname: str | None = None,
    author_id: str | None = None,
) -> int:
    """Insert one shared-scan row with the given values. Returns the row id.

    The server only publishes scans it analysed itself (an analysis token and
    the exact image, ``community_scans.record_analysis_scan``). Tests that
    need a scan in the store with a chosen disease, species or place write it
    here instead.
    """
    community.init_db()
    actor_id = community._actor(account_actor_id)
    now = int(time.time())
    # Same ISO alpha-2 bucket as the server's own write.
    country = to_iso_alpha2(country)
    region_value = region or ""
    species_lower = species.lower() if species else None
    with community._write_lock, community._connect() as conn:
        if community._actor_is_deleted(conn, actor_id):
            raise ValueError("deleted account actor")
        # One row per scan id, as in the server's write.
        existing = conn.execute(
            "SELECT id FROM community_scans WHERE scan_id = ? LIMIT 1",
            (scan_id,),
        ).fetchone()
        if existing:
            if author_id:
                conn.execute(
                    "UPDATE community_scans SET author_id = COALESCE(author_id, ?) "
                    "WHERE id = ?",
                    (author_id, int(existing[0])),
                )
            return int(existing[0])
        thumb_path = community_scans._save_thumbnail(scan_id, image_bytes) if image_bytes else None
        cur = conn.execute(
            "INSERT INTO community_scans ("
            "  scan_id, account_actor_id, country, region, city, lat, lon, "
            "  disease, confidence, "
            "  species, species_lower, species_score, thumb_path, locale, "
            "  nickname, author_id, client_ip_hash, public_id, created_at"
            ") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (
                scan_id,
                actor_id,
                country,
                region_value,
                city,
                lat,
                lon,
                disease,
                confidence,
                species,
                species_lower,
                species_score,
                thumb_path,
                locale,
                (nickname or None),
                author_id,
                None,
                community.public_scan_token(scan_id),
                now,
            ),
        )
        return int(cur.lastrowid or 0)
