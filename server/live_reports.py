"""Session reports of finished live scans, sent by the phones of staff admins.

A report holds measurements and no photo: timings, how many photos each leaf
got, the phone's votes and the server's answers. The people who tune the scan
read the files on the host (``tools/audit_live_scan.py``). Nothing about the
account that sent one is kept. One file per pass, so a repeated upload replaces
the first, and old files go by age and by number.
"""

from __future__ import annotations

import json
import logging
import os
import tempfile
import time
from datetime import UTC, datetime
from pathlib import Path

MAX_BYTES = 256 * 1024
MAX_FILES = 2000
KEEP_SECONDS = 180 * 24 * 60 * 60
# Fields every report has had since the first build. Anything else is not a report.
_REQUIRED = frozenset({"device_model", "elapsed_ms", "frames", "tracks"})

logger = logging.getLogger("plantdiseases")


class InvalidReport(ValueError):
    """The body is not a session report."""


def _no_constant(name: str) -> None:
    raise ValueError(f"{name} is not JSON")


def parse(body: bytes) -> dict:
    if not 0 < len(body) <= MAX_BYTES:
        raise InvalidReport
    try:
        report = json.loads(body, parse_constant=_no_constant)
    except (ValueError, RecursionError) as exc:
        raise InvalidReport from exc
    if not isinstance(report, dict) or not report.keys() >= _REQUIRED or not isinstance(report["tracks"], list):
        raise InvalidReport
    return report


def store(directory: Path, pass_id: str, platform: str, report: dict) -> None:
    """Write the report as ``<pass id>.json``. Raises ``OSError`` when it cannot."""
    directory.mkdir(parents=True, exist_ok=True)
    record = {
        "pass_id": pass_id,
        "platform": platform,
        "received_at": datetime.now(UTC).isoformat(timespec="seconds"),
        "report": report,
    }
    handle, name = tempfile.mkstemp(dir=directory, prefix=".", suffix=".tmp")
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as file:
            json.dump(record, file, ensure_ascii=False, separators=(",", ":"))
        os.replace(name, directory / f"{pass_id}.json")
    except BaseException:
        Path(name).unlink(missing_ok=True)
        raise
    _prune(directory)


def _prune(directory: Path) -> None:
    files = sorted(
        ((path.stat().st_mtime, path) for path in directory.glob("*.json")), reverse=True,
    )
    oldest = time.time() - KEEP_SECONDS
    for position, (changed, path) in enumerate(files):
        if position >= MAX_FILES or changed < oldest:
            path.unlink(missing_ok=True)
