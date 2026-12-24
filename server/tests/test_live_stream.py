"""``/api/live/confirm`` as NDJSON: a line per answer, while the pass is still running."""

import json
import threading

import pytest

import live_confirm
import main
from tests.test_live_pass import (
    CONFIRM,
    _frames,
    _install_authority,
    _install_frontier,
    _pass,
    _uncertain_for,
)


def _stream_headers(headers=None):
    return (headers or _pass()) | {"Accept": "application/x-ndjson, application/json;q=0.5"}


@pytest.fixture
def authority(client, monkeypatch):
    return _install_authority(monkeypatch)


def _hold(monkeypatch, width):
    """Gamma waits at the photo of this width until the returned event is set."""
    analyze = main.pipeline.analyze
    go = threading.Event()

    def run(img):
        if img.width == width:
            assert go.wait(10)
        return analyze(img)

    monkeypatch.setattr(main.pipeline, "analyze", run)
    return go


def _events(response):
    return (json.loads(line) for line in response.iter_lines())


def test_the_stream_carries_the_answers_of_the_json_form(client, authority, monkeypatch):
    _install_frontier(monkeypatch)
    _uncertain_for(monkeypatch, {201})
    headers = _pass()
    response = client.post(
        CONFIRM, files=_frames(200, 201),
        headers=_stream_headers(headers) | {"Accept-Encoding": "gzip"},
    )
    assert response.status_code == 200
    assert response.headers["content-type"] == "application/x-ndjson"
    assert response.headers["cache-control"] == "no-store"
    assert response.headers["x-accel-buffering"] == "no"
    # GZipMiddleware would collect lines to fill its buffer.
    assert response.headers["content-encoding"] == "identity"
    assert response.text.endswith("\n")
    events = [json.loads(line) for line in response.text.splitlines()]
    leaves = [event for event in events if event["event"] == "leaf"]
    answers = {leaf["index"]: leaf["result"] for leaf in leaves}
    # Frontier's answer replaces Gamma's, whether or not both went out.
    assert answers[0]["family"] == "gamma" and answers[1]["family"] == "frontier"
    as_json = client.post(CONFIRM, files=_frames(200, 201), headers=headers)
    assert as_json.headers["content-type"] == "application/json"
    assert as_json.json() == {
        "available": True, "results": [answers[0], answers[1]], "frontier": events[-1]["frontier"],
    }
    assert events[0] == {"event": "accepted", "frames": 2}
    assert events[-1]["event"] == "done" and events[-1]["frontier"]["status"] == "ran"
    assert authority.used == 1


def test_each_leaf_goes_out_as_soon_as_it_is_judged(client, authority, monkeypatch):
    _install_frontier(monkeypatch)
    _uncertain_for(monkeypatch, {200})
    go = _hold(monkeypatch, 201)
    with client.stream("POST", CONFIRM, files=_frames(200, 201), headers=_stream_headers()) as response:
        events = _events(response)
        assert next(events) == {"event": "accepted", "frames": 2}
        first = next(events)
        assert (first["event"], first["index"], first["result"]["family"]) == ("leaf", 0, "gamma")
        go.set()
        rest = list(events)
    second_opinion = [event for event in rest if event.get("index") == 0]
    assert [event["result"]["family"] for event in second_opinion] == ["frontier"]
    assert [event["index"] for event in rest if event["event"] == "leaf"] == [1, 0]
    assert rest[-1]["event"] == "done"


def test_a_retry_is_shown_what_is_ready_and_then_the_rest(client, authority, monkeypatch):
    go = _hold(monkeypatch, 201)
    headers = _stream_headers()
    for attempt in range(2):
        with client.stream("POST", CONFIRM, files=_frames(200, 201), headers=headers) as response:
            events = _events(response)
            assert next(events)["event"] == "accepted"
            assert next(events)["index"] == 0
            if attempt:
                go.set()
                assert [event["event"] for event in events] == ["leaf", "done"]
    # Once more, from the stored answer.
    kept = client.post(CONFIRM, files=_frames(200, 201), headers=headers)
    assert [json.loads(line)["event"] for line in kept.text.splitlines()] == [
        "accepted", "leaf", "leaf", "done",
    ]
    assert authority.used == 1


def test_a_quiet_stream_says_wait(client, authority, monkeypatch):
    assert live_confirm.HEARTBEAT_SECONDS <= 10
    monkeypatch.setattr(live_confirm, "HEARTBEAT_SECONDS", 0.02)
    go = _hold(monkeypatch, 200)
    with client.stream("POST", CONFIRM, files=_frames(200), headers=_stream_headers()) as response:
        events = _events(response)
        assert next(events)["event"] == "accepted"
        assert [next(events) for _ in range(2)] == [{"event": "wait"}] * 2
        go.set()
        assert [event["event"] for event in events if event["event"] != "wait"] == ["leaf", "done"]


def test_a_failure_ends_the_stream_and_says_whether_to_retry(client, authority, monkeypatch):
    analyze = main.pipeline.analyze

    def crash(img):
        if img.width == 201:
            raise RuntimeError("do not expose")
        return analyze(img)

    monkeypatch.setattr(main.pipeline, "analyze", crash)
    headers = _stream_headers()
    for retry in (True, True, False):
        response = client.post(CONFIRM, files=_frames(200, 201), headers=headers)
        assert response.status_code == 200 and "do not expose" not in response.text
        events = [json.loads(line) for line in response.text.splitlines()]
        assert [event["event"] for event in events] == ["accepted", "leaf", "error"]
        assert events[-1] == {"event": "error", "detail": "live_analysis_failed", "retry": retry}
    assert client.post(CONFIRM, files=_frames(200, 201), headers=headers).status_code == 409
    assert authority.used == 1


def test_a_refusal_is_a_plain_status_before_the_stream(client, authority, monkeypatch):
    def refused(files=None, headers=None):
        response = client.post(CONFIRM, files=files or _frames(200), headers=_stream_headers(headers))
        assert response.headers["content-type"] == "application/json"
        return response.status_code, response.json()

    headers = _pass()
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    assert refused(_frames(201), headers) == (409, {"detail": "operation_already_consumed"})
    assert refused({"image": ("leaf.jpg", b"", "image/jpeg")}) == (400, {"detail": "expected_live_jpeg"})
    assert refused(headers={"Authorization": ""})[0] == 401

    authority.limit = 1
    assert refused() == (429, {"detail": "quota_exhausted"})
    monkeypatch.setattr(main.account_entitlements, "account_entitlement_client", None)
    assert refused() == (503, {"detail": "entitlement_service_unavailable"})
    monkeypatch.setattr(main._live_quota, "limit", 1)
    assert refused()[0] == 429
    monkeypatch.setattr(main._live_quota, "limit", 60)
    monkeypatch.setattr(main, "_try_admit_inference", lambda ip: False)
    assert refused()[0] == 503
    monkeypatch.setattr(live_confirm, "_ready", lambda m, manifest: False)
    assert refused() == (200, {"available": False})
