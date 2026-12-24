"""A pass's work outlives its connection: retries join it, repeat it or run it again."""

import asyncio
import gc
import threading
import time
import weakref
from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest

import live_confirm
import live_jobs
import main
import plantnet
from tests.test_admin_ops import _auth
from tests.test_live_pass import (
    CONFIRM,
    IDENTIFY,
    _count_inference,
    _frames,
    _install_authority,
    _install_frontier,
    _install_plantnet,
    _pass,
    _reject_photos,
    _uncertain_for,
    _wide,
)

STREAM = {"Accept": live_confirm.NDJSON}


class _Worker:
    """The inference worker, stopping at photos of one width until it is let go."""

    def __init__(self, monkeypatch, width, pipeline=None):
        self.seen = []
        self.reached, self.go = threading.Event(), threading.Event()
        pipeline = pipeline or main.pipeline
        analyze = pipeline.analyze

        def run(img):
            self.seen.append(img.width)
            if img.width == width:
                self.reached.set()
                assert self.go.wait(10)
            return analyze(img)

        monkeypatch.setattr(pipeline, "analyze", run)


@pytest.fixture
def authority(client, monkeypatch):
    return _install_authority(monkeypatch)


@pytest.fixture
def phone():
    """Requests that wait for their answer while the test goes on."""
    with ThreadPoolExecutor(4) as pool:
        yield pool


def _until(condition):
    deadline = time.monotonic() + 10
    while not condition():
        assert time.monotonic() < deadline
        time.sleep(0.005)


def _job(part="confirm"):
    (job,) = (job for key, job in main._live_jobs._jobs.items() if key[2] == part)
    return job


def _live_requests():
    return sum(main._live_quota._counts.values())


def test_a_retry_joins_the_running_job(client, authority, monkeypatch, phone):
    monkeypatch.setattr(main, "INFER_MAX_INFLIGHT", 1)
    worker = _Worker(monkeypatch, 200)
    headers = _pass()
    first = phone.submit(client.post, CONFIRM, files=_frames(200, 201), headers=headers)
    assert worker.reached.wait(10)
    # The server is full, but the retry's photos already have their slot.
    with client.stream("POST", CONFIRM, files=_frames(200, 201), headers=headers | STREAM) as retry:
        assert retry.status_code == 200
        assert main._inference_inflight == 1
        assert client.post(CONFIRM, files=_frames(202), headers=_pass()).status_code == 503
        # Other photos under the same id are not a retry.
        assert client.post(CONFIRM, files=_frames(202), headers=headers).status_code == 409
        worker.go.set()
        assert '"event":"done"' in retry.read().decode()
    assert first.result(10).status_code == 200
    assert worker.seen == [200, 201]
    assert len(authority.consumes) == 1
    assert _live_requests() == 1
    assert main._inference_inflight == 0


def test_two_requests_arriving_together_start_one_job(client, authority, monkeypatch, phone):
    seen = _count_inference(monkeypatch)
    together = threading.Barrier(2, timeout=10)
    decode = live_confirm._decode_frames

    def both_uploaded(m, frames):
        together.wait()
        return decode(m, frames)

    monkeypatch.setattr(live_confirm, "_decode_frames", both_uploaded)
    headers = _pass()
    sent = [phone.submit(client.post, CONFIRM, files=_frames(200), headers=headers) for _ in range(2)]
    answers = [request.result(10) for request in sent]
    assert [answer.status_code for answer in answers] == [200, 200]
    assert answers[0].json() == answers[1].json()
    assert seen == [200] and len(authority.consumes) == 1
    assert _live_requests() == 1
    assert main._inference_inflight == 0


def test_other_photos_wait_for_the_one_being_judged(client, authority, monkeypatch, phone):
    lookups = _install_plantnet(monkeypatch)
    worker = _Worker(monkeypatch, 240)
    headers = _pass()
    first = phone.submit(client.post, IDENTIFY, files=_wide(240), headers=headers)
    assert worker.reached.wait(10)
    assert client.post(IDENTIFY, files=_wide(241), headers=headers).status_code == 409
    worker.go.set()
    assert first.result(10).json()["available"] is True
    assert worker.seen == [240] and lookups == ["auto"]


def test_other_photos_are_refused_without_a_slot(client, authority, monkeypatch):
    headers = _pass()
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    monkeypatch.setattr(main, "_try_admit_inference", lambda ip: pytest.fail("claimed a slot"))
    assert client.post(CONFIRM, files=_frames(201), headers=headers).status_code == 409


def test_other_photos_that_arrive_late_do_not_replace_the_answer(
    client, authority, monkeypatch, phone,
):
    """They were read before the pass was used, and are judged by what it is now."""
    decode = live_confirm._decode_frames
    read, go = threading.Event(), threading.Event()

    def slow(m, frames):
        images = decode(m, frames)
        if images[0].width == 201:
            read.set()
            assert go.wait(10)
        return images

    monkeypatch.setattr(live_confirm, "_decode_frames", slow)
    seen = _count_inference(monkeypatch)
    headers = _pass()
    late = phone.submit(client.post, CONFIRM, files=_frames(201), headers=headers)
    assert read.wait(10)
    answer = client.post(CONFIRM, files=_frames(200), headers=headers)
    go.set()
    assert late.result(10).status_code == 409
    assert client.post(CONFIRM, files=_frames(200), headers=headers).json() == answer.json()
    assert seen == [200] and authority.used == 1 and _live_requests() == 1


def test_the_same_photos_in_another_order_are_other_photos(client, authority, monkeypatch):
    """An answer belongs to a place in the batch: a shuffled one would mix up the leaves."""
    seen = _count_inference(monkeypatch)
    headers = _pass()
    assert client.post(CONFIRM, files=_frames(200, 201), headers=headers).status_code == 200
    assert client.post(CONFIRM, files=_frames(201, 200), headers=headers).status_code == 409
    assert seen == [200, 201]


def test_a_repeated_answer_does_not_use_up_the_daily_limit(client, authority, monkeypatch):
    monkeypatch.setattr(main._live_quota, "limit", 1)
    headers = _pass()
    for _ in range(3):
        assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    # A new pass is turned away before its photos are read.
    monkeypatch.setattr(live_confirm, "_read_frames", lambda request: pytest.fail("read an upload"))
    refused = client.post(CONFIRM, files=_frames(200), headers=_pass())
    assert refused.status_code == 429
    assert authority.used == 1


def test_an_answer_is_kept_for_fifteen_minutes(client, authority, monkeypatch):
    assert live_jobs.ANSWER_SECONDS == 15 * 60
    headers = _pass()
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200

    async def seconds_left():
        return _job()._expiry.when() - asyncio.get_running_loop().time()

    assert 15 * 60 - 10 < client.portal.call(seconds_left) <= 15 * 60

    monkeypatch.setattr(live_jobs, "ANSWER_SECONDS", 0)
    late = _pass()
    assert client.post(CONFIRM, files=_frames(201), headers=late).status_code == 200
    _until(lambda: len(main._live_jobs) == 1)
    seen = _count_inference(monkeypatch)
    assert client.post(CONFIRM, files=_frames(201), headers=late).status_code == 409
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    assert seen == [] and authority.used == 2


def test_only_the_latest_passes_are_kept(client, authority, monkeypatch):
    assert live_jobs.MAX_PASSES == 200
    monkeypatch.setattr(live_jobs, "MAX_PASSES", 2)
    lookups = _install_plantnet(monkeypatch)
    passes = [_pass() for _ in range(3)]
    for headers in passes:
        assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
        # A pass's two answers count as one pass.
        assert client.post(IDENTIFY, files=_wide(), headers=headers).status_code == 200
    assert len({key[:2] for key in main._live_jobs._jobs}) == 2
    again = [client.post(CONFIRM, files=_frames(200), headers=headers).status_code for headers in passes]
    assert again == [409, 200, 200]
    assert authority.used == 3 and len(lookups) == 3


@pytest.mark.parametrize("free", ["no_plant", "refunded"])
def test_free_answers_make_room_before_a_paid_one(client, authority, monkeypatch, free):
    """Anybody can send photos that cost nothing. They push out each other, not a paid scan."""
    monkeypatch.setattr(live_jobs, "MAX_PASSES", 3)
    monkeypatch.setattr(main, "LIVE_SCAN_ACCESS", "all")
    _install_plantnet(monkeypatch)
    paid = _pass()
    assert client.post(CONFIRM, files=_frames(200), headers=paid).status_code == 200
    named = _pass()
    assert client.post(IDENTIFY, files=_wide(), headers=named).status_code == 200
    if free == "no_plant":
        _reject_photos(monkeypatch)
    else:
        monkeypatch.setattr(plantnet, "identify_species", lambda *_a, **_kw: {
            "available": False, "source": "budget_exhausted", "results": [], "_upstream_attempted": False,
        })
    guests = [{"X-Idempotency-Key": str(uuid4())} for _ in range(4)]
    for guest in guests:
        assert client.post(IDENTIFY, files=_wide(), headers=guest).json()["available"] is False
    assert sum(main._guest_feature_counts.values()) == 0
    kept = [key[1] for key in main._live_jobs._jobs]
    assert kept == [headers["X-Idempotency-Key"] for headers in (paid, named, guests[-1])]
    monkeypatch.setattr(main, "_try_admit_inference", lambda ip: pytest.fail("judged again"))
    assert client.post(CONFIRM, files=_frames(200), headers=paid).status_code == 200
    assert client.post(IDENTIFY, files=_wide(), headers=named).json()["available"] is True


def test_a_running_pass_is_not_dropped_to_make_room(client, authority, monkeypatch, phone):
    monkeypatch.setattr(live_jobs, "MAX_PASSES", 1)
    worker = _Worker(monkeypatch, 200)
    headers = _pass()
    first = phone.submit(client.post, CONFIRM, files=_frames(200), headers=headers)
    assert worker.reached.wait(10)
    # A later pass ends first: its time is up before the worker is free.
    monkeypatch.setattr(main, "LIVE_PASS_TIMEOUT", 0.1)
    assert client.post(CONFIRM, files=_frames(201), headers=_pass()).status_code == 504
    assert _job().state is live_jobs.State.RUNNING
    with client.stream("POST", CONFIRM, files=_frames(200), headers=headers | STREAM) as retry:
        assert retry.status_code == 200
        worker.go.set()
        assert '"event":"done"' in retry.read().decode()
    assert first.result(10).status_code == 200
    assert worker.seen == [200]


def test_a_failed_job_that_runs_again_does_not_expire_meanwhile(
    client, authority, monkeypatch, phone,
):
    headers = _pass()
    with monkeypatch.context() as crashing:
        crashing.setattr(main.pipeline, "analyze", lambda img: 1 / 0)
        assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 500
    expiry = _job()._expiry
    worker = _Worker(monkeypatch, 200)
    again = phone.submit(client.post, CONFIRM, files=_frames(200), headers=headers)
    assert worker.reached.wait(10)
    assert expiry.cancelled() and _job()._expiry is None
    worker.go.set()
    assert again.result(10).status_code == 200 and _job()._expiry is not None


def test_a_failed_pass_runs_again_twice_without_a_charge(client, authority, monkeypatch):
    analyze = main.pipeline.analyze
    seen = []

    def crash(img):
        seen.append(img.width)
        if img.width == 201:
            raise RuntimeError("do not expose")
        return analyze(img)

    monkeypatch.setattr(main.pipeline, "analyze", crash)
    headers = _pass()
    for _ in range(3):
        failed = client.post(CONFIRM, files=_frames(200, 201), headers=headers)
        assert failed.status_code == 500 and failed.json()["detail"] == "live_analysis_failed"
        assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 409
    over = client.post(CONFIRM, files=_frames(200, 201), headers=headers)
    assert over.status_code == 409 and over.json()["detail"] == "operation_already_consumed"
    # The first photo kept its answer from the first run.
    assert seen == [200, 201, 201, 201]
    assert len(authority.consumes) == 1 and _live_requests() == 1
    assert main._inference_inflight == 0


def test_a_run_that_recovers_answers_the_whole_pass(client, authority, monkeypatch):
    seen = _install_frontier(monkeypatch)
    _uncertain_for(monkeypatch, {200})
    analyze = main.pipeline.analyze
    crashes = [RuntimeError("once")]

    def crash_once(img):
        if img.width == 201 and crashes:
            raise crashes.pop()
        return analyze(img)

    monkeypatch.setattr(main.pipeline, "analyze", crash_once)
    headers = _pass()
    assert client.post(CONFIRM, files=_frames(200, 201), headers=headers).status_code == 500
    body = client.post(CONFIRM, files=_frames(200, 201), headers=headers).json()
    assert [result["family"] for result in body["results"]] == ["frontier", "gamma"]
    # Frontier belongs to the run that answered, and a repeat does not call it again.
    assert body["frontier"]["status"] == "ran" and seen == [200]
    assert client.post(CONFIRM, files=_frames(200, 201), headers=headers).json() == body
    assert seen == [200] and authority.used == 1


def test_a_pass_has_one_deadline_and_its_slot_waits_for_the_worker(
    client, authority, monkeypatch, caplog,
):
    assert main.LIVE_PASS_TIMEOUT == 45
    monkeypatch.setattr(main, "LIVE_PASS_TIMEOUT", 0.5)
    worker = _Worker(monkeypatch, 200)
    headers = _pass()
    late = client.post(CONFIRM, files=_frames(200), headers=headers)
    assert late.status_code == 504 and late.json()["detail"] == "live_analysis_timeout"
    assert "Live pass job failed: live_analysis_timeout" in caplog.messages
    # The thread is still on that photo, so its place is not free yet.
    assert worker.reached.is_set() and main._inference_inflight == 1
    worker.go.set()
    _until(lambda: main._inference_inflight == 0)
    monkeypatch.setattr(main, "LIVE_PASS_TIMEOUT", 45)
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    assert authority.used == 1


def test_waiting_for_the_worker_counts(client, authority, monkeypatch):
    monkeypatch.setattr(main, "LIVE_PASS_TIMEOUT", 0.2)
    seen = _count_inference(monkeypatch)
    free = threading.Event()
    busy = main._get_inference_executor().submit(free.wait, 10)
    try:
        assert client.post(CONFIRM, files=_frames(200), headers=_pass()).status_code == 504
        # The photo never reached the worker and was taken off its queue.
        assert main._inference_inflight == 0
    finally:
        free.set()
    assert busy.result(10) and seen == []


def test_frontier_gets_the_time_gamma_left(client, authority, monkeypatch):
    seen = _install_frontier(monkeypatch)
    _uncertain_for(monkeypatch, {200, 201})
    # Gamma doubts 201 more, so that one goes first and the clock stops 200.
    slow = _Worker(monkeypatch, 200, pipeline=main.pipeline_frontier)
    monkeypatch.setattr(main, "LIVE_PASS_TIMEOUT", 2.0)
    started = time.monotonic()
    response = client.post(CONFIRM, files=_frames(200, 201), headers=_pass())
    assert time.monotonic() - started < 5
    slow.go.set()
    assert response.status_code == 200
    body = response.json()
    assert body["frontier"]["status"] == "timeout" and body["frontier"]["requested"] == 2
    assert [item["index"] for item in body["frontier"]["frames"]] == [1]
    assert [result["family"] for result in body["results"]] == ["gamma", "frontier"]
    assert slow.seen == [201, 200] and seen[0] == 201


def test_a_photo_scan_takes_its_turn_between_two_leaves(client, authority, monkeypatch, phone):
    worker = _Worker(monkeypatch, 200)
    request = phone.submit(client.post, CONFIRM, files=_frames(200, 201), headers=_pass())
    assert worker.reached.wait(10)
    scan = main._get_inference_executor().submit(worker.seen.append, "photo scan")
    worker.go.set()
    assert request.result(10).status_code == 200
    scan.result(10)
    assert worker.seen == [200, "photo scan", 201]


def test_a_phone_that_leaves_does_not_stop_its_pass(client, authority, monkeypatch):
    worker = _Worker(monkeypatch, 200)
    headers = _pass()
    with client.stream("POST", CONFIRM, files=_frames(200, 201), headers=headers | STREAM) as gone:
        assert "accepted" in next(gone.iter_lines())
        assert worker.reached.wait(10)
    worker.go.set()
    _until(lambda: _job().state is live_jobs.State.DONE)
    back = client.post(CONFIRM, files=_frames(200, 201), headers=headers)
    assert back.status_code == 200 and len(back.json()["results"]) == 2
    assert worker.seen == [200, 201] and len(authority.consumes) == 1
    assert main._inference_inflight == 0


def test_a_phone_that_leaves_before_the_charge_is_served_when_it_returns(
    client, authority, monkeypatch,
):
    seen = _count_inference(monkeypatch)
    consume = authority.consume
    asked, answer = threading.Event(), threading.Event()

    def slow(**kwargs):
        asked.set()
        assert answer.wait(10)
        return consume(**kwargs)

    monkeypatch.setattr(authority, "consume", slow)
    headers = _pass()
    request = client.build_request("POST", CONFIRM, files=_frames(200), headers=headers)
    upload = {"type": "http.request", "body": request.read()}

    async def receive():
        return upload

    async def send(message):
        pytest.fail("nobody is there")

    connection = client.portal.start_task_soon(main.app, {
        "type": "http", "http_version": "1.1", "method": "POST", "scheme": "http",
        "path": CONFIRM, "raw_path": CONFIRM.encode(), "root_path": "", "query_string": b"",
        "headers": [(name.lower().encode(), value.encode()) for name, value in request.headers.items()],
        "client": ("testclient", 1), "server": ("testserver", 80), "state": {},
    }, receive, send)
    assert asked.wait(10)
    connection.cancel()
    answer.set()
    _until(lambda: _job().state is live_jobs.State.DONE)
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    assert seen == [200] and authority.used == 1 and len(authority.consumes) == 1


def test_uploads_of_one_pass_are_bounded(client, authority, monkeypatch, phone):
    worker = _Worker(monkeypatch, 200)
    headers = _pass()
    first = phone.submit(client.post, CONFIRM, files=_frames(200), headers=headers)
    assert worker.reached.wait(10)
    job = _job()
    job.uploads = live_confirm.MAX_RETRY_UPLOADS
    refused = client.post(CONFIRM, files=_frames(200), headers=headers)
    assert refused.status_code == 503 and refused.headers["retry-after"]
    job.uploads = 0
    worker.go.set()
    assert first.result(10).status_code == 200
    assert client.post(CONFIRM, files=_frames(200), headers=headers).status_code == 200
    assert job.uploads == 0


@pytest.mark.parametrize("fails", [False, True])
def test_photos_are_dropped_when_the_job_ends(client, authority, monkeypatch, fails):
    analyze = main.pipeline.analyze
    photos = []

    def remember(img):
        photos.append(weakref.ref(img))
        if fails and img.width == 201:
            raise RuntimeError
        return analyze(img)

    monkeypatch.setattr(main.pipeline, "analyze", remember)
    # pytest's log capture would keep the traceback and every frame in it.
    monkeypatch.setattr(live_jobs.logger, "exception", lambda *_: None)
    response = client.post(CONFIRM, files=_frames(200, 201), headers=_pass())
    assert response.status_code == (500 if fails else 200)
    assert len(main._live_jobs) == 1 and len(photos) == 2
    # The worker thread lets go of its last photo when it takes other work.
    main._get_inference_executor().submit(int).result(10)
    gc.collect()
    assert [photo() for photo in photos] == [None, None]


def test_a_pass_belongs_to_who_pays_for_it(client, authority, monkeypatch):
    """Somebody else with the same id and photos does not see the stored answer."""
    monkeypatch.setattr(main, "LIVE_SCAN_ACCESS", "all")
    seen = _count_inference(monkeypatch)
    same_id = {"X-Idempotency-Key": str(uuid4())}
    for who in (_auth("admin"), _auth("member"), {}):
        for _ in range(2):
            assert client.post(CONFIRM, files=_frames(200), headers=who | same_id).status_code == 200
    assert seen == [200] * 3
    assert authority.used == 2 and len(authority.consumes) == 2


def test_a_guest_pass_survives_a_change_of_network(client, authority, monkeypatch):
    """The phone goes from Wi-Fi to a mobile address whose guest scan is already used."""
    monkeypatch.setattr(main, "LIVE_SCAN_ACCESS", "all")
    lookups = _install_plantnet(monkeypatch)
    seen = _count_inference(monkeypatch)

    def send_from(address, path, files, pass_id):
        monkeypatch.setattr(client._transport, "client", (address, 1))
        return client.post(path, files=files, headers={"X-Idempotency-Key": pass_id})

    wifi, mobile = "203.0.113.7", "198.51.100.1"
    pass_id = str(uuid4())
    assert send_from(mobile, CONFIRM, _frames(300), str(uuid4())).status_code == 200
    confirmed = send_from(wifi, CONFIRM, _frames(200), pass_id)
    again = send_from(mobile, CONFIRM, _frames(200), pass_id)
    assert confirmed.status_code == again.status_code == 200 and again.json() == confirmed.json()
    assert send_from(mobile, IDENTIFY, _wide(), pass_id).json()["available"] is True
    assert seen == [300, 200, 240] and lookups == ["auto"]
    # The id is no way round the allowance: other photos are not this pass.
    assert send_from(mobile, CONFIRM, _frames(201), pass_id).status_code == 409
    assert {who: used for (_, _, who), used in main._guest_feature_counts.items()} == {
        wifi: 1, mobile: 1,
    }


def test_shutdown_stops_the_running_job_and_forgets_the_answers(client, authority, monkeypatch, phone):
    _reject_photos(monkeypatch)
    worker = _Worker(monkeypatch, 200)
    assert client.post(CONFIRM, files=_frames(201), headers=_pass()).status_code == 200
    running = phone.submit(client.post, CONFIRM, files=_frames(200, 202), headers=_pass())
    assert worker.reached.wait(10)
    client.portal.call(main._live_jobs.close)
    stopped = running.result(10)
    assert stopped.status_code == 503 and stopped.json()["detail"] == "live_analysis_failed"
    assert len(main._live_jobs) == 0
    worker.go.set()
    _until(lambda: main._inference_inflight == 0)
    assert worker.seen == [201, 200]
