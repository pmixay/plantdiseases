"""Shared fixtures for the server test suite.

The server module imports (`main`, `pipeline`, ...) use top-level imports
that expect the `server/` directory to be on ``sys.path``, so we prepend
it here before any test collects. We also disable the rate limiter at
process level (it is exercised explicitly in ``test_middleware.py``).

The production server is fail-fast: it refuses to start without trained
weights. Tests would never have weights available, so we substitute a
``FakePipeline`` that mirrors the real pipeline's response shape using
deterministic dummy probabilities. The fake honours the canonical class
list so all contract tests still bite.
"""

from __future__ import annotations

import base64
import io
import json
import os
import shutil
import sys
import tempfile
import uuid
from pathlib import Path

import pytest
from PIL import Image

SERVER_DIR = Path(__file__).resolve().parent.parent
if str(SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(SERVER_DIR))

# Make sure main.py reads a permissive rate limit on import. Tests that
# want to exercise the 429 path re-tune the middleware through the
# ``rate_limited_client`` fixture below.
os.environ.setdefault("RATE_LIMIT_RPS", "1000")

# Redirect the AI disk caches (species profile/diseases, care-plan polish) at a
# throwaway directory. They default to ``server/ai_cache/``, so without this a
# test that exercises a real polish/lookup path writes into the working tree —
# and, worse, the entry it leaves behind is a cache HIT for the next run, which
# turns "did this call the chat backend?" tests into order-dependent flakes. Set
# before any test module imports ai_services (it reads the dir at import).
_AI_CACHE_TMPDIR = tempfile.mkdtemp(prefix="plantvision-ai-cache-")
os.environ.setdefault("AI_CACHE_DIR", _AI_CACHE_TMPDIR)


@pytest.fixture(scope="session", autouse=True)
def _cleanup_ai_cache_tmpdir():
    yield
    shutil.rmtree(_AI_CACHE_TMPDIR, ignore_errors=True)


def _test_access_token(identity: str, nickname: str | None = None) -> str:
    encoded = base64.urlsafe_b64encode(
        json.dumps([identity, nickname or "Test Fern"], ensure_ascii=False).encode("utf-8")
    ).rstrip(b"=").decode("ascii")
    return f"test.{encoded}.signature"


class _TestAccountAuthenticator:
    def authenticate(self, token: str):
        from account_auth import AccountAuthenticationError, AccountPrincipal

        try:
            prefix, encoded, signature = token.split(".")
            if prefix != "test":
                raise ValueError
            if signature != "signature":
                raise ValueError
            identity, nickname = json.loads(
                base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4))
            )
            actor = uuid.uuid5(uuid.NAMESPACE_URL, f"test-account:{identity}")
            session = uuid.uuid5(uuid.NAMESPACE_URL, f"test-session:{identity}")
            return AccountPrincipal(
                session_id=str(session),
                actor_id=str(actor),
                nickname=str(nickname),
                authorization_version=1,
            )
        except (TypeError, ValueError, json.JSONDecodeError):
            raise AccountAuthenticationError from None


def _test_actor_id(identity: str) -> str:
    """The community actor id a signed test token for ``identity`` resolves to."""
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"test-account:{identity}"))


class _AccountAwareTestClientMixin:
    """Sign community requests as a test account.

    A request that carries no ``Authorization`` header is signed in as the
    default test account; a test that needs another one passes
    ``headers={"Authorization": f"Bearer {_test_access_token(identity)}"}``.
    """

    def request(self, method, url, **kwargs):
        headers = dict(kwargs.pop("headers", {}) or {})
        request_path = str(url).split("?", 1)[0]
        if (
            request_path.startswith("/api/community/")
            and not any(name.lower() == "authorization" for name in headers)
        ):
            data = kwargs.get("data") if isinstance(kwargs.get("data"), dict) else {}
            body = kwargs.get("json") if isinstance(kwargs.get("json"), dict) else {}
            nickname = data.get("nickname") or body.get("nickname") or "Test Fern"
            headers["Authorization"] = f"Bearer {_test_access_token('default-account', str(nickname))}"
        response = super().request(method, url, headers=headers, **kwargs)
        _assert_app_can_decode(method, request_path, response)
        return response


def _assert_app_can_decode(method: str, path: str, response) -> None:
    """Fail the test when a 2xx JSON response from a route the Android app
    calls would not decode into the app's model (``tests/app_contract.py``):
    a server change that breaks installed apps fails CI here."""
    from tests import app_contract

    if not 200 <= response.status_code < 300:
        return
    content_type = response.headers.get("content-type", "")
    streamed = "application/x-ndjson" in content_type
    if not streamed and "application/json" not in content_type:
        return
    class_name = app_contract.STREAMS.get((method.upper(), path)) if streamed else app_contract.class_for(method, path)
    if class_name is None:
        return
    for answer in map(json.loads, response.text.splitlines()) if streamed else [response.json()]:
        problems = app_contract.violations(answer, class_name)
        assert not problems, f"{method} {path} would not decode in the app ({class_name}): {problems}"


@pytest.fixture(autouse=True)
def _fresh_species_lookup_state(tmp_path, monkeypatch):
    """Species answers are kept on disk and a throttled upstream is remembered
    per process: neither may carry from one test into the next."""
    import species_info
    import wikimedia_http

    monkeypatch.setattr(species_info, "STORE_DIR", tmp_path / "species-info")
    wikimedia_http.reset_state()
    yield
    wikimedia_http.reset_state()


@pytest.fixture(autouse=True)
def _reset_abuse_counters():
    """Start every test with empty daily quotas and no held inference slots.

    The suite posts hundreds of scans from one TestClient peer, so the
    per-IP daily quotas would otherwise trip partway through the run.
    """
    import main as server_main
    import plant_photos

    # Background photo warming would make real Wikimedia requests from tests.
    # The real function stays reachable for the tests of warming itself.
    if not hasattr(plant_photos, "_real_warm"):
        plant_photos._real_warm = plant_photos.warm
    plant_photos.warm = lambda urls: None
    # The anonymous popularity tally is written by every accepted analysis;
    # start each test from an empty one so popular-feed tests stay isolated.
    import community as community_module

    community_module.init_db()
    with community_module._connect() as conn:
        conn.execute("DELETE FROM popular_scan_counts")
    for quota in server_main._DAILY_QUOTAS:
        quota.reset()
    with server_main._admission_lock:
        server_main._inference_inflight = 0
        server_main._inference_inflight_by_ip.clear()
    # The prune loop's last-pass times outlive a TestClient; a stale
    # ``failed_at`` from an earlier test would mark background jobs degraded.
    for key in server_main._prune_last:
        server_main._prune_last[key] = None
    # The admin pages read codex-lb's GET /v1/usage; tests never reach the
    # network (``_real_fetch_gateway_usage`` stays for the tests of it), and
    # the chat backend's last replies and usage read never leak between tests.
    import ai_services

    if not hasattr(ai_services, "_real_fetch_gateway_usage"):
        ai_services._real_fetch_gateway_usage = ai_services._fetch_gateway_usage
    ai_services._fetch_gateway_usage = lambda: {
        "reachable": True, "supported": False, "http_status": 404,
    }
    with ai_services._gateway_lock:
        ai_services._gateway_usage.clear()
    with ai_services._upstream_limits_lock:
        ai_services._upstream_limits.clear()
    yield


def _encode_image(img: Image.Image, fmt: str) -> bytes:
    buf = io.BytesIO()
    img.save(buf, format=fmt)
    return buf.getvalue()


@pytest.fixture
def png_bytes() -> bytes:
    """A small solid-green PNG — a valid image without any disease cues."""
    img = Image.new("RGB", (64, 64), color=(40, 150, 60))
    return _encode_image(img, "PNG")


# ── Fake pipeline (no weights required) ─────────────────────────────


class _FakeClassifier:
    backend = "fake"
    img_size = 224
    # Mirror the real classifier's metadata-driven ``architecture`` attr
    # (classes.json -> architecture) that /api/capabilities surfaces.
    architecture = "dinov2_vits14+mlp_head"
    # Capacity tier (classes.json -> model_family), also surfaced by
    # /api/capabilities.
    model_family = "gamma"

    def __init__(self):
        from classifier import DEFAULT_CLASS_NAMES

        self.CLASS_NAMES = list(DEFAULT_CLASS_NAMES)
        self.NUM_CLASSES = len(self.CLASS_NAMES)


class _FakeDetector:
    """Stand-in for ``LeafDetector``. The real one carries a loaded ONNX
    session; nothing above the pipeline reads either attribute."""

    model = None
    input_name = ""

    def detect(self, _img: Image.Image) -> dict:
        return {"detections": [], "confidence": 0.0, "primary_box": None}


class FakePipeline:
    """Minimal stand-in for ``PlantDiseasePipeline`` used in tests.

    Returns the same response shape as the real pipeline but always
    classifies as ``healthy`` with low confidence. Tests that exercise
    behaviour beyond the contract patch ``main.pipeline`` directly.
    """

    def __init__(self, *args, **kwargs):
        # Accept (and ignore) the same kwargs as the real pipeline so
        # the lifespan handler can construct us without special-casing.
        self.classifier = _FakeClassifier()
        self.detector = _FakeDetector()

    def analyze(self, img: Image.Image) -> dict:
        names = self.classifier.CLASS_NAMES
        flat = 1.0 / len(names)
        probs = {n: round(flat, 4) for n in names}
        # Bias healthy slightly so verdicts are deterministic.
        probs["healthy"] = round(flat + 0.1, 4)
        s = sum(probs.values())
        probs = {n: round(p / s, 4) for n, p in probs.items()}
        top_k = sorted(probs.items(), key=lambda kv: -kv[1])[:3]
        return {
            "class_name": "healthy",
            "confidence": probs["healthy"],
            "all_probs": probs,
            "top_k": [{"class": n, "confidence": p} for n, p in top_k],
            "warnings": [],
            "severity": "low",
            "prediction_set": None,
            "detection": {
                "is_diseased": False,
                "detector_confidence": 0.0,
                "regions": [],
                "primary_region": None,
            },
            "elapsed_ms": 0.0,
        }

    def combine_views(self, views: list[dict]) -> dict:
        # The real rules: they need nothing but the class names.
        import pipeline

        return pipeline._RealPipelineForTests.combine_views(self, views)

    @staticmethod
    def _is_diseased(final: dict) -> bool:
        import pipeline

        return pipeline._RealPipelineForTests._is_diseased(final)

    @staticmethod
    def _build_prediction_set(probs, class_name=None, *, rejected=False) -> None:
        return None


@pytest.fixture(autouse=True, scope="session")
def _stub_pipeline_for_lifespan(tmp_path_factory):
    """Replace ``PlantDiseasePipeline`` with the fake before lifespan runs, and
    keep every persistent service hermetic: point its DB/directories at session
    temp paths so tests never write into ``server/`` or depend on the network.

    The production lifespan also warms curated Wikimedia photos.  That is a
    useful best-effort optimisation in a deployed service, but it would make
    the local suite depend on external HTTP and can extend ``TestClient``
    shutdown while worker calls time out. Replacing only that warm-up coroutine
    keeps HTTP contract tests deterministic while leaving production untouched.
    """
    import community
    import main as server_main
    import pipeline as pipeline_module
    import telemetry
    import training_store

    # Keep a handle on the real class before it is shadowed. Swapping in the
    # fake makes the genuine pipeline unreachable for the whole session, so a
    # test that wants to exercise real gate plumbing (rather than the HTTP
    # layer) has nothing to instantiate. Tests use
    # ``pipeline._RealPipelineForTests``; nothing in production reads it.
    pipeline_module._RealPipelineForTests = pipeline_module.PlantDiseasePipeline
    pipeline_module.PlantDiseasePipeline = FakePipeline  # type: ignore[assignment]
    server_main.account_authenticator = _TestAccountAuthenticator()

    state_dir = tmp_path_factory.mktemp("server-state")

    training_store.TRAINING_DB_PATH = state_dir / "training.db"
    training_store.TRAINING_IMAGE_DIR = state_dir / "training-images"
    server_main.LIVE_REPORT_DIR = state_dir / "live-reports"
    training_store._initialised = False

    community.COMMUNITY_DB_PATH = state_dir / "community.db"
    community.COMMUNITY_THUMB_DIR = state_dir / "community-thumbs"
    community._initialised = False

    # Same story for the proxied-photo cache: a route that fetches one would
    # otherwise create ``server/plant_photo_cache/`` in the working tree. The
    # env var covers anything that reads the setting afresh.
    import plant_photos
    plant_photos.PHOTO_CACHE_DIR = state_dir / "plant-photos"
    os.environ["PLANT_PHOTO_CACHE_DIR"] = str(plant_photos.PHOTO_CACHE_DIR)

    telemetry.TELEMETRY_DB_PATH = state_dir / "telemetry.db"
    telemetry._initialised = False

    # The anonymous usage totals and the GeoIP reader: a session store, and
    # no GeoIP database unless a test provides one.
    import geoip
    import usage_metrics
    usage_metrics.USAGE_METRICS_DB_PATH = state_dir / "usage_metrics.db"
    usage_metrics.discard_pending()
    geoip.GEOIP_DB_PATH = ""
    geoip.reset()

    async def _skip_external_warmup() -> None:
        return None

    server_main._warm_placeholder_images = _skip_external_warmup
    server_main._daily_write_counts.clear()
    yield


# ── Community store isolation ───────────────────────────────────────


@pytest.fixture
def community_store(tmp_path, monkeypatch):
    """A private, empty community store for one test.

    Redirects the store's paths and re-arms its lazy schema init; monkeypatch
    puts all of it back afterwards, so the next test is on the session store
    again. Deliberately no ``importlib.reload(community)``: a reload swaps in
    new exception classes and function objects, which every fixture then had
    to re-bind on ``main`` by hand (some thirty names) and nothing restored.
    """
    import community

    monkeypatch.setattr(community, "COMMUNITY_DB_PATH", tmp_path / "community.db")
    monkeypatch.setattr(community, "COMMUNITY_THUMB_DIR", tmp_path / "thumbs")
    monkeypatch.setattr(community, "_initialised", False)
    return community


@pytest.fixture
def community_strict_http_store(community_store):
    """``community_store`` for HTTP tests that run the real analysis-token and
    scan-write checks: nothing is patched on ``community``."""
    import main as server_main

    server_main._daily_write_counts.clear()
    return community_store


@pytest.fixture
def community_http_store(community_strict_http_store, monkeypatch):
    """``community_store`` for HTTP tests that post synthetic scan ids.

    ``/api/community/scan`` publishes a scan the server itself analysed: it
    needs a server-issued analysis token and takes disease and species from
    that record. These tests post made-up ids with client-supplied fields, so
    every id counts as issued and the write goes through ``seed_scan`` with
    the client's values. The rejection paths are tested explicitly elsewhere.
    """
    import community_scans
    from tests.community_seed import seed_scan

    comm = community_strict_http_store

    def legacy_analysis_write(**kwargs):
        return seed_scan(
            scan_id=kwargs["scan_id"],
            account_actor_id=kwargs["account_actor_id"],
            country=kwargs["country"],
            region=kwargs.get("region", ""),
            city=kwargs.get("city"),
            lat=kwargs.get("lat"),
            lon=kwargs.get("lon"),
            disease=kwargs.get("client_disease") or "healthy",
            confidence=kwargs.get("client_confidence"),
            species=kwargs.get("client_species"),
            species_score=kwargs.get("client_species_score"),
            image_bytes=kwargs.get("image_bytes"),
            locale=kwargs.get("locale"),
            nickname=kwargs.get("nickname"),
        )

    monkeypatch.setattr(community_scans, "record_analysis_scan", legacy_analysis_write)
    monkeypatch.setattr(community_scans, "is_analysis_token_issued", lambda *a, **k: True)
    return comm


# ── HTTP test clients ───────────────────────────────────────────────


def _find_rate_limit_middleware(app):
    """Walk the built middleware stack to find the RateLimitMiddleware instance."""
    from main import RateLimitMiddleware  # local import to respect sys.path tweak

    node = app.middleware_stack
    while node is not None:
        if isinstance(node, RateLimitMiddleware):
            return node
        node = getattr(node, "app", None)
    return None


@pytest.fixture
def client():
    """FastAPI TestClient with the rate limiter effectively disabled.

    The TestClient context manager drives the lifespan, which builds
    the middleware stack — so we clear the limiter *after* __enter__.
    """
    from fastapi.testclient import TestClient

    class AccountAwareTestClient(_AccountAwareTestClientMixin, TestClient):
        pass

    import main as server_main

    with AccountAwareTestClient(server_main.app) as c:
        mw = _find_rate_limit_middleware(server_main.app)
        if mw is not None:
            mw.rate = float("inf")
            with mw._lock:
                mw._buckets.clear()
        # The same-photo dedup cache leaks state across tests because
        # the test PNG bytes hash to a stable SHA-256 — without this
        # reset, a confident-pipeline test gets the unconfident response
        # the previous test cached for the identical bytes. Clearing
        # at fixture entry is enough; tests inside the same fixture run
        # are already isolated by ``client`` being function-scoped.
        with server_main._analyze_cache_lock:
            server_main._analyze_cache.clear()
        with server_main._guest_feature_lock:
            server_main._guest_feature_counts.clear()
            server_main._guest_feature_receipts.clear()
        server_main._live_passes.clear()
        with server_main._quota_lock:
            server_main._in_memory_quotas.clear()
            server_main._api_key_feature_receipts.clear()
        yield c


@pytest.fixture
def rate_limited_client():
    """Variant of ``client`` that keeps the rate limiter active and strict.

    Capacity is pinned to 1.0 and the bucket refills one token a MINUTE, so
    the limiter reduces to "one request, then 429" for the length of a test.
    The refill used to be one token a second, which made every test here a
    race against the wall clock: on a loaded CI runner (the suite runs in
    parallel) the first request could take over a second, the bucket refilled
    and the second request was served instead of throttled. Production keeps
    its own rate and the larger default burst.
    """
    from fastapi.testclient import TestClient

    class AccountAwareTestClient(_AccountAwareTestClientMixin, TestClient):
        pass

    import main as server_main

    with AccountAwareTestClient(server_main.app) as c:
        mw = _find_rate_limit_middleware(server_main.app)
        if mw is not None:
            mw.rate = 1.0 / 60.0
            mw.capacity = 1.0
            with mw._lock:
                mw._buckets.clear()
        with server_main._guest_feature_lock:
            server_main._guest_feature_counts.clear()
            server_main._guest_feature_receipts.clear()
        server_main._live_passes.clear()
        with server_main._quota_lock:
            server_main._in_memory_quotas.clear()
            server_main._api_key_feature_receipts.clear()
        yield c
        if mw is not None:
            with mw._lock:
                mw._buckets.clear()
