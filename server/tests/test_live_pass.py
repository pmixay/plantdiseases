"""One live pass: one ``live_scan`` unit for its batch, second opinions and name."""

from dataclasses import replace
from io import BytesIO
from uuid import uuid4

import pytest
from PIL import Image

import account_entitlements
import live_confirm
import main
import plantnet
from tests.conftest import FakePipeline, _test_actor_id
from tests.test_admin_ops import FakeRoles, _auth

CONFIRM = "/api/live/confirm"
IDENTIFY = "/api/live/identify"


class _Authority:
    """Idempotent like the account service: one receipt per request id."""

    def __init__(self, limit=3):
        self.limit = limit
        self.used = 0
        self.receipts = {}
        self.consumes = []
        self.releases = []

    def consume(self, *, actor_id, feature, request_id):
        self.consumes.append((actor_id, feature, request_id))
        key = (actor_id, feature, request_id)
        if key in self.receipts:
            return replace(self.receipts[key], replayed=True)
        allowed = self.used < self.limit
        self.used += allowed
        self.receipts[key] = account_entitlements.EntitlementDecision(
            allowed=allowed, replayed=False, plan="free", feature=feature,
            limit=self.limit, remaining=self.limit - self.used,
            reset_at="2026-12-22T00:00:00Z",
            reason=None if allowed else "quota_exhausted",
        )
        return self.receipts[key]

    def release(self, *, actor_id, feature, request_id):
        self.releases.append((actor_id, feature, request_id))
        key = (actor_id, feature, request_id)
        self.used -= 1
        self.receipts[key] = replace(self.receipts[key], released=True)
        return replace(self.receipts[key], replayed=True)


def _jpeg(width=240):
    out = BytesIO()
    Image.new("RGB", (width, 160), (120, 200, 30)).save(out, "JPEG")
    return out.getvalue()


def _frames(*widths):
    return [("frames", ("leaf.jpg", _jpeg(w), "image/jpeg")) for w in widths]


def _wide():
    return {"image": ("plant.jpg", _jpeg(), "image/jpeg")}


def _pass(pass_id=None):
    return {**_auth("admin"), "X-Idempotency-Key": pass_id or str(uuid4())}


@pytest.fixture
def authority(client, monkeypatch):
    fake = _Authority()
    monkeypatch.setattr(main, "community_roles", FakeRoles({"admin": [("admin", "*")]}))
    monkeypatch.setattr(main.account_entitlements, "account_entitlement_client", fake)
    monkeypatch.setattr(live_confirm, "_ready", lambda m, manifest: True)
    return fake


@pytest.fixture
def lookups(monkeypatch):
    """PlantNet configured, uncached, answering from a counter."""
    calls = []

    def identify(image, *, organ, lang):
        calls.append(organ)
        return {
            "available": True, "source": "plantnet", "_upstream_attempted": True,
            "results": [{"scientific_name": "Ficus elastica", "common_names": ["Rubber tree"],
                         "score": 0.9}],
        }

    monkeypatch.setattr(plantnet, "plantnet_configured", lambda: True)
    monkeypatch.setattr(plantnet, "plantnet_cache_lookup", lambda *_a, **_kw: None)
    monkeypatch.setattr(plantnet, "identify_species", identify)
    return calls


def _uncertain_for(monkeypatch, widths, *, abstain=()):
    """Gamma doubts the frames of these widths and rejects those in ``abstain``."""
    analyze = main.pipeline.analyze

    def gamma(img):
        result = analyze(img)
        if img.width in widths:
            result["confidence"] = 0.5 - (img.width - 200) / 100
            result["warnings"] = ["low_confidence"]
            result["prediction_set"] = {
                "classes": ["leaf_spot", "pests"], "coverage": 0.9, "method": "raps",
            }
        if img.width in abstain:
            result["warnings"] = ["blurry_image"]
        return result

    monkeypatch.setattr(main.pipeline, "analyze", gamma)


def _count_inference(monkeypatch):
    seen = []
    analyze = main.pipeline.analyze

    def record(img):
        seen.append(img.width)
        return analyze(img)

    monkeypatch.setattr(main.pipeline, "analyze", record)
    return seen


@pytest.fixture
def frontier(monkeypatch):
    seen = []
    fake = FakePipeline()
    fake.classifier.model_family = "frontier"
    analyze = fake.analyze

    def record(img):
        seen.append(img.width)
        return analyze(img)

    fake.analyze = record
    monkeypatch.setattr(main, "pipeline_frontier", fake)
    return seen


def test_one_unit_covers_the_batch_and_the_identification(client, authority, lookups):
    headers = _pass()
    confirmed = client.post(CONFIRM, files=_frames(200, 201), headers=headers)
    named = client.post(IDENTIFY, files=_wide(), headers=headers, params={"organ": "auto"})
    assert confirmed.status_code == 200 and named.status_code == 200
    assert named.headers["cache-control"] == "no-store"
    assert named.json()["results"][0]["scientific_name"] == "Ficus elastica"
    assert named.json()["organ"] == "auto"
    assert {call[1] for call in authority.consumes} == {"live_scan"}
    assert authority.used == 1 and not authority.releases
    assert lookups == ["auto"]


def test_a_pass_id_buys_each_part_once(client, authority, lookups, monkeypatch):
    headers = _pass()
    assert client.post(IDENTIFY, files=_wide(), headers=headers).status_code == 200
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    gate = _count_inference(monkeypatch)
    for path, files in ((CONFIRM, _frames(200)), (IDENTIFY, _wide())):
        repeat = client.post(path, files=files, headers=headers)
        assert repeat.status_code == 409
        assert repeat.json()["detail"] == "operation_already_consumed"
        assert repeat.headers["x-quota-limit"] == "3"
    # Only the identification's not-a-plant gate ran; no batch, no lookup.
    assert gate == [240]
    assert authority.used == 1 and lookups == ["auto"]


def test_a_charged_id_without_a_pass_record_is_refused(client, authority, monkeypatch):
    """After a restart the charge replays but the pass is unknown: no free work."""
    headers = _pass()
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    main._live_passes.clear()
    gate = _count_inference(monkeypatch)
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 409
    assert gate == [] and authority.used == 1


def test_passes_are_limited_per_day_and_the_record_is_bounded(client, authority, monkeypatch):
    monkeypatch.setattr(main, "_MAX_LIVE_PASSES", 2)
    for _ in range(3):
        assert client.post(CONFIRM, files=_frames(200), headers=_pass()).status_code == 200
    assert len(main._live_passes) == 2
    denied = client.post(CONFIRM, files=_frames(200), headers=_pass())
    assert denied.status_code == 429
    assert denied.json()["detail"] == "quota_exhausted"
    assert len(main._live_passes) == 2


def test_live_requests_leave_the_photo_allowances_alone(client, authority, lookups, monkeypatch):
    monkeypatch.setattr(main._analyze_quota, "limit", 1)
    monkeypatch.setattr(main._identify_quota, "limit", 1)
    for _ in range(2):
        headers = _pass()
        assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
        assert client.post(IDENTIFY, files=_wide(), headers=headers).status_code == 200
    assert all(feature == "live_scan" for _, feature, _ in authority.consumes)


def test_the_live_cap_counts_both_routes_per_address(client, authority, lookups, monkeypatch):
    monkeypatch.setattr(main._live_quota, "limit", 2)
    headers = _pass()
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    assert client.post(IDENTIFY, files=_wide(), headers=headers).status_code == 200
    for path, files in ((CONFIRM, _frames(200)), (IDENTIFY, _wide())):
        assert client.post(path, files=files, headers=_pass()).status_code == 429
    assert authority.used == 1
    assert main.LIVE_DAILY_QUOTA == 60 and main._live_quota in main._DAILY_QUOTAS


def test_frontier_checks_at_most_the_two_hardest_frames(client, authority, frontier, monkeypatch):
    _uncertain_for(monkeypatch, {201, 203, 204}, abstain={205})
    body = client.post(CONFIRM, files=_frames(200, 201, 202, 203, 204, 205), headers=_pass()).json()
    # Equal set sizes: the lowest Gamma confidence goes first.
    assert frontier == [204, 203]
    assert body["frontier"]["status"] == "ran" and body["frontier"]["requested"] == 2
    assert [item["index"] for item in body["frontier"]["frames"]] == [4, 3]
    assert body["frontier"]["frames"][0]["gamma_verdict_status"] == "accepted"
    families = [result["family"] for result in body["results"]]
    assert families == ["gamma", "gamma", "gamma", "frontier", "frontier", "gamma"]
    assert body["results"][5]["abstention_reason"] == "image_quality"
    assert all("species" not in result for result in body["results"])
    assert authority.used == 1


def test_frontier_is_not_called_when_nothing_is_uncertain(client, authority, frontier, monkeypatch):
    analyze = main.pipeline.analyze

    def sure_or_rejected(img):
        result = analyze(img)
        result["confidence"] = 0.97
        if img.width == 201:
            result["warnings"] = ["nap_ood_gated"]
        if img.width == 202:
            result["class_name"] = "not_a_plant"
        return result

    monkeypatch.setattr(main.pipeline, "analyze", sure_or_rejected)
    body = client.post(CONFIRM, files=_frames(200, 201, 202), headers=_pass()).json()
    assert frontier == []
    assert body["frontier"] == {"status": "not_needed", "requested": 0, "frames": []}
    assert [result["family"] for result in body["results"]] == ["gamma"] * 3


def test_a_missing_frontier_keeps_the_gamma_answers(client, authority, monkeypatch):
    _uncertain_for(monkeypatch, {200})
    assert main.pipeline_frontier is None
    response = client.post(CONFIRM, files=_frames(200, 201), headers=_pass())
    assert response.status_code == 200
    body = response.json()
    assert body["frontier"] == {"status": "unavailable", "requested": 1, "frames": []}
    assert [result["family"] for result in body["results"]] == ["gamma", "gamma"]


def test_a_failing_frontier_never_fails_the_pass(client, authority, frontier, monkeypatch):
    _uncertain_for(monkeypatch, {200, 201})
    working = main.pipeline_frontier.analyze

    def second_fails(img):
        if img.width == 200:
            raise RuntimeError("do not expose")
        return working(img)

    monkeypatch.setattr(main.pipeline_frontier, "analyze", second_fails)
    response = client.post(CONFIRM, files=_frames(200, 201), headers=_pass())
    assert response.status_code == 200 and "do not expose" not in response.text
    body = response.json()
    assert body["frontier"]["status"] == "partial"
    assert [result["family"] for result in body["results"]] == ["gamma", "frontier"]


def test_hardness_reads_sets_floors_and_rejections():
    accepted = {"abstained": False, "confidence": 0.9, "warnings": [], "prediction_set": None}
    assert live_confirm.hardness(accepted) is None
    assert live_confirm.hardness({**accepted, "prediction_set": {"classes": ["healthy"]}}) is None
    assert live_confirm.hardness({**accepted, "warnings": ["viral_variegation_caveat"]}) is None
    assert live_confirm.hardness({**accepted, "warnings": ["uncertain_healthy"]}) == (1, -0.9)
    assert live_confirm.hardness(
        {**accepted, "prediction_set": {"classes": ["a", "b", "c"]}},
    ) == (3, -0.9)
    for reason in ("image_quality", "not_a_plant", "ood"):
        assert live_confirm.hardness({"abstained": True, "abstention_reason": reason}) is None
    assert live_confirm.hardness({"abstained": True, "abstention_reason": "unknown"}) == (1, 0.0)
    rows = [accepted, {**accepted, "confidence": 0.4, "warnings": ["low_confidence"]},
            {**accepted, "prediction_set": {"classes": ["a", "b"]}},
            {**accepted, "confidence": 0.3, "warnings": ["very_low_confidence"]}]
    assert live_confirm.hardest(rows) == [2, 3]
    assert live_confirm.hardest(rows, limit=0) == []


def test_identification_alone_is_refunded_when_plantnet_was_never_reached(
    client, authority, monkeypatch,
):
    monkeypatch.setattr(plantnet, "plantnet_configured", lambda: True)
    monkeypatch.setattr(plantnet, "plantnet_cache_lookup", lambda *_a, **_kw: None)
    monkeypatch.setattr(plantnet, "identify_species", lambda *_a, **_kw: {
        "available": False, "source": "budget_exhausted", "results": [],
        "_upstream_attempted": False,
    })
    headers = _pass()
    response = client.post(IDENTIFY, files=_wide(), headers=headers)
    assert response.status_code == 200 and response.json()["source"] == "budget_exhausted"
    assert authority.used == 0 and len(authority.releases) == 1
    # A refunded pass id is closed.
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 409
    assert authority.used == 0

    # A pass that confirmed frames keeps its charge.
    headers = _pass()
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    assert client.post(IDENTIFY, files=_wide(), headers=headers).status_code == 200
    assert authority.used == 1 and len(authority.releases) == 1


def test_identification_keeps_the_gate_cache_and_plantnet_cap(client, authority, lookups, monkeypatch):
    monkeypatch.setattr(plantnet, "plantnet_cache_lookup", lambda *_a, **_kw: {
        "available": True, "source": "plantnet", "results": [], "cached": True,
    })
    cached = client.post(IDENTIFY, files=_wide(), headers=_pass())
    assert cached.status_code == 200 and cached.json()["cached"] is True
    assert not authority.consumes and not lookups

    monkeypatch.setattr(plantnet, "plantnet_cache_lookup", lambda *_a, **_kw: None)
    monkeypatch.setattr(main._plantnet_quota, "limit", 1)
    assert client.post(IDENTIFY, files=_wide(), headers=_pass()).json()["available"] is True
    capped = client.post(IDENTIFY, files=_wide(), headers=_pass())
    assert capped.json()["source"] == "quota"
    assert authority.used == 1

    analyze = main.pipeline.analyze
    monkeypatch.setattr(
        main.pipeline, "analyze", lambda img: {**analyze(img), "class_name": "not_a_plant"},
    )
    rejected = client.post(IDENTIFY, files=_wide(), headers=_pass())
    assert rejected.json()["source"] == "skipped_nap"
    assert authority.used == 1 and lookups == ["auto"]


def test_guest_allowance_is_one_plant_a_day_and_replays_are_free():
    assert main._GUEST_FEATURE_LIMITS["live_scan"] == 1
    pass_id = str(uuid4())
    first = main._consume_guest_feature(feature="live_scan", address="203.0.113.9", request_id=pass_id)
    again = main._consume_guest_feature(feature="live_scan", address="203.0.113.9", request_id=pass_id)
    other = main._consume_guest_feature(
        feature="live_scan", address="203.0.113.9", request_id=str(uuid4()),
    )
    assert first.allowed and not first.replayed and first.limit == 1 and first.remaining == 0
    assert again.allowed and again.replayed
    assert not other.allowed and other.reason == "quota_exhausted"
    # The other guest allowances are their own counters.
    assert main._consume_guest_feature(
        feature="gamma_analysis", address="203.0.113.9", request_id=str(uuid4()),
    ).allowed
    with main._guest_feature_lock:
        main._guest_feature_counts.clear()
        main._guest_feature_receipts.clear()


def test_guest_defaults():
    assert main._GUEST_FEATURE_LIMITS == {
        "gamma_analysis": 7, "frontier_analysis": 2, "plant_identification": 10,
        "ai_doctor": 10, "care_plan": 10, "live_scan": 1,
    }
    assert set(main._GUEST_FEATURE_LIMITS) == set(account_entitlements.ALLOWED_METERED_FEATURES)


def test_actor_is_the_admin(authority, client):
    headers = _pass()
    client.post(CONFIRM, files=_frames(200), headers=headers)
    assert authority.consumes == [(_test_actor_id("admin"), "live_scan", headers["X-Idempotency-Key"])]
