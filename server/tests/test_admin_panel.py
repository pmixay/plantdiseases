"""The staff panel: served safely, and only calls routes that exist."""

from __future__ import annotations

import re
from pathlib import Path

import pytest

import routes_admin_panel

PANEL = Path(routes_admin_panel.PANEL_DIR)
SOURCE_DIR = PANEL.parent / "admin_web"
SOURCES = {
    path.relative_to(SOURCE_DIR).as_posix(): path.read_text(encoding="utf-8")
    for path in sorted((SOURCE_DIR / "src").rglob("*"))
    if path.suffix in {".ts", ".tsx", ".css"}
}
SOURCES["index.html"] = (SOURCE_DIR / "index.html").read_text(encoding="utf-8")
CODE = {name: text for name, text in SOURCES.items() if name.endswith((".ts", ".tsx"))}
INDEX = (PANEL / "index.html").read_text(encoding="utf-8")
ACCOUNT_ROUTES = (
    Path(__file__).resolve().parents[2] / "account-server" / "app" / "api" / "routes.py"
).read_text(encoding="utf-8")


def _built(folder: str, suffix: str) -> str:
    names = sorted(path.name for path in (PANEL / folder).glob(f"*{suffix}"))
    assert names, (folder, suffix)
    return names[0]


def test_page_is_served_with_a_strict_policy(client):
    page = client.get("/admin/")
    assert page.status_code == 200
    assert page.headers["content-type"].startswith("text/html")
    assert page.headers["cache-control"] == "no-store"
    policy = page.headers["content-security-policy"]
    directives = dict(part.strip().split(" ", 1) for part in policy.split(";"))
    assert directives == {
        "default-src": "'none'",
        "script-src": "'self'",
        "style-src": "'self'",
        "font-src": "'self'",
        "img-src": "'self' data:",
        "connect-src": "'self'",
        "form-action": "'none'",
        "base-uri": "'none'",
        "frame-ancestors": "'none'",
    }
    assert page.headers["x-frame-options"] == "DENY"
    assert page.headers["x-content-type-options"] == "nosniff"
    assert page.headers["referrer-policy"] == "no-referrer"


def test_page_has_no_inline_code_and_loads_only_built_files(client):
    page = client.get("/admin/").text
    # Every script is a file: the policy forbids inline code and inline style.
    scripts = re.findall(r"<script\b[^>]*>", page)
    assert scripts and all('src="' in tag for tag in scripts)
    assert len(re.findall(r"<script\b[^>]*>\s*</script>", page)) == len(scripts)
    assert "<style" not in page and "style=" not in page
    assert not re.search(r"\son[a-z]+=", page)
    links = re.findall(r'(?:src|href)="([^"]+)"', page)
    assert links
    for link in links:
        assert link.startswith("/admin/assets/"), link
        assert client.get(link).status_code == 200, link


def test_bare_path_redirects_and_assets_have_their_types(client):
    redirect = client.get("/admin", follow_redirects=False)
    assert redirect.status_code == 308
    assert redirect.headers["location"] == "/admin/"
    expected = {
        ("assets", ".js"): "text/javascript",
        ("assets", ".css"): "text/css",
        ("assets", ".svg"): "image/svg+xml",
        ("fonts", ".woff2"): "font/woff2",
    }
    for (folder, suffix), media_type in expected.items():
        reply = client.get(f"/admin/{folder}/{_built(folder, suffix)}")
        assert reply.status_code == 200
        assert reply.headers["content-type"].startswith(media_type)
        assert reply.headers["content-security-policy"]
        assert reply.headers["x-content-type-options"] == "nosniff"
    hashed = client.get(f"/admin/assets/{_built('assets', '.js')}")
    assert "immutable" in hashed.headers["cache-control"]
    font = client.get("/admin/fonts/montserrat-var.woff2")
    assert font.status_code == 200 and "immutable" not in font.headers["cache-control"]


@pytest.mark.parametrize(
    "name",
    [
        "index.html",
        "index.html.bak",
        "main.py",
        "admin.js",
        "admin.css",
        "..%2Fmain.py",
        "assets",
        "assets/",
        "assets/missing-0000.js",
        "assets/..%2Findex.html",
        "assets/..%2F..%2Fmain.py",
        "assets/%2e%2e/%2e%2e/config.py",
        "assets/.hidden.js",
        "assets/sub/file.js",
        "fonts/README.md",
        "fonts/Montserrat-OFL.txt",
        "fonts/..%2Fassets",
        "fonts/%2Fetc%2Fpasswd",
        "src/main.tsx",
    ],
)
def test_only_the_built_files_are_served(client, name):
    reply = client.get(f"/admin/{name}")
    assert reply.status_code == 404
    assert reply.headers["content-security-policy"]


def test_asset_lookup_refuses_anything_outside_its_folder(tmp_path, monkeypatch):
    panel = tmp_path / "panel"
    (panel / "assets").mkdir(parents=True)
    (panel / "assets" / "app-1.js").write_text("1", encoding="utf-8")
    (panel / "assets" / "notes.txt").write_text("1", encoding="utf-8")
    (tmp_path / "secret.js").write_text("1", encoding="utf-8")
    (panel / "assets" / "link.js").symlink_to(tmp_path / "secret.js")
    monkeypatch.setattr(routes_admin_panel, "PANEL_DIR", panel)
    assert routes_admin_panel._asset("assets", "app-1.js") == (panel / "assets" / "app-1.js").resolve()
    for folder, name in [
        ("assets", "notes.txt"),
        ("assets", "link.js"),
        ("assets", "../secret.js"),
        ("assets", ".."),
        ("assets", ""),
        ("fonts", "app-1.js"),
        ("..", "secret.js"),
        ("", "app-1.js"),
    ]:
        assert routes_admin_panel._asset(folder, name) is None, (folder, name)


def test_config_says_when_the_panel_is_not_set_up(client, monkeypatch):
    unset = client.get("/admin/config.json")
    assert unset.json() == {"available": False, "yandex_client_id": None, "account_base_path": "/id"}
    assert unset.headers["cache-control"] == "no-store"
    monkeypatch.setattr(routes_admin_panel, "YANDEX_CLIENT_ID", "yandex-app-id")
    assert client.get("/admin/config.json").json()["yandex_client_id"] == "yandex-app-id"


def test_source_never_builds_html_or_code_from_strings():
    sinks = (
        "innerHTML",
        "outerHTML",
        "insertAdjacentHTML",
        "dangerouslySetInnerHTML",
        "document.write",
        "eval(",
        "new Function",
        "srcdoc",
    )
    assert len(CODE) > 20
    for name, text in CODE.items():
        for sink in sinks:
            assert sink not in text, (name, sink)
    assert "<script" not in "".join(text for name, text in SOURCES.items() if name != "index.html")


def _api_literals() -> set[str]:
    """Every "/community/..." and "/admin/..." path the source spells out.

    A ``${...}`` in a template literal stands for one path segment.
    """
    found: set[str] = set()
    for text in CODE.values():
        for literal in re.findall(r"[\"'`](/(?:community|admin)/[^\"'`\s?]*)", text):
            found.add(re.sub(r"\$\{[^}]*\}", "{}", literal))
    return found


def test_source_calls_only_routes_that_exist(client):
    from main import app

    # Every staff route is in the schema.
    templates = set(app.openapi()["paths"])
    patterns = [
        re.compile("^" + re.sub(r"\\\{[^}]+\\\}", "[^/]+", re.escape(path)) + "$")
        for path in templates
    ]
    called = _api_literals()
    assert len([path for path in called if path.startswith("/community/")]) >= 14
    assert len([path for path in called if path.startswith("/admin/")]) >= 8
    for literal in sorted(called):
        path = "/api" + literal
        if path.endswith("/"):
            # The source appends an id here: some route must take one next.
            assert any(t.startswith(path + "{") for t in templates), literal
        else:
            assert any(p.match(path.replace("{}", "x")) for p in patterns), literal
    client_code = CODE["src/api/http.ts"]
    for path in ("/v1/auth/web/yandex/exchange", "/v1/auth/web/refresh", "/v1/auth/web/logout"):
        assert f'"{path}"' in client_code and f'"{path}"' in ACCOUNT_ROUTES


def test_built_bundle_carries_the_source_routes():
    """A source change without a rebuild leaves the committed bundle behind."""
    bundle = (PANEL / "assets" / _built("assets", ".js")).read_text(encoding="utf-8")
    for literal in _api_literals():
        for piece in literal.split("{}"):
            assert piece in bundle, literal
    assert "Sign in with Yandex ID" in bundle and "PD panel" in bundle


def test_panel_is_english_with_plain_punctuation():
    texts = dict(SOURCES)
    texts["built index.html"] = INDEX
    for name, text in texts.items():
        for mark in ("—", "–", "·", "…"):
            assert mark not in text, (name, mark)
        assert not re.search("[Ѐ-ӿ]", text), name
    assert 'lang="en"' in INDEX


def test_session_and_requests_keep_their_guards():
    client_code = CODE["src/api/http.ts"]
    # The refresh token lives in the account service's HttpOnly cookie: the
    # page never holds it, and only the one call to the account service's
    # browser-session routes lets a cookie ride along, to this origin alone.
    assert "refresh_token" not in client_code
    assert client_code.count('credentials: "same-origin"') == 1
    assert 'credentials: "include"' not in client_code
    for name, text in CODE.items():
        cookie_calls = text.count('credentials: "same-origin"') if name == "src/api/http.ts" else 0
        assert text.count("fetch(") == text.count('credentials: "omit"') + cookie_calls, name
        assert "document.cookie" not in text, name
    # Tabs take turns rotating the cookie, and a lost reply is replayed.
    assert "navigator.locks" in client_code and "KEY_ROTATION" in client_code
    signin = CODE["src/api/signin.ts"]
    assert "replaceState" in signin and 'params.get("state") !== expected' in signin
