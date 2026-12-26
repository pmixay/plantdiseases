"""Push wake-ups: the FCM sender's wire format and the durable delivery queue."""

from __future__ import annotations

import json
import logging
import urllib.parse
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path

import jwt
import pytest
from app.config import Settings
from app.db.models import Account, PushDevice, PushNotificationJob
from app.db.models import Session as AccountSession
from app.db.repository import AccountRepository
from app.push_sender import (
    FCM_SCOPE,
    TOKEN_URL,
    FcmSender,
    HttpReply,
    PushCredentialError,
    PushOutcome,
    PushResult,
    build_push_sender,
    classify_send_reply,
    load_service_account_key,
    push_delivery_state,
)
from app.security.push_crypto import PushTokenProtector
from app.services.push_delivery import (
    KIND_FORUM_ACTIVITY,
    LEASE,
    MAX_JOB_AGE,
    MESSAGE_TTL_SECONDS,
    PushDeliveryService,
    retry_delay_seconds,
)
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from sqlalchemy import select
from sqlalchemy.engine import Engine
from sqlalchemy.orm import Session, sessionmaker

from tests.account.push_support import RecordingPushSender

NOW = datetime(2030, 3, 15, 12, 0, tzinfo=UTC)
PROJECT = "synthetic-plants-1"
CLIENT_EMAIL = "firebase-adminsdk-test@synthetic-plants-1.iam.gserviceaccount.com"
SEND_URL = f"https://fcm.googleapis.com/v1/projects/{PROJECT}/messages:send"


# ── the service-account key ─────────────────────────────────────────────


@pytest.fixture(scope="module")
def rsa_key() -> rsa.RSAPrivateKey:
    return rsa.generate_private_key(public_exponent=65537, key_size=2048)


def _pem(key) -> str:
    return key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ).decode("ascii")


def _key_document(key, **overrides) -> dict:
    document = {
        "type": "service_account",
        "project_id": PROJECT,
        "private_key_id": "synthetic-key-id",
        "private_key": _pem(key),
        "client_email": CLIENT_EMAIL,
        "token_uri": TOKEN_URL,
    }
    document.update(overrides)
    return {name: value for name, value in document.items() if value is not None}


def _write_key(tmp_path: Path, document: dict, *, mode: int = 0o400) -> Path:
    path = tmp_path / "fcm-service-account.json"
    path.write_text(json.dumps(document), encoding="utf-8")
    path.chmod(mode)
    return path


def test_a_firebase_key_file_loads(tmp_path, rsa_key):
    key = load_service_account_key(
        _write_key(tmp_path, _key_document(rsa_key)), require_private_file=True
    )

    assert key.project_id == PROJECT
    assert key.client_email == CLIENT_EMAIL
    assert key.private_key_id == "synthetic-key-id"


@pytest.mark.parametrize(
    "overrides",
    [
        {"type": "authorized_user"},
        {"project_id": None},
        {"project_id": "Not A Project"},
        {"client_email": "not-an-address"},
        {"private_key": "not a key"},
        {"private_key": None},
        # The grant only ever goes to Google's token endpoint.
        {"token_uri": "https://tokens.example.test/token"},
    ],
)
def test_a_key_file_that_is_not_a_usable_firebase_key_is_refused(tmp_path, rsa_key, overrides):
    path = _write_key(tmp_path, _key_document(rsa_key, **overrides))

    with pytest.raises(PushCredentialError) as refused:
        load_service_account_key(path, require_private_file=True)

    assert "BEGIN" not in str(refused.value)


def test_a_key_that_is_not_rsa_is_refused(tmp_path):
    curve_key = ec.generate_private_key(ec.SECP256R1())

    with pytest.raises(PushCredentialError):
        load_service_account_key(
            _write_key(tmp_path, _key_document(curve_key)), require_private_file=True
        )


def test_a_key_file_others_can_read_is_refused_outside_tests(tmp_path, rsa_key):
    path = _write_key(tmp_path, _key_document(rsa_key), mode=0o440)

    with pytest.raises(PushCredentialError):
        load_service_account_key(path, require_private_file=True)
    assert load_service_account_key(path, require_private_file=False).project_id == PROJECT


def test_a_relative_or_missing_key_path_is_refused(tmp_path):
    with pytest.raises(PushCredentialError):
        load_service_account_key(Path("fcm.json"), require_private_file=True)
    with pytest.raises(PushCredentialError):
        load_service_account_key(tmp_path / "absent.json", require_private_file=True)


def _settings(**extra: str) -> Settings:
    return Settings.from_env(
        {
            "ENVIRONMENT": "test",
            "AUTH_PROVIDER_MODE": "mock",
            "ACCOUNT_ISSUER": "http://beta-account-api:8000",
            "ACCOUNT_AUDIENCE": "plantdiseases-app",
            "ACCOUNT_DATABASE_URL": (
                "postgresql+psycopg://beta:synthetic-test-only@beta-postgres/plantdisease_beta"
            ),
            "ACCOUNT_ALLOW_EPHEMERAL_KEYS": "true",
            **extra,
        }
    )


def test_push_is_off_without_a_key_and_unavailable_with_a_bad_one(tmp_path, rsa_key, caplog):
    unset = _settings()
    assert build_push_sender(unset) is None
    assert push_delivery_state(unset, None) == "disabled"

    broken = _settings(FCM_SERVICE_ACCOUNT_FILE=str(tmp_path / "absent.json"))
    with caplog.at_level(logging.WARNING, logger="plantdiseases.account.push"):
        assert build_push_sender(broken) is None
    assert push_delivery_state(broken, None) == "unavailable"
    assert "FCM_SERVICE_ACCOUNT_FILE rejected" in caplog.text

    good = _settings(
        FCM_SERVICE_ACCOUNT_FILE=str(_write_key(tmp_path, _key_document(rsa_key)))
    )
    sender = build_push_sender(good)
    assert isinstance(sender, FcmSender)
    assert sender.project_id == PROJECT
    assert push_delivery_state(good, sender) == "configured"


# ── the FCM wire format ─────────────────────────────────────────────────


class FakeGoogle:
    """Stands in for Google's token endpoint and FCM's send endpoint."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, bytes, dict[str, str]]] = []
        self.token_reply = HttpReply(
            200, json.dumps({"access_token": "ya29.synthetic-1", "expires_in": 3599}).encode()
        )
        self.send_replies: list[HttpReply] = []
        self.unreachable = False

    def post(self, url: str, body: bytes, headers, timeout: float) -> HttpReply:
        self.calls.append((url, body, dict(headers)))
        if self.unreachable:
            raise OSError("synthetic outage")
        if url == TOKEN_URL:
            return self.token_reply
        if self.send_replies:
            return self.send_replies.pop(0)
        return HttpReply(200, json.dumps({"name": f"projects/{PROJECT}/messages/0:1"}).encode())

    def urls(self) -> list[str]:
        return [url for url, _body, _headers in self.calls]


class Clock:
    def __init__(self, start: float = 1_900_000_000.0) -> None:
        self.now = start

    def __call__(self) -> float:
        return self.now


@pytest.fixture
def google() -> FakeGoogle:
    return FakeGoogle()


@pytest.fixture
def wall() -> Clock:
    return Clock()


@pytest.fixture
def fcm(tmp_path, rsa_key, google, wall) -> FcmSender:
    key = load_service_account_key(
        _write_key(tmp_path, _key_document(rsa_key)), require_private_file=True
    )
    return FcmSender(key, post=google.post, clock=wall)


def _send(sender: FcmSender, token: str = "synthetic-device-token") -> PushResult:
    return sender.send(
        token,
        {"type": "forum_activity", "actor": "3f0f8f3e-0000-4000-8000-000000000001"},
        collapse_key="forum_activity",
        ttl_seconds=86_400,
    )


def test_a_send_is_a_signed_grant_then_one_fcm_request(fcm, google, rsa_key, wall):
    result = _send(fcm)

    assert result == PushResult(PushOutcome.SENT)
    assert google.urls() == [TOKEN_URL, SEND_URL]

    _url, grant_body, grant_headers = google.calls[0]
    assert grant_headers["Content-Type"] == "application/x-www-form-urlencoded"
    form = urllib.parse.parse_qs(grant_body.decode("ascii"))
    assert form["grant_type"] == ["urn:ietf:params:oauth:grant-type:jwt-bearer"]
    assertion = form["assertion"][0]
    assert jwt.get_unverified_header(assertion) == {
        "alg": "RS256",
        "typ": "JWT",
        "kid": "synthetic-key-id",
    }
    claims = jwt.decode(
        assertion,
        rsa_key.public_key(),
        algorithms=["RS256"],
        audience=TOKEN_URL,
        options={"verify_exp": False, "verify_iat": False},
    )
    assert claims == {
        "iss": CLIENT_EMAIL,
        "scope": FCM_SCOPE,
        "aud": TOKEN_URL,
        "iat": int(wall.now),
        "exp": int(wall.now) + 3600,
    }

    _url, send_body, send_headers = google.calls[1]
    assert send_headers["Authorization"] == "Bearer ya29.synthetic-1"
    assert send_headers["Content-Type"].startswith("application/json")
    assert json.loads(send_body) == {
        "message": {
            "token": "synthetic-device-token",
            "data": {
                "type": "forum_activity",
                "actor": "3f0f8f3e-0000-4000-8000-000000000001",
            },
            "android": {
                "priority": "HIGH",
                "ttl": "86400s",
                "collapse_key": "forum_activity",
            },
        }
    }


def test_the_access_token_is_reused_until_shortly_before_it_expires(fcm, google, wall):
    _send(fcm)
    _send(fcm)
    assert google.urls() == [TOKEN_URL, SEND_URL, SEND_URL]

    wall.now += 3599 - 300 + 1
    google.token_reply = HttpReply(
        200, json.dumps({"access_token": "ya29.synthetic-2", "expires_in": 3599}).encode()
    )
    _send(fcm)

    assert google.urls()[3:] == [TOKEN_URL, SEND_URL]
    assert google.calls[-1][2]["Authorization"] == "Bearer ya29.synthetic-2"


def test_a_refused_access_token_is_dropped_and_asked_for_again(fcm, google):
    google.send_replies = [
        HttpReply(401, json.dumps({"error": {"code": 401, "status": "UNAUTHENTICATED"}}).encode())
    ]

    assert _send(fcm) == PushResult(PushOutcome.RETRY, "fcm_unauthenticated")
    assert _send(fcm).outcome is PushOutcome.SENT
    assert google.urls() == [TOKEN_URL, SEND_URL, TOKEN_URL, SEND_URL]


@pytest.mark.parametrize(
    "token_reply",
    [
        HttpReply(400, b'{"error":"invalid_grant","error_description":"Invalid JWT Signature."}'),
        HttpReply(200, b"not json"),
        HttpReply(200, b'{"expires_in": 3599}'),
        HttpReply(200, b'{"access_token": "", "expires_in": 3599}'),
    ],
)
def test_no_message_is_sent_when_google_issues_no_token(fcm, google, token_reply):
    google.token_reply = token_reply

    assert _send(fcm) == PushResult(PushOutcome.RETRY, "fcm_auth_failed")
    assert google.urls() == [TOKEN_URL]


def test_an_unreachable_endpoint_is_a_retry_not_an_error(fcm, google):
    google.unreachable = True
    assert _send(fcm) == PushResult(PushOutcome.RETRY, "fcm_auth_failed")

    google.unreachable = False
    _send(fcm)
    google.unreachable = True
    assert _send(fcm) == PushResult(PushOutcome.RETRY, "fcm_unreachable")


def test_reserved_or_non_string_data_never_leaves(fcm, google):
    with pytest.raises(ValueError):
        fcm.send("t", {"from": "x"}, collapse_key="k", ttl_seconds=1)
    with pytest.raises(ValueError):
        fcm.send("t", {"type": 1}, collapse_key="k", ttl_seconds=1)  # type: ignore[dict-item]
    assert google.calls == []


def _error(status: int, grpc_status: str, code: str | None = None) -> bytes:
    error: dict = {"code": status, "message": "synthetic", "status": grpc_status}
    if code is not None:
        error["details"] = [
            {"@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", "errorCode": code}
        ]
    return json.dumps({"error": error}).encode()


@pytest.mark.parametrize(
    ("reply", "expected"),
    [
        (HttpReply(200, b'{"name":"projects/p/messages/1"}'), PushResult(PushOutcome.SENT)),
        (
            HttpReply(404, _error(404, "NOT_FOUND", "UNREGISTERED")),
            PushResult(PushOutcome.UNREGISTERED, "fcm_unregistered"),
        ),
        # A 404 that does not name the token (a wrong project id, say) must
        # not be read as "this device is gone".
        (
            HttpReply(404, _error(404, "NOT_FOUND")),
            PushResult(PushOutcome.REJECTED, "fcm_not_found"),
        ),
        (HttpReply(404, b"<html>"), PushResult(PushOutcome.REJECTED, "fcm_not_found")),
        (
            HttpReply(400, _error(400, "INVALID_ARGUMENT", "INVALID_ARGUMENT")),
            PushResult(PushOutcome.REJECTED, "fcm_invalid_argument"),
        ),
        (
            HttpReply(403, _error(403, "PERMISSION_DENIED", "SENDER_ID_MISMATCH")),
            PushResult(PushOutcome.REJECTED, "fcm_sender_mismatch"),
        ),
        (
            HttpReply(403, _error(403, "PERMISSION_DENIED")),
            PushResult(PushOutcome.RETRY, "fcm_permission_denied"),
        ),
        (
            HttpReply(429, _error(429, "RESOURCE_EXHAUSTED", "QUOTA_EXCEEDED")),
            PushResult(PushOutcome.RETRY, "fcm_quota_exceeded", 60),
        ),
        (
            HttpReply(429, _error(429, "RESOURCE_EXHAUSTED", "QUOTA_EXCEEDED"), "300"),
            PushResult(PushOutcome.RETRY, "fcm_quota_exceeded", 300),
        ),
        (
            HttpReply(503, _error(503, "UNAVAILABLE", "UNAVAILABLE"), "120"),
            PushResult(PushOutcome.RETRY, "fcm_unavailable", 120),
        ),
        (
            HttpReply(500, _error(500, "INTERNAL", "INTERNAL"), "Wed, 21 Oct 2030 07:28:00 GMT"),
            PushResult(PushOutcome.RETRY, "fcm_unavailable"),
        ),
        (HttpReply(503, b"", "999999"), PushResult(PushOutcome.RETRY, "fcm_unavailable", 3600)),
        (HttpReply(302, b""), PushResult(PushOutcome.REJECTED, "fcm_refused")),
    ],
)
def test_fcm_replies_map_to_fixed_outcomes(reply, expected):
    assert classify_send_reply(reply) == expected


# ── the delivery queue ──────────────────────────────────────────────────


class MutableClock:
    def __init__(self) -> None:
        self.now = NOW

    def __call__(self) -> datetime:
        return self.now

    def advance(self, **delta: float) -> None:
        self.now += timedelta(**delta)


class Harness:
    def __init__(self, engine: Engine) -> None:
        self.factory = sessionmaker(
            bind=engine, class_=Session, autoflush=False, expire_on_commit=False
        )
        self.clock = MutableClock()
        self.sender = RecordingPushSender()
        self.protector = PushTokenProtector(b"p" * 32)
        self.service = PushDeliveryService(
            repository=AccountRepository(self.factory),
            protector=self.protector,
            sender=self.sender,
            clock=self.clock,
        )
        self._nicknames = 0

    def account(self, *tokens: str, state: str = "active") -> uuid.UUID:
        """An account with one session and device per token. Returns its actor id."""
        self._nicknames += 1
        nickname = f"Synthetic{self._nicknames}"
        actor_id = uuid.uuid4()
        with self.factory.begin() as session:
            account = Account(
                community_actor_id=actor_id,
                nickname=nickname,
                normalized_nickname=nickname.lower(),
                primary_provider="yandex",
                primary_provider_display_name="Synthetic",
                state=state,
            )
            session.add(account)
            session.flush()
            for token in tokens:
                account_session = AccountSession(
                    account_id=account.id,
                    installation_id=uuid.uuid4(),
                    last_used_at=NOW,
                    idle_expires_at=NOW + timedelta(days=30),
                    absolute_expires_at=NOW + timedelta(days=180),
                )
                session.add(account_session)
                session.flush()
                session.add(
                    PushDevice(
                        account_id=account.id,
                        session_id=account_session.id,
                        token_ciphertext=self.protector.encrypt(token),
                        token_fingerprint=self.protector.fingerprint(token),
                        platform="android",
                    )
                )
        return actor_id

    def request(self, *actor_ids: uuid.UUID) -> int:
        return self.service.request(
            community_actor_ids=list(actor_ids), kind=KIND_FORUM_ACTIVITY
        )

    def jobs(self) -> list[PushNotificationJob]:
        with self.factory() as session:
            return list(session.scalars(select(PushNotificationJob)))

    def live_tokens(self) -> set[str]:
        with self.factory() as session:
            return {
                self.protector.decrypt(device.token_ciphertext)
                for device in session.scalars(
                    select(PushDevice).where(PushDevice.disabled_at.is_(None))
                )
            }

    def sent_tokens(self) -> list[str]:
        return [push.token for push in self.sender.sent]


@pytest.fixture
def push(db_engine: Engine) -> Harness:
    return Harness(db_engine)


def test_an_event_wakes_every_device_of_the_account_with_a_signal_only(push):
    actor = push.account("token-phone", "token-tablet")

    assert push.request(actor) == 1
    assert push.service.process() == {
        "sent": 2, "retried": 0, "dropped": 0, "devices_disabled": 0,
    }

    assert sorted(push.sent_tokens()) == ["token-phone", "token-tablet"]
    for message in push.sender.sent:
        # Who to wake and what kind of thing, never what it says.
        assert message.data == {"type": "forum_activity", "actor": str(actor)}
        assert message.collapse_key == "forum_activity"
        assert message.ttl_seconds == MESSAGE_TTL_SECONDS
    assert push.jobs() == []


def test_only_accounts_that_can_be_woken_get_a_job(push):
    stranger = uuid.uuid4()
    without_device = push.account()
    leaving = push.account("token-leaving", state="deletion_pending")
    signed_out = push.account("token-signed-out")
    with push.factory.begin() as session:
        for device in session.scalars(select(PushDevice)):
            if push.protector.decrypt(device.token_ciphertext) == "token-signed-out":
                device.disabled_at = NOW

    assert push.request(stranger, without_device, leaving, signed_out) == 0
    assert push.jobs() == []
    assert push.service.process()["sent"] == 0
    assert push.sender.sent == []


def test_a_burst_of_events_is_one_message(push):
    actor = push.account("token-phone")

    assert push.request(actor) == 1
    assert push.request(actor, actor) == 1
    assert push.request(actor) == 1
    assert len(push.jobs()) == 1

    push.service.process()
    assert push.sent_tokens() == ["token-phone"]


def test_an_unknown_kind_is_refused(push):
    with pytest.raises(ValueError):
        push.service.request(community_actor_ids=[push.account("t")], kind="marketing")


def test_a_dead_token_is_disabled_and_the_other_device_still_gets_the_message(push):
    actor = push.account("token-dead", "token-alive")
    push.sender.results["token-dead"] = PushResult(PushOutcome.UNREGISTERED, "fcm_unregistered")

    push.request(actor)
    totals = push.service.process()

    assert totals == {"sent": 1, "retried": 0, "dropped": 0, "devices_disabled": 1}
    assert push.live_tokens() == {"token-alive"}
    assert push.jobs() == []

    # The account is still reachable, and the dead token is not tried again.
    push.sender.sent.clear()
    push.request(actor)
    push.service.process()
    assert push.sent_tokens() == ["token-alive"]


def test_a_token_replaced_while_sending_is_not_disabled(push):
    actor = push.account("token-old")
    push.sender.results["token-old"] = PushResult(PushOutcome.UNREGISTERED, "fcm_unregistered")

    def app_registers_a_new_token(_message) -> None:
        with push.factory.begin() as session:
            device = session.scalar(select(PushDevice))
            device.token_ciphertext = push.protector.encrypt("token-new")
            device.token_fingerprint = push.protector.fingerprint("token-new")

    push.sender.on_send = app_registers_a_new_token
    push.request(actor)
    totals = push.service.process()

    assert totals["devices_disabled"] == 0
    assert push.live_tokens() == {"token-new"}


def test_a_refused_message_is_not_retried_and_keeps_the_device(push):
    actor = push.account("token-phone")
    push.sender.default = PushResult(PushOutcome.REJECTED, "fcm_invalid_argument")

    push.request(actor)
    totals = push.service.process()

    assert totals == {"sent": 0, "retried": 0, "dropped": 0, "devices_disabled": 0}
    assert push.jobs() == []
    assert push.live_tokens() == {"token-phone"}


def test_a_failed_send_stays_queued_and_is_retried_with_back_off(push):
    actor = push.account("token-phone")
    push.sender.default = PushResult(PushOutcome.RETRY, "fcm_unavailable")

    push.request(actor)
    assert push.service.process()["retried"] == 1
    (job,) = push.jobs()
    assert (job.state, job.attempt_count, job.last_error_code) == ("retry", 1, "fcm_unavailable")

    # Not due yet: nothing is sent again inside the back-off.
    push.clock.advance(seconds=29)
    push.service.process()
    assert len(push.sender.sent) == 1

    push.clock.advance(seconds=1)
    assert push.service.process()["retried"] == 1
    (job,) = push.jobs()
    assert job.attempt_count == 2

    push.sender.default = PushResult(PushOutcome.SENT)
    push.clock.advance(seconds=60)
    assert push.service.process()["sent"] == 1
    assert push.jobs() == []


def test_back_off_doubles_to_an_hour_and_honours_the_provider(push):
    assert [retry_delay_seconds(attempt) for attempt in (1, 2, 3, 4, 8, 20)] == [
        30, 60, 120, 240, 3600, 3600,
    ]
    assert retry_delay_seconds(1, retry_after=300) == 300
    assert retry_delay_seconds(1, retry_after=86_400) == 3600

    actor = push.account("token-phone")
    push.sender.default = PushResult(PushOutcome.RETRY, "fcm_quota_exceeded", 600)
    push.request(actor)
    push.service.process()
    push.clock.advance(seconds=599)
    push.service.process()
    assert len(push.sender.sent) == 1


def test_a_sender_outage_is_asked_once_per_run_not_once_per_job(push):
    actors = [push.account(f"token-{index}") for index in range(5)]
    push.sender.default = PushResult(PushOutcome.RETRY, "fcm_auth_failed")

    assert push.request(*actors) == 5
    totals = push.service.process()

    assert totals["retried"] == 5
    assert len(push.sender.sent) == 1
    assert {job.last_error_code for job in push.jobs()} == {"fcm_auth_failed"}


def test_an_event_that_arrives_during_a_send_gets_its_own_message(push):
    actor = push.account("token-phone")

    def another_answer_lands(_message) -> None:
        push.sender.on_send = None
        assert push.request(actor) == 1

    push.sender.on_send = another_answer_lands
    push.request(actor)
    totals = push.service.process()

    assert totals["sent"] == 2
    assert push.sent_tokens() == ["token-phone", "token-phone"]
    assert push.jobs() == []


def test_a_claimed_job_is_not_sent_by_a_second_worker(push):
    actor = push.account("token-phone")
    nested: list[dict] = []

    def second_worker_runs(_message) -> None:
        push.sender.on_send = None
        nested.append(push.service.process())

    push.sender.on_send = second_worker_runs
    push.request(actor)
    push.service.process()

    assert nested == [{"sent": 0, "retried": 0, "dropped": 0, "devices_disabled": 0}]
    assert push.sent_tokens() == ["token-phone"]


def test_a_job_whose_worker_died_is_picked_up_after_the_lease(push):
    actor = push.account("token-phone")
    push.request(actor)

    def worker_dies(_message) -> None:
        raise SystemExit("synthetic crash")

    push.sender.on_send = worker_dies
    with pytest.raises(SystemExit):
        push.service.process()
    assert len(push.jobs()) == 1

    push.sender.on_send = None
    push.sender.sent.clear()
    push.clock.advance(seconds=LEASE.total_seconds() - 1)
    assert push.service.process()["sent"] == 0
    push.clock.advance(seconds=1)
    assert push.service.process()["sent"] == 1
    assert push.jobs() == []


def test_a_wake_up_older_than_a_day_is_dropped(push):
    actor = push.account("token-phone")
    push.sender.default = PushResult(PushOutcome.RETRY, "fcm_unavailable")
    push.request(actor)
    push.service.process()

    push.sender.default = PushResult(PushOutcome.SENT)
    push.sender.sent.clear()
    push.clock.advance(seconds=MAX_JOB_AGE.total_seconds() + 1)
    totals = push.service.process()

    assert totals == {"sent": 0, "retried": 0, "dropped": 1, "devices_disabled": 0}
    assert push.sender.sent == []
    assert push.jobs() == []


def test_a_job_for_an_account_that_signed_out_meanwhile_is_dropped(push):
    actor = push.account("token-phone")
    push.request(actor)
    with push.factory.begin() as session:
        session.scalar(select(PushDevice)).disabled_at = NOW

    assert push.service.process()["dropped"] == 1
    assert push.sender.sent == []
    assert push.jobs() == []


def test_a_sender_that_raises_keeps_the_job_and_logs_no_detail(push, caplog):
    actor = push.account("token-secret-value")

    def explode(_message) -> None:
        raise RuntimeError("token-secret-value leaked into an error")

    push.sender.on_send = explode
    push.request(actor)
    with caplog.at_level(logging.DEBUG):
        totals = push.service.process()

    assert totals["retried"] == 1
    assert push.jobs()[0].last_error_code == "push_sender_error"
    assert "token-secret-value" not in caplog.text


def test_deleting_the_account_removes_its_queued_job(push):
    actor = push.account("token-phone")
    push.request(actor)
    with push.factory.begin() as session:
        session.delete(session.scalar(select(Account)))

    assert push.jobs() == []
