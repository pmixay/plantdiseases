"""Point the site's ``location /`` at the app API container (used by switch.sh).

    edit_site.py <site file> <app port> <account snippet path>

Makes three changes, each only when it is missing, and writes nothing unless
the file has exactly the expected shape:

* the one loopback ``proxy_pass`` of the site goes to the app port;
* the internal service token header is cleared before the request is proxied;
* the account snippet is included ahead of ``location /``.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

PROXY = re.compile(r"^(?P<indent>[ \t]*)proxy_pass[ \t]+http://127\.0\.0\.1:(?P<port>\d+);[ \t]*$", re.M)
LOCATION = re.compile(r"^(?P<indent>[ \t]*)location[ \t]+/[ \t]*\{[ \t]*$", re.M)
TOKEN_HEADER = 'proxy_set_header X-Internal-Service-Token "";'


def edit(text: str, app_port: str, snippet: str) -> str:
    proxies = list(PROXY.finditer(text))
    locations = list(LOCATION.finditer(text))
    if len(proxies) != 1 or len(locations) != 1:
        raise ValueError(
            f"expected one loopback proxy_pass and one 'location /', "
            f"found {len(proxies)} and {len(locations)}"
        )
    proxy = proxies[0]
    line = f"{proxy['indent']}proxy_pass http://127.0.0.1:{app_port};"
    if TOKEN_HEADER not in text:
        line += f"\n{proxy['indent']}{TOKEN_HEADER}"
    text = text[: proxy.start()] + line + text[proxy.end():]
    include = f"include {snippet};"
    if include not in text:
        location = LOCATION.search(text)
        assert location is not None
        text = (
            text[: location.start()]
            + f"{location['indent']}{include}\n"
            + text[location.start():]
        )
    return text


def main() -> int:
    if len(sys.argv) != 4 or not sys.argv[2].isdigit():
        print(__doc__, file=sys.stderr)
        return 2
    path = Path(sys.argv[1])
    before = path.read_text(encoding="utf-8")
    try:
        after = edit(before, sys.argv[2], sys.argv[3])
    except ValueError as exc:
        print(f"{path}: {exc}", file=sys.stderr)
        return 1
    if after == before:
        print("site file already points at the containers")
        return 0
    path.write_text(after, encoding="utf-8")
    print("site file updated")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
