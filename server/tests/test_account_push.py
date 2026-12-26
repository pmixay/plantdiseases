"""Forum events ask the account service for a push wake-up, with ids only."""

from __future__ import annotations

import io
import json
import urllib.error
import uuid

import pytest
from PIL import Image

import account_push


def _actor(label: str) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"test-account:{label}"))


def _png() -> bytes:
    buf = io.BytesIO()
    Image.new("RGB", (240, 180), (30, 120, 40)).save(buf, format="PNG")
    return buf.getvalue()


# ── who an event is news for ────────────────────────────────────────────


@pytest.mark.parametrize(
    ("event", "payload", "expected"),
    [
        (
            "answer_created",
            {"actor_id": "helper", "post_author_id": "asker", "parent_author_id": None},
            ["asker"],
        ),
        (
            "answer_created",
            {"actor_id": "helper", "post_author_id": "asker", "parent_author_id": "other"},
            ["asker", "other"],
        ),
        # Replying under your own post to someone else's answer.
        (
            "answer_created",
            {"actor_id": "asker", "post_author_id": "asker", "parent_author_id": "helper"},
            ["helper"],
        ),
        # Answering your own question, or your own answer, is news for nobody.
        (
            "answer_created",
            {"actor_id": "asker", "post_author_id": "asker", "parent_author_id": "asker"},
            [],
        ),
        (
            "answer_created",
            {"actor_id": "helper", "post_author_id": "asker", "parent_author_id": "asker"},
            ["asker"],
        ),
        ("answer_accepted", {"actor_id": "asker", "author_id": "helper"}, ["helper"]),
        ("answer_accepted", {"actor_id": "asker", "author_id": None}, []),
        ("post_created", {"actor_id": "asker"}, []),
        ("post_liked", {"actor_id": "fan", "author_id": "asker"}, []),
        ("answer_deleted", {"actor_id": "helper"}, []),
    ],
)
def test_recipients(event, payload, expected):
    assert account_push.recipients(event, payload) == expected


# ── the request to the account service ──────────────────────────────────


class FakeResponse:
    def __init__(self, status: int = 202) -> None:
        self.status = status

    def read(self, _limit: int = -1) -> bytes:
        return b'{"status":"accepted","queued":1}'

    def __enter__(self):
        return self

    def __exit__(self, *_exc) -> None:
        return None


class Clock:
    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


@pytest.fixture
def wire(monkeypatch):
    """Captures what the client sends; ``wire.fail`` makes the next calls fail."""

    class Wire:
        def __init__(self) -> None:
            self.requests: list = []
            self.fail: BaseException | None = None

        def open(self, request, *, timeout: float):
            self.requests.append((request, timeout))
            if self.fail is not None:
                raise self.fail
            return FakeResponse()

    captured = Wire()
    monkeypatch.setattr(account_push, "_open_no_redirect", captured.open)
    return captured


def _client(clock: Clock | None = None) -> account_push.PushNotifyClient:
    return account_push.PushNotifyClient(
        base_url="http://prod-account-api:8000/",
        service_token="s" * 40,
        clock=clock or Clock(),
    )


def test_the_request_names_actors_and_a_kind_and_nothing_else(wire):
    asker, helper = _actor("asker"), _actor("helper")

    assert _client().notify([asker, helper, asker.upper(), "not-an-actor", None]) is True

    (request, timeout), = wire.requests
    assert request.full_url == "http://prod-account-api:8000/v1/internal/push/notify"
    assert request.get_method() == "POST"
    assert request.get_header("X-internal-service-token") == "s" * 40
    assert request.get_header("Content-type") == "application/json"
    assert timeout == account_push.TIMEOUT_SECONDS
    assert json.loads(request.data) == {
        "kind": "forum_activity",
        "actor_ids": [asker, helper],
    }


def test_nothing_is_sent_without_a_valid_actor(wire):
    assert _client().notify([]) is False
    assert _client().notify(["", "nobody"]) is False
    assert wire.requests == []


def test_a_long_list_is_capped(wire):
    _client().notify([str(uuid.uuid4()) for _ in range(40)])

    (request, _timeout), = wire.requests
    assert len(json.loads(request.data)["actor_ids"]) == account_push.MAX_ACTORS_PER_REQUEST


def _http_error(code: int) -> urllib.error.HTTPError:
    return urllib.error.HTTPError(
        "http://prod-account-api:8000/v1/internal/push/notify", code, "x", None, io.BytesIO(b"{}")
    )


def test_an_account_service_with_push_off_is_left_alone_for_a_while(wire):
    clock = Clock()
    client = _client(clock)
    wire.fail = _http_error(503)

    assert client.notify([_actor("asker")]) is False
    assert client.notify([_actor("asker")]) is False
    assert len(wire.requests) == 1

    wire.fail = None
    clock.now += account_push.OFF_SECONDS - 1
    assert client.notify([_actor("asker")]) is False
    clock.now += 1
    assert client.notify([_actor("asker")]) is True
    assert len(wire.requests) == 2


@pytest.mark.parametrize(
    "failure", [OSError("down"), urllib.error.URLError("refused"), TimeoutError()]
)
def test_an_unreachable_account_service_is_retried_sooner(wire, failure):
    clock = Clock()
    client = _client(clock)
    wire.fail = failure

    assert client.notify([_actor("asker")]) is False
    assert client.notify([_actor("asker")]) is False
    assert len(wire.requests) == 1

    wire.fail = None
    clock.now += account_push.UNREACHABLE_SECONDS
    assert client.notify([_actor("asker")]) is True


def test_any_other_refusal_is_a_plain_failure(wire):
    wire.fail = _http_error(401)

    assert _client().notify([_actor("asker")]) is False


def test_no_client_without_account_configuration(monkeypatch):
    for name in ("ENVIRONMENT", "ACCOUNT_ISSUER", "INTERNAL_SERVICE_TOKEN_FILE"):
        monkeypatch.delenv(name, raising=False)

    assert account_push.PushNotifyClient.from_env() is None


def test_a_client_is_built_from_the_shared_account_settings(monkeypatch, tmp_path):
    token_file = tmp_path / "internal-token"
    token_file.write_text("t" * 48 + "\n", encoding="ascii")
    token_file.chmod(0o440)
    monkeypatch.setenv("ENVIRONMENT", "production")
    monkeypatch.setenv("ACCOUNT_ISSUER", "https://plants.example/id")
    monkeypatch.setenv("ACCOUNT_INTERNAL_BASE_URL", "http://prod-account-api:8000")
    monkeypatch.setenv("INTERNAL_SERVICE_TOKEN_FILE", str(token_file))

    client = account_push.PushNotifyClient.from_env()

    assert client is not None
    assert client.base_url == "http://prod-account-api:8000"
    assert client.service_token == "t" * 48

    # A public cleartext origin is never used for the private call.
    monkeypatch.setenv("ACCOUNT_INTERNAL_BASE_URL", "http://plants.example")
    assert account_push.PushNotifyClient.from_env() is None


# ── forum writes ────────────────────────────────────────────────────────


class RecordingClient:
    def __init__(self) -> None:
        self.calls: list[list[str]] = []

    def notify(self, actor_ids, *, kind: str = "forum_activity") -> bool:
        assert kind == "forum_activity"
        self.calls.append(list(actor_ids))
        return True


@pytest.fixture
def forum(community_store):
    import community_forum

    community_forum.init_db()
    return community_forum


@pytest.fixture
def pushed(monkeypatch) -> RecordingClient:
    client = RecordingClient()
    monkeypatch.setattr(account_push, "push_client", client)
    # Inline instead of the background thread, so a test sees the call at once.
    monkeypatch.setattr(account_push, "_run_in_background", lambda task: task())
    account_push.install_hooks()
    return client


def _question(forum, author: str = "asker") -> dict:
    media = forum.store_media(actor_id=_actor(author), image_bytes=_png())
    return forum.create_post(
        actor_id=_actor(author),
        nickname=author.title(),
        kind="question",
        title="White fuzz on my jade plant",
        body="Cottony clumps at the base of the leaves",
        space="succulents",
        media_ids=[media["media_id"]],
    )


def _answer(forum, post: dict, author: str, parent: dict | None = None) -> dict:
    return forum.create_answer(
        actor_id=_actor(author),
        nickname=author.title(),
        post_id=post["id"],
        body="Looks like mealybugs, wipe them off with alcohol",
        parent_id=parent["id"] if parent else None,
    )


def test_the_hook_is_installed_with_the_app_and_only_once():
    import community_forum
    import main  # noqa: F401 - importing the app installs the hooks

    account_push.install_hooks()

    assert community_forum.event_listeners.count(account_push._on_event) == 1


def test_an_answer_wakes_the_post_author_only(forum, pushed):
    post = _question(forum)
    assert pushed.calls == []

    _answer(forum, post, "helper")

    assert pushed.calls == [[_actor("asker")]]


def test_a_reply_wakes_the_post_author_and_the_answer_author(forum, pushed):
    post = _question(forum)
    answer = _answer(forum, post, "helper")
    pushed.calls.clear()

    _answer(forum, post, "third", parent=answer)

    assert pushed.calls == [[_actor("asker"), _actor("helper")]]


def test_the_author_replying_under_their_own_post_wakes_only_the_other_side(forum, pushed):
    post = _question(forum)
    answer = _answer(forum, post, "helper")
    pushed.calls.clear()

    _answer(forum, post, "asker", parent=answer)

    assert pushed.calls == [[_actor("helper")]]


def test_a_reply_past_the_deepest_level_wakes_whoever_it_is_filed_under(forum, pushed):
    post = _question(forum)
    parent = _answer(forum, post, "helper")
    chain = [parent]
    authors = ["level1", "level2", "level3", "level4"]
    for author in authors:
        parent = _answer(forum, post, author, parent=parent)
        chain.append(parent)
    feeds = {
        author: {item["answer_id"] for item in forum.activity_for(_actor(author))["items"]}
        for author in ["helper", *authors]
    }
    # Every author the store lists the last reply for was woken for it, and
    # nobody was woken for a reply their own feed does not show.
    last_reply = chain[-1]["id"]
    woken = set(pushed.calls[-1]) - {_actor("asker")}
    assert woken == {_actor(author) for author, ids in feeds.items() if last_reply in ids}


def test_answering_your_own_question_wakes_nobody(forum, pushed):
    post = _question(forum)

    _answer(forum, post, "asker")

    assert pushed.calls == []


def test_accepting_an_answer_wakes_its_author(forum, pushed):
    post = _question(forum)
    answer = _answer(forum, post, "helper")
    pushed.calls.clear()

    forum.accept_answer(actor_id=_actor("asker"), post_id=post["id"], answer_id=answer["id"])
    assert pushed.calls == [[_actor("helper")]]

    # Clearing the accepted answer is not news.
    forum.accept_answer(actor_id=_actor("asker"), post_id=post["id"], answer_id=None)
    assert pushed.calls == [[_actor("helper")]]


def test_a_like_or_a_new_post_wakes_nobody(forum, pushed):
    post = _question(forum)
    forum.set_post_like(actor_id=_actor("fan"), post_id=post["id"], liked=True)

    assert pushed.calls == []


def test_a_failing_push_request_never_breaks_the_forum_write(forum, monkeypatch):
    class Exploding:
        def notify(self, *_args, **_kwargs):
            raise RuntimeError("account service on fire")

    monkeypatch.setattr(account_push, "push_client", Exploding())
    account_push.install_hooks()
    post = _question(forum)

    answer = _answer(forum, post, "helper")

    assert answer["id"]
    # Let the background task finish so it cannot outlive the test's patches.
    account_push._executor.submit(lambda: None).result(timeout=5)


def test_without_an_account_service_the_hook_does_nothing(forum, monkeypatch):
    monkeypatch.setattr(account_push, "push_client", None)
    started: list = []
    monkeypatch.setattr(account_push, "_run_in_background", started.append)
    account_push.install_hooks()
    post = _question(forum)

    _answer(forum, post, "helper")

    assert started == []


def test_a_full_queue_drops_the_event_instead_of_blocking(monkeypatch, caplog):
    import threading

    monkeypatch.setattr(account_push, "_pending", threading.BoundedSemaphore(1))
    release = threading.Event()
    ran: list[int] = []

    account_push._run_in_background(lambda: release.wait(5))
    account_push._run_in_background(lambda: ran.append(1))
    release.set()
    account_push._executor.submit(lambda: None).result(timeout=5)

    assert ran == []
    assert "queue is full" in caplog.text
