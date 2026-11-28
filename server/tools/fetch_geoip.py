"""Download the current MaxMind GeoLite2-City database for the usage geo totals.

Offline operator helper; the server never imports it (docs/USAGE_METRICS.md
§4, DEPLOYMENT.md). Usage, from anywhere::

    MAXMIND_ACCOUNT_ID=... MAXMIND_LICENSE_KEY=... \
        python server/tools/fetch_geoip.py /var/lib/plantdiseases/GeoLite2-City.mmdb

The account id and license key are read from those two environment variables
only (never ``config.json``, never a command-line argument) and are never
printed or logged. The archive is downloaded into memory, only its
``GeoLite2-City.mmdb`` member is read (no path from the archive is ever used
to write a file), the database is opened to prove it is a GeoLite2-City MMDB,
and the target is replaced atomically, so the running server (which reopens
the file when it changes) never sees a partial file.

The GeoLite2 EULA requires replacing the file when MaxMind publishes an
update (weekly: run this from a timer) and deleting old copies within 30
days; this helper keeps no copy besides the target.
"""

from __future__ import annotations

import argparse
import base64
import io
import os
import sys
import tarfile
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

DOWNLOAD_URL = (
    "https://download.maxmind.com/geoip/databases/GeoLite2-City/download?suffix=tar.gz"
)
MEMBER_NAME = "GeoLite2-City.mmdb"
EXPECTED_DATABASE_TYPE = "GeoLite2-City"
MAX_ARCHIVE_BYTES = 200 * 1024 * 1024
MAX_DATABASE_BYTES = 300 * 1024 * 1024
TIMEOUT_SECONDS = 120.0


class FetchError(RuntimeError):
    """The database could not be fetched or did not check out. Never holds a secret."""


def credentials(environ: dict[str, str] | None = None) -> tuple[str, str]:
    env = os.environ if environ is None else environ
    account = (env.get("MAXMIND_ACCOUNT_ID") or "").strip()
    key = (env.get("MAXMIND_LICENSE_KEY") or "").strip()
    if not account or not key:
        raise FetchError("set MAXMIND_ACCOUNT_ID and MAXMIND_LICENSE_KEY in the environment")
    return account, key


def download(account: str, key: str, *, url: str = DOWNLOAD_URL) -> bytes:
    """The archive bytes. Basic auth; MaxMind redirects to a signed storage URL."""
    token = base64.b64encode(f"{account}:{key}".encode()).decode("ascii")
    request = urllib.request.Request(url, headers={"User-Agent": "plantdiseases-fetch-geoip"})
    # Not forwarded on the redirect: the credentials go to MaxMind only.
    request.add_unredirected_header("Authorization", f"Basic {token}")
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as response:
            data = response.read(MAX_ARCHIVE_BYTES + 1)
    except urllib.error.HTTPError as exc:
        raise FetchError(f"download refused (HTTP {exc.code})") from None
    except (OSError, urllib.error.URLError):
        raise FetchError("download failed") from None
    if len(data) > MAX_ARCHIVE_BYTES:
        raise FetchError("archive is larger than expected")
    return data


def extract_database(archive: bytes) -> bytes:
    """The bytes of the single ``GeoLite2-City.mmdb`` regular file in the archive.

    Members are only read, never extracted to disk, so no name in the archive
    (absolute, ``..``, a link) can make anything be written anywhere. A
    candidate must be a regular file whose path, cleaned of a top-level
    ``GeoLite2-City_<date>/`` directory, is exactly the database name.
    """
    try:
        bundle = tarfile.open(fileobj=io.BytesIO(archive), mode="r:gz")
    except (tarfile.TarError, OSError, EOFError):
        raise FetchError("the archive is not a gzip tarball") from None
    found: list[tarfile.TarInfo] = []
    with bundle:
        try:
            members = bundle.getmembers()
        except (tarfile.TarError, OSError, EOFError):
            raise FetchError("the archive is damaged") from None
        for member in members:
            parts = member.name.replace("\\", "/").split("/")
            if member.name.startswith(("/", "\\")) or ".." in parts:
                continue
            parts = [part for part in parts if part not in ("", ".")]
            if not parts or parts[-1] != MEMBER_NAME or len(parts) > 2:
                continue
            if not member.isreg():
                continue
            found.append(member)
        if len(found) != 1:
            raise FetchError(f"expected exactly one {MEMBER_NAME} in the archive")
        member = found[0]
        if member.size > MAX_DATABASE_BYTES:
            raise FetchError("the database is larger than expected")
        handle = bundle.extractfile(member)
        if handle is None:
            raise FetchError("the database member could not be read")
        with handle:
            data = handle.read(MAX_DATABASE_BYTES + 1)
    if len(data) > MAX_DATABASE_BYTES:
        raise FetchError("the database is larger than expected")
    return data


def verify(path: Path) -> str:
    """Open the file as an MMDB; returns its database type or raises."""
    try:
        import maxminddb

        with maxminddb.open_database(str(path)) as reader:
            database_type = str(reader.metadata().database_type)
    except Exception:  # noqa: BLE001 - any failure means "not a usable database"
        raise FetchError("the downloaded file is not a readable MMDB database") from None
    if database_type != EXPECTED_DATABASE_TYPE:
        raise FetchError(f"expected a {EXPECTED_DATABASE_TYPE} database, got {database_type[:40]}")
    return database_type


def install(data: bytes, target: Path) -> str:
    """Write ``data`` next to ``target``, verify it, and rename it into place."""
    target = target.expanduser()
    target.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=".geolite2-", suffix=".mmdb.tmp", dir=target.parent
    )
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temporary, 0o644)
        database_type = verify(temporary)
        os.replace(temporary, target)
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise
    return database_type


def fetch(target: Path, *, environ: dict[str, str] | None = None) -> str:
    account, key = credentials(environ)
    return install(extract_database(download(account, key)), target)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("target", type=Path, help="where to write GeoLite2-City.mmdb")
    args = parser.parse_args(argv)
    try:
        database_type = fetch(args.target)
    except FetchError as exc:
        print(f"fetch_geoip: {exc}", file=sys.stderr)
        return 1
    print(f"fetch_geoip: installed {database_type} at {args.target}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
