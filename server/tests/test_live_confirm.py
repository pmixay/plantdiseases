"""One authorized, bounded, ordered Gamma operation, without scan persistence."""

from dataclasses import replace
from io import BytesIO
from uuid import uuid4

import pytest
from PIL import Image

import live_confirm
import main
from tests.conftest import _test_actor_id
from tests.test_admin_ops import FakeRoles, _auth
from tests.test_pro_entitlement_gate import _AllowingEntitlements

PATH = "/api/live/confirm"


def _jpeg(width=240, *, fmt="JPEG"):
    out = BytesIO()
    Image.new("RGB", (width, 160), (120, 200, 30)).save(out, fmt)
    return out.getvalue()


def _frame(data=None, *, name="frames", mime="image/jpeg"):
    return name, ("leaf.jpg", _jpeg() if data is None else data, mime)


@pytest.fixture
def ready(client, monkeypatch):
    authority = _AllowingEntitlements()
    monkeypatch.setattr(main, "community_roles", FakeRoles({"admin": [("admin", "*")]}))
    monkeypatch.setattr(main.account_entitlements, "account_entitlement_client", authority)
    monkeypatch.setattr(live_confirm, "_ready", lambda m, manifest: True)
    return authority


def test_confirm_preserves_order_and_spends_one_allowance(client, ready, monkeypatch):
    analyze = main.pipeline.analyze
    widths = list(range(200, 208))

    def ordered(img):
        assert img.mode == "RGB"
        result = analyze(img)
        result["detection"].update(image_width=img.width, image_height=img.height)
        if img.width == widths[1]:
            result["warnings"] = ["nap_ood_gated"]
        return result

    monkeypatch.setattr(main.pipeline, "analyze", ordered)
    request_id = str(uuid4())
    response = client.post(
        PATH, files=[_frame(_jpeg(w)) for w in widths],
        headers={**_auth("admin"), "X-Idempotency-Key": request_id},
    )
    assert response.status_code == 200
    assert response.headers["cache-control"] == "no-store"
    assert ready.calls == [(_test_actor_id("admin"), "gamma_analysis", request_id)]
    body = response.json()
    assert body["available"] is True
    results = body["results"]
    assert [r["detection"]["image_width"] for r in results] == widths
    assert results[0]["verdict_status"] == "accepted"
    assert results[1]["verdict_status"] == "abstained"
    assert results[1]["is_healthy"] is False
    assert results[1]["abstention_reason"] == "ood"
    for result in results:
        assert result["family"] == result["requested_family"] == "gamma"
        assert not (result.get("species") or {}).get("available")
        assert "scan_id" not in result and "feedback_receipt" not in result


@pytest.mark.parametrize("files", [
    [],
    [_frame()] * 9,
    [_frame(name="image")],
    [_frame(mime="image/png")],
    [_frame(_jpeg(fmt="PNG"))],
    [_frame(b"")],
    [_frame(b"\xff\xd8\xffbroken")],
    [_frame(_jpeg()[:700])],
    [_frame(_jpeg(8))],
    [_frame(_jpeg(1025))],
    [_frame(_jpeg() + bytes(1024 * 1024))],
    [_frame(), _frame(b"not an image")],
    [_frame(), ("training_consent", (None, "true"))],
], ids=[
    "empty", "over_count", "wrong_field", "wrong_type", "disguised_png", "empty_file",
    "invalid_jpeg", "truncated", "under_resolution", "over_resolution", "over_bytes", "invalid_tail", "extra_field",
])
def test_bad_batch_rejected_before_authorization_or_inference(client, ready, monkeypatch, files):
    monkeypatch.setattr(main.pipeline, "analyze", lambda img: pytest.fail("unexpected inference"))
    response = client.post(PATH, files=files, headers=_auth("admin"))
    assert response.status_code == 400
    assert not ready.calls
    assert main._inference_inflight == 0


def test_unfinished_multipart_never_charges_for_completed_prefix(client, ready):
    part = (
        b'--batch\r\nContent-Disposition: form-data; name="frames"; filename="leaf.jpg"\r\n'
        b"Content-Type: image/jpeg\r\n\r\n"
    )
    response = client.post(
        PATH, content=part + _jpeg() + b"\r\n" + part + _jpeg()[:100],
        headers={**_auth("admin"), "Content-Type": "multipart/form-data; boundary=batch"},
    )
    assert response.status_code == 400
    assert not ready.calls
    assert "results" not in response.json()
    assert main._inference_inflight == 0


def test_inclusive_frame_limits_and_replay_of_same_batch(client, ready, monkeypatch):
    seen = []
    analyze = main.pipeline.analyze
    consume = ready.consume

    def once(**kwargs):
        replayed = bool(ready.calls)
        return replace(consume(**kwargs), replayed=replayed)

    def track(image):
        seen.append(image.width)
        return analyze(image)

    monkeypatch.setattr(ready, "consume", once)
    monkeypatch.setattr(main.pipeline, "analyze", track)
    headers = {**_auth("admin"), "X-Idempotency-Key": str(uuid4())}
    files = [_frame(_jpeg(main.MIN_IMAGE_DIMENSION)), _frame(_jpeg(1024).ljust(1024 * 1024, b"\0"))]
    assert client.post(PATH, files=files, headers=headers).status_code == 200
    replay = client.post(PATH, files=files, headers=headers)
    assert replay.status_code == 409
    assert replay.json()["detail"] == "operation_already_consumed"
    assert ready.calls[0] == ready.calls[1]
    assert seen == [main.MIN_IMAGE_DIMENSION, 1024]


@pytest.mark.parametrize("status", [409, 429])
def test_denial_and_replay_never_run_inference(client, ready, monkeypatch, status):
    original = ready.consume

    def consume(**kwargs):
        decision = original(**kwargs)
        if status == 409:
            return replace(decision, replayed=True)
        return replace(decision, allowed=False, remaining=0, reason="quota_exhausted")

    monkeypatch.setattr(ready, "consume", consume)
    monkeypatch.setattr(main.pipeline, "analyze", lambda img: pytest.fail("unexpected inference"))
    response = client.post(PATH, files=[_frame()], headers=_auth("admin"))
    assert response.status_code == status
    assert response.headers["x-quota-limit"] == "5"
    assert len(ready.calls) == 1
    assert main._inference_inflight == 0


def test_busy_does_not_spend_quota_or_parse_frames(client, ready, monkeypatch):
    monkeypatch.setattr(main, "_try_admit_inference", lambda client_ip: False)
    response = client.post(PATH, headers=_auth("admin"))
    assert response.status_code == 503
    assert response.headers["retry-after"]
    assert not ready.calls


@pytest.mark.parametrize("error,status", [(TimeoutError, 504), (RuntimeError, 500)])
def test_failed_inference_never_returns_partial_results(client, ready, monkeypatch, error, status):
    analyze = main.pipeline.analyze

    def fail_second(img):
        if img.width == 201:
            raise error("do not expose")
        return analyze(img)

    monkeypatch.setattr(main.pipeline, "analyze", fail_second)
    response = client.post(PATH, files=[_frame(), _frame(_jpeg(201))], headers=_auth("admin"))
    assert response.status_code == status
    assert "do not expose" not in response.text
    assert "results" not in response.json()
    assert len(ready.calls) == 1
    assert main._inference_inflight == 0


def test_ready_requires_live_detector_and_real_gamma(client, monkeypatch):
    assert not live_confirm._ready(main, lambda path: {"available": False})

    def manifest(path):
        return {"available": True}

    assert live_confirm._ready(main, manifest)
    monkeypatch.setattr(main, "ACCOUNT_BETA_SYNTHETIC_PIPELINE", True)
    assert not live_confirm._ready(main, manifest)
    monkeypatch.setattr(main, "ACCOUNT_BETA_SYNTHETIC_PIPELINE", False)
    monkeypatch.setattr(main.pipeline.classifier, "model_family", "frontier", raising=False)
    assert not live_confirm._ready(main, manifest)


def test_invalid_operation_identity_does_not_spend_quota(client, ready):
    response = client.post(
        PATH, files=[_frame()],
        headers={**_auth("admin"), "X-Idempotency-Key": "not-a-uuid"},
    )
    assert response.status_code == 422
    assert response.json() == {"detail": "invalid_idempotency_key"}
    assert not ready.calls


def test_admission_quota_counts_one_whole_batch(client, ready, monkeypatch):
    monkeypatch.setattr(main._analyze_quota, "limit", 1)
    first = client.post(PATH, files=[_frame()] * 8, headers=_auth("admin"))
    second = client.post(PATH, files=[_frame()], headers=_auth("admin"))
    assert first.status_code == 200
    assert second.status_code == 429
    assert len(ready.calls) == 1


def test_missing_entitlement_service_does_not_fall_back_to_guest(client, ready, monkeypatch):
    monkeypatch.setattr(main.account_entitlements, "account_entitlement_client", None)
    monkeypatch.setattr(main.pipeline, "analyze", lambda img: pytest.fail("unexpected inference"))
    response = client.post(PATH, files=[_frame()], headers=_auth("admin"))
    assert response.status_code == 503
    assert response.json() == {"detail": "entitlement_service_unavailable"}
