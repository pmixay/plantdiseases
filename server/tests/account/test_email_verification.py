"""Verified email sign-in: mail settings, codes, reset, linking and erasure."""

from __future__ import annotations

import logging
import re
import smtplib
import ssl
import uuid
from datetime import timedelta
from email import policy
from email.parser import BytesParser
from pathlib import Path

import app.mail as mail_module
import pytest
from app.api.errors import AccountAPIError
from app.config import Settings
from app.db.models import (
    Account,
    EmailCode,
    EmailSendEvent,
    PasswordCredential,
    PendingPasswordCredential,
    PendingSignup,
)
from app.db.repository import AccountRepository
from app.mail import MailMessage, MailQueue, MockMailer, SmtpMailer, build_mailer
from app.mail_texts import already_registered_message, code_message
from app.main import create_app
from app.security.passwords import canonical_rate_limit_email
from app.security.push_crypto import PushTokenProtector
from app.services.email_codes import EmailAbuseLimits, EmailSendLimits, rate_limit_ip
from cryptography.exceptions import InvalidTag
from fastapi.testclient import TestClient
from sqlalchemy import select
from sqlalchemy.orm import sessionmaker

from . import test_account_api as harness

api = harness.api

PASSWORD = "correct horse garden staple"
NEW_PASSWORD = "a different long garden passphrase"


def _post(api, path: str, body: dict, token: str | None = None):
    headers = api.headers(token) if token else None
    return api.client.post(path, json=body, headers=headers)


def _register(api, email: str, installation: uuid.UUID | None = None):
    installation = installation or uuid.uuid4()
    response = _post(
        api,
        "/v1/auth/email/register",
        {"email": email, "password": PASSWORD, "installation_id": str(installation)},
    )
    return response, installation


def _verify(api, pending_token: str, installation: uuid.UUID, code: str):
    return _post(
        api,
        "/v1/auth/email/verify",
        {
            "pending_signup_token": pending_token,
            "code": code,
            "installation_id": str(installation),
        },
    )


def _complete(api, pending_token: str, installation: uuid.UUID):
    return _post(
        api,
        "/v1/auth/signup/complete",
        {
            "pending_signup_token": pending_token,
            "completion_id": str(uuid.uuid4()),
            "nickname": "CodeLeaf",
            "installation_id": str(installation),
        },
    )


def _login(api, email: str, password: str):
    return _post(
        api,
        "/v1/auth/email/login",
        {"email": email, "password": password, "installation_id": str(uuid.uuid4())},
    )


def _reset_request(api, email: str):
    return _post(api, "/v1/auth/email/password-reset/request", {"email": email})


def _reset_confirm(
    api, email: str, code: str, password: str = NEW_PASSWORD, token: str | None = None
):
    body = {"email": email, "code": code, "new_password": password}
    if token is not None:
        body["reset_token"] = token
    return _post(api, "/v1/auth/email/password-reset/confirm", body)


def _reset_request_with_token(api, email: str) -> str:
    response = _post(
        api, "/v1/auth/email/password-reset/request", {"email": email, "with_token": True}
    )
    assert response.status_code == 202
    return response.json()["reset_token"]


def _wrong(code: str) -> str:
    return f"{(int(code) + 1) % 1_000_000:06d}"


def _outcome(response) -> tuple[int, str | None]:
    body = response.json() if response.content else {}
    return response.status_code, body.get("error", {}).get("code")


# ── mail settings ─────────────────────────────────────────────────────


def _mail_env(tmp_path: Path) -> dict[str, str]:
    secret = tmp_path / "smtp-password"
    secret.write_text("synthetic-smtp-password\n", encoding="utf-8")
    secret.chmod(0o400)
    return {
        "ENVIRONMENT": "test",
        "AUTH_PROVIDER_MODE": "mock",
        "ACCOUNT_ISSUER": "http://beta-account-api:8000",
        "ACCOUNT_AUDIENCE": "plantdiseases-app",
        "ACCOUNT_DATABASE_URL": (
            "postgresql+psycopg://beta:synthetic-test-only@beta-postgres/plantdisease_beta"
        ),
        "ACCOUNT_ALLOW_EPHEMERAL_KEYS": "true",
        "EMAIL_PASSWORD_AUTH_ENABLED": "true",
        "SMTP_HOST": "smtp.invalid",
        "SMTP_PORT": "587",
        "SMTP_USER": "mailer@example.com",
        "SMTP_FROM": "PlantDiseases <mailer@example.com>",
        "SMTP_PASSWORD_FILE": str(secret),
    }


def test_complete_mail_settings_build_an_smtp_mailer(tmp_path: Path):
    assert isinstance(build_mailer(Settings.from_env(_mail_env(tmp_path))), SmtpMailer)


@pytest.mark.parametrize(
    ("name", "value"),
    [
        ("SMTP_HOST", ""),
        ("SMTP_PORT", ""),
        ("SMTP_USER", ""),
        ("SMTP_FROM", ""),
        ("SMTP_PASSWORD_FILE", ""),
        ("SMTP_PORT", "smtp"),
        ("SMTP_PORT", "70000"),
        ("SMTP_FROM", "no-address"),
        ("SMTP_PASSWORD_FILE", "relative/password"),
        ("SMTP_PASSWORD_FILE", "/nonexistent/smtp-password"),
    ],
)
def test_unusable_mail_settings_turn_email_off_without_raising(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, name: str, value: str
):
    settings = Settings.from_env(_mail_env(tmp_path) | {name: value})

    assert build_mailer(settings) is None
    assert "Email sign-in is off" in caplog.text
    assert "synthetic-smtp-password" not in caplog.text


@pytest.mark.parametrize(("mode", "content"), [(0o640, "secret"), (0o400, "\n")])
def test_shared_or_empty_password_file_is_refused(tmp_path: Path, mode: int, content: str):
    env = _mail_env(tmp_path)
    secret = Path(env["SMTP_PASSWORD_FILE"])
    secret.chmod(0o600)
    secret.write_text(content, encoding="utf-8")
    secret.chmod(mode)

    assert build_mailer(Settings.from_env(env)) is None


@pytest.mark.parametrize("with_mail", [False, True])
def test_service_starts_and_gates_email_on_mail_settings(
    db_engine, tmp_path: Path, with_mail: bool
):
    """The real wiring: no injected account service."""

    env = _mail_env(tmp_path)
    if not with_mail:
        for name in [name for name in env if name.startswith("SMTP_")]:
            del env[name]
    database = harness.TestDatabase(sessionmaker(bind=db_engine, expire_on_commit=False))
    application = create_app(Settings.from_env(env), database=database)

    assert application.state.account_service.mail_available is with_mail
    with TestClient(application) as client:
        # An unknown address gets no mail, so nothing leaves the process.
        response = client.post(
            "/v1/auth/email/password-reset/request", json={"email": "nobody@example.com"}
        )
    assert response.status_code == (202 if with_mail else 503)


def test_without_a_mailer_every_email_route_answers_503(api):
    tokens = harness._signup(api)
    api.service.mail_sender = None
    installation = str(uuid.uuid4())
    account = {"email": "a@example.com", "password": PASSWORD, "installation_id": installation}
    calls = [
        ("/v1/auth/email/register", account, None),
        ("/v1/auth/email/login", account, None),
        (
            "/v1/auth/email/verify",
            {"pending_signup_token": "x", "code": "000000", "installation_id": installation},
            None,
        ),
        ("/v1/auth/email/password-reset/request", {"email": "a@example.com"}, None),
        (
            "/v1/auth/email/password-reset/confirm",
            {"email": "a@example.com", "code": "000000", "new_password": NEW_PASSWORD},
            None,
        ),
        (
            "/v1/auth/email/reauth",
            {"password": PASSWORD, "scope": "deletion"},
            tokens["access_token"],
        ),
        (
            "/v1/auth/reauth",
            {"provider": "yandex", "provider_access_token": "mock-yandex-new", "scope": "link_email"},
            tokens["access_token"],
        ),
        (
            "/v1/auth/email/add",
            {"email": "a@example.com", "password": PASSWORD, "reauth_token": "x"},
            tokens["access_token"],
        ),
        ("/v1/auth/email/add/confirm", {"code": "000000"}, tokens["access_token"]),
    ]
    for path, body, token in calls:
        assert _outcome(_post(api, path, body, token)) == (503, "email_auth_unavailable"), path

    # Yandex is unaffected.
    assert api.client.get("/v1/me", headers=api.headers(tokens["access_token"])).status_code == 200


# ── transport and texts ───────────────────────────────────────────────


class _FakeSmtp:
    calls: list[tuple] = []
    offers_starttls = True

    def __init__(self, host, port, timeout, context=None):
        self.calls.append((type(self).__name__, host, port, context))

    def __enter__(self):
        return self

    def __exit__(self, *_exc):
        return False

    def starttls(self, *, context):
        if not self.offers_starttls:
            raise smtplib.SMTPNotSupportedError("STARTTLS extension not supported")
        self.calls.append(("starttls", context))

    def login(self, user, password):
        self.calls.append(("login",))

    def send_message(self, message):
        self.calls.append(("send", message["To"], message["From"]))


class _FakeImplicitTlsSmtp(_FakeSmtp):
    pass


@pytest.fixture
def fake_smtp(monkeypatch: pytest.MonkeyPatch):
    _FakeSmtp.calls = []
    _FakeSmtp.offers_starttls = True
    monkeypatch.setattr(mail_module.smtplib, "SMTP", _FakeSmtp)
    monkeypatch.setattr(mail_module.smtplib, "SMTP_SSL", _FakeImplicitTlsSmtp)
    return _FakeSmtp


def _smtp(port: int) -> SmtpMailer:
    return SmtpMailer(
        host="smtp.invalid", port=port, user="u", password="p", sender="a@example.com"
    )


def _assert_verifying(context: ssl.SSLContext) -> None:
    assert context.verify_mode == ssl.CERT_REQUIRED and context.check_hostname


def test_smtp_upgrades_to_verified_tls_before_signing_in(fake_smtp):
    _smtp(587).send(MailMessage(to="b@example.com", subject="s", body="b"))

    assert [call[0] for call in fake_smtp.calls] == ["_FakeSmtp", "starttls", "login", "send"]
    _assert_verifying(fake_smtp.calls[1][1])


def test_port_465_uses_tls_from_the_first_byte(fake_smtp):
    _smtp(465).send(MailMessage(to="b@example.com", subject="s", body="b"))

    assert [call[0] for call in fake_smtp.calls] == ["_FakeImplicitTlsSmtp", "login", "send"]
    _assert_verifying(fake_smtp.calls[0][3])


@pytest.mark.parametrize(
    ("port", "steps"),
    [
        ("465", ["_FakeImplicitTlsSmtp", "login", "send"]),
        ("587", ["_FakeSmtp", "starttls", "login", "send"]),
    ],
)
def test_the_smtp_port_setting_chooses_the_tls_mode(
    tmp_path: Path, fake_smtp, port: str, steps: list[str]
):
    mailer = build_mailer(Settings.from_env(_mail_env(tmp_path) | {"SMTP_PORT": port}))

    mailer.send(MailMessage(to="b@example.com", subject="s", body="b"))

    assert [call[0] for call in fake_smtp.calls] == steps
    assert fake_smtp.calls[0][2] == int(port)


def test_a_server_without_starttls_never_receives_the_password(fake_smtp):
    fake_smtp.offers_starttls = False

    with pytest.raises(smtplib.SMTPNotSupportedError):
        _smtp(25).send(MailMessage(to="b@example.com", subject="s", body="b"))
    assert not [call for call in fake_smtp.calls if call[0] in {"login", "send"}]


def test_mail_queue_delivers_and_logs_only_the_failure_type(caplog: pytest.LogCaptureFixture):
    delivered = MockMailer()
    queue = MailQueue(delivered)
    queue.send(MailMessage(to="b@example.com", subject="s", body="b"))
    queue.close()
    assert [message.to for message in delivered.outbox] == ["b@example.com"]

    class FailingMailer:
        def send(self, message):
            raise smtplib.SMTPRecipientsRefused({message.to: (550, b"no such user")})

    queue = MailQueue(FailingMailer())
    queue.send(MailMessage(to="private@example.com", subject="s", body="code 123456"))
    queue.close()
    assert "SMTPRecipientsRefused" in caplog.text
    assert "private@example.com" not in caplog.text and "123456" not in caplog.text


@pytest.mark.parametrize("purpose", ["signup", "reset", "add"])
def test_code_mail_has_one_copyable_code_per_russian_alternative(fake_smtp, monkeypatch, purpose):
    sent = []
    monkeypatch.setattr(fake_smtp, "send_message", lambda self, mail: sent.append(mail.as_bytes()))
    message = code_message(purpose=purpose, to="a@example.com", code="012345", minutes=17)
    _smtp(587).send(message)

    mail = BytesParser(policy=policy.default).parsebytes(sent[0])
    assert mail.get_content_type() == "multipart/alternative"
    assert [part.get_content_type() for part in mail.iter_parts()] == ["text/plain", "text/html"]
    assert "012345" not in mail["Subject"]
    assert "a@example.com" not in repr(message) and "012345" not in repr(message)
    plain = mail.get_body(("plain",)).get_content()
    html = mail.get_body(("html",)).get_content()
    assert not re.search("[a-zA-Z]", (mail["Subject"] + plain).replace("PlantDiseases", ""))
    assert '<html lang="ru">' in html
    assert re.search(r"<strong[^>]*>012345</strong>", html)
    for body in (plain, html):
        assert body.count("012345") == 1
        assert "17 мин" in body and "Никому не сообщайте код" in body
        assert "Your code" not in body


def test_registered_notice_has_no_code_in_either_alternative():
    message = already_registered_message(to="a@example.com")
    assert "уже зарегистрирована" in message.subject
    for body in (message.body, message.html):
        assert "сбросьте" in body
        assert "already registered" not in body
        assert re.search(r"[0-9]{6}", body) is None
        assert "<strong" not in body


def test_encrypted_address_is_bound_to_its_fingerprint():
    protector = PushTokenProtector(b"k" * 32)
    first = protector.encrypt_email("a@example.com")
    assert first != protector.encrypt_email("a@example.com")
    assert b"example" not in first
    own = protector.email_fingerprint("a@example.com")
    assert protector.decrypt_email(first, fingerprint=own) == "a@example.com"
    with pytest.raises(InvalidTag):
        protector.decrypt_email(first, fingerprint=protector.email_fingerprint("b@example.com"))


# ── sign-up codes ─────────────────────────────────────────────────────


def test_no_account_exists_until_the_code_is_entered(api):
    registration, installation = _register(api, "new@example.com")
    token = registration.json()["pending_signup_token"]
    assert registration.json()["status"] == "verification_required"
    assert registration.json()["expires_in"] == 900

    assert _outcome(_complete(api, token, installation)) == (409, "email_verification_required")
    with api.service.repository.transaction() as transaction:
        assert transaction.scalar(select(Account)) is None
        record = transaction.scalar(select(EmailCode))
        code = harness._mailed_code(api, "new@example.com")
        assert code.encode() not in record.code_mac

    assert _verify(api, token, installation, code).status_code == 200
    # A retry after a lost response succeeds without spending anything.
    assert _verify(api, token, installation, code).status_code == 200
    with api.service.repository.transaction() as transaction:
        assert transaction.scalar(select(EmailCode)).consumed_at is not None
    assert _complete(api, token, installation).status_code == 201


def test_five_wrong_guesses_kill_the_code(api):
    registration, installation = _register(api, "guess@example.com")
    token = registration.json()["pending_signup_token"]
    code = harness._mailed_code(api, "guess@example.com")

    for _ in range(5):
        assert _outcome(_verify(api, token, installation, _wrong(code))) == (400, "invalid_code")
    assert _outcome(_verify(api, token, installation, code)) == (400, "invalid_code")
    with api.service.repository.transaction() as transaction:
        assert transaction.scalar(select(EmailCode)).attempts == 5


def test_a_signup_code_expires_after_15_minutes(api):
    registration, installation = _register(api, "late@example.com")
    token = registration.json()["pending_signup_token"]
    code = harness._mailed_code(api, "late@example.com")

    api.clock.advance(timedelta(minutes=15))

    assert _outcome(_verify(api, token, installation, code)) == (401, "pending_signup_expired")


def test_a_new_signup_retires_the_previous_code(api):
    first, first_installation = _register(api, "twice@example.com")
    old_code = harness._mailed_code(api, "twice@example.com")
    second, second_installation = _register(api, "twice@example.com")

    old = _verify(api, first.json()["pending_signup_token"], first_installation, old_code)
    assert _outcome(old) == (409, "pending_signup_replayed")
    new_token = second.json()["pending_signup_token"]
    new_code = harness._mailed_code(api, "twice@example.com")
    assert _verify(api, new_token, second_installation, new_code).status_code == 200


def test_a_registered_address_is_refused_without_mail_or_limit_use(api):
    harness._email_signup(api, email="taken@example.com")
    sent_before = len(api.mailer.outbox)

    for _ in range(12):
        registration, _installation = _register(api, "taken@example.com")
        assert _outcome(registration) == (409, "email_already_registered")

    assert len(api.mailer.outbox) == sent_before
    # Twelve refusals spent nothing: a new address from the same IP still mails.
    fresh, _installation = _register(api, "fresh@example.com")
    assert fresh.status_code == 200
    assert api.mailer.outbox[-1].to == "fresh@example.com"


def test_cancelling_a_signup_erases_the_staged_address(api):
    registration, installation = _register(api, "cancel@example.com")
    response = _post(
        api,
        "/v1/auth/signup/cancel",
        {
            "pending_signup_token": registration.json()["pending_signup_token"],
            "completion_id": str(uuid.uuid4()),
            "installation_id": str(installation),
        },
    )
    assert response.status_code == 204
    with api.service.repository.transaction() as transaction:
        assert transaction.scalar(select(PendingPasswordCredential)) is None


# ── password reset ────────────────────────────────────────────────────


def test_reset_answers_the_same_whether_or_not_the_address_exists(api):
    harness._email_signup(api, email="known@example.com")
    sent_before = len(api.mailer.outbox)

    known = _reset_request(api, "known@example.com")
    unknown = _reset_request(api, "unknown@example.com")

    assert known.status_code == unknown.status_code == 202
    assert known.json() == unknown.json() == {
        "status": "code_sent_if_registered",
        "expires_in": 900,
    }
    assert [message.to for message in api.mailer.outbox[sent_before:]] == ["known@example.com"]
    code = harness._mailed_code(api, "known@example.com")
    assert _outcome(_reset_confirm(api, "known@example.com", _wrong(code))) == _outcome(
        _reset_confirm(api, "unknown@example.com", code)
    ) == (400, "invalid_code")
    for email in ("known@example.com", "unknown@example.com"):
        short = _reset_confirm(api, email, code, password="short")
        assert _outcome(short) == (400, "invalid_password")


def test_reset_changes_the_password_signs_devices_out_and_works_once(api):
    tokens = harness._email_signup(api, email="reset@example.com", password=PASSWORD)
    assert _reset_request(api, "reset@example.com").status_code == 202
    code = harness._mailed_code(api, "reset@example.com")

    assert _reset_confirm(api, "RESET@example.com", code).status_code == 204

    assert api.client.get("/v1/me", headers=api.headers(tokens["access_token"])).status_code == 401
    assert _outcome(_login(api, "reset@example.com", PASSWORD)) == (401, "invalid_credentials")
    assert _login(api, "reset@example.com", NEW_PASSWORD).json()["status"] == "authenticated"
    assert _outcome(_reset_confirm(api, "reset@example.com", code)) == (400, "invalid_code")


def test_reset_codes_expire_and_only_the_newest_works(api):
    harness._email_signup(api, email="expiry@example.com")
    _reset_request(api, "expiry@example.com")
    first = harness._mailed_code(api, "expiry@example.com")
    _reset_request(api, "expiry@example.com")
    second = harness._mailed_code(api, "expiry@example.com")
    if first != second:
        assert _outcome(_reset_confirm(api, "expiry@example.com", first)) == (400, "invalid_code")

    api.clock.advance(timedelta(minutes=15))

    assert _outcome(_reset_confirm(api, "expiry@example.com", second)) == (400, "invalid_code")


def test_a_token_reset_answers_alike_and_only_its_token_redeems_the_code(api):
    harness._email_signup(api, email="bound@example.com")
    known = _post(
        api,
        "/v1/auth/email/password-reset/request",
        {"email": "bound@example.com", "with_token": True},
    )
    unknown = _post(
        api,
        "/v1/auth/email/password-reset/request",
        {"email": "nobody@example.com", "with_token": True},
    )
    assert known.status_code == unknown.status_code == 202
    assert set(known.json()) == set(unknown.json()) == {"status", "expires_in", "reset_token"}
    assert known.json()["reset_token"] != unknown.json()["reset_token"]
    token = known.json()["reset_token"]
    code = harness._mailed_code(api, "bound@example.com")

    # The right code without its token, or with another token, is refused.
    assert _outcome(_reset_confirm(api, "bound@example.com", code)) == (400, "invalid_code")
    other = unknown.json()["reset_token"]
    assert _outcome(_reset_confirm(api, "bound@example.com", code, token=other)) == (
        400,
        "invalid_code",
    )
    assert _reset_confirm(api, "bound@example.com", code, token=token).status_code == 204
    assert _login(api, "bound@example.com", NEW_PASSWORD).json()["status"] == "authenticated"


def test_a_stranger_cannot_void_a_token_bound_reset_code(api):
    harness._email_signup(api, email="owner@example.com")
    token = _reset_request_with_token(api, "owner@example.com")
    code = harness._mailed_code(api, "owner@example.com")

    # Five wrong guesses without the token used to kill the code; a fresh request
    # from anyone used to retire it.
    for _ in range(5):
        assert _outcome(_reset_confirm(api, "owner@example.com", _wrong(code))) == (
            400,
            "invalid_code",
        )
    assert _reset_request(api, "owner@example.com").status_code == 202

    assert _reset_confirm(api, "owner@example.com", code, token=token).status_code == 204


def test_five_wrong_guesses_with_the_token_kill_its_code(api):
    harness._email_signup(api, email="guesser@example.com")
    token = _reset_request_with_token(api, "guesser@example.com")
    code = harness._mailed_code(api, "guesser@example.com")
    for _ in range(5):
        assert _outcome(
            _reset_confirm(api, "guesser@example.com", _wrong(code), token=token)
        ) == (400, "invalid_code")
    assert _outcome(_reset_confirm(api, "guesser@example.com", code, token=token)) == (
        400,
        "invalid_code",
    )


def test_a_tokenless_reset_keeps_the_old_rules(api):
    # Builds before the token (app 2.0) request and confirm without one.
    harness._email_signup(api, email="legacy@example.com")
    token = _reset_request_with_token(api, "legacy@example.com")
    _reset_request(api, "legacy@example.com")
    legacy_code = harness._mailed_code(api, "legacy@example.com")
    for _ in range(5):
        _reset_confirm(api, "legacy@example.com", _wrong(legacy_code))
    assert _outcome(_reset_confirm(api, "legacy@example.com", legacy_code)) == (
        400,
        "invalid_code",
    )
    # The token's own code was never touched by the tokenless guesses.
    with api.service.repository.transaction() as transaction:
        bound = transaction.scalar(
            select(EmailCode).where(EmailCode.request_token_hash.is_not(None))
        )
        assert bound is not None and bound.attempts == 0 and bound.consumed_at is None
    assert token


def test_an_unverified_stored_credential_signs_in_only_after_a_reset(api):
    """Rows from before revision 0012 have no address and no verification."""

    harness._email_signup(api, email="legacy@example.com", password=PASSWORD)
    with api.service.repository.transaction() as transaction:
        credential = transaction.scalar(select(PasswordCredential))
        credential.email_ciphertext = None
        credential.email_verified_at = None
    assert _outcome(_login(api, "legacy@example.com", PASSWORD)) == (401, "invalid_credentials")

    _reset_request(api, "legacy@example.com")
    code = harness._mailed_code(api, "legacy@example.com")
    assert _reset_confirm(api, "legacy@example.com", code).status_code == 204

    assert _login(api, "legacy@example.com", NEW_PASSWORD).status_code == 200
    with api.service.repository.transaction() as transaction:
        credential = transaction.scalar(select(PasswordCredential))
        assert credential.email_ciphertext and credential.email_verified_at


# ── rate limits ───────────────────────────────────────────────────────


def test_sending_is_limited_per_address_alike_for_known_and_unknown(api):
    harness._email_signup(api, email="busy@example.com")
    api.clock.advance(timedelta(hours=24, seconds=1))

    for email in ("busy@example.com", "ghost@example.com"):
        outcomes = [_outcome(_reset_request(api, email)) for _ in range(4)]
        assert outcomes == [(202, None)] * 3 + [(429, "rate_limited")], email


def test_refused_passwords_do_not_use_up_an_address_limit(api):
    body = {"email": "typo@example.com", "installation_id": str(uuid.uuid4())}
    for rejected in ("short7!", "password1"):
        for _ in range(6):
            short = _post(api, "/v1/auth/email/register", body | {"password": rejected})
            assert _outcome(short) == (400, "invalid_registration")
            reset = _reset_confirm(api, "typo@example.com", "000000", password=rejected)
            assert _outcome(reset) == (400, "invalid_password")

    assert _register(api, "typo@example.com")[0].status_code == 200
    assert _outcome(_reset_confirm(api, "typo@example.com", "000000")) == (400, "invalid_code")


def test_sending_is_limited_per_address_per_15m_and_24h(api):
    limits = api.service.email_limits
    for _ in range(3):
        limits.check_send(normalized_email="a@example.com", client_address="10.0.0.1")
    with pytest.raises(AccountAPIError, match="rate_limited"):
        limits.check_send(normalized_email="a@example.com", client_address="10.0.0.1")

    api.clock.advance(timedelta(minutes=15, seconds=1))
    for _ in range(2):
        limits.check_send(normalized_email="a@example.com", client_address="10.0.0.1")
    # 5 sends reached in 24h; waiting 15 minutes does not lift the 24h cap.
    api.clock.advance(timedelta(minutes=16))
    with pytest.raises(AccountAPIError, match="rate_limited"):
        limits.check_send(normalized_email="a@example.com", client_address="10.0.0.1")

    # After 24h from the first 3 sends, those slots expire and are deleted.
    api.clock.advance(timedelta(hours=24))
    limits.check_send(normalized_email="a@example.com", client_address="10.0.0.1")


def test_another_ip_cannot_use_up_an_address_limit(api):
    """A stranger asking for codes to someone else's address locks out only themselves."""

    limits = api.service.email_limits
    for _ in range(3):
        limits.check_send(normalized_email="victim@example.com", client_address="203.0.113.7")
    api.clock.advance(timedelta(minutes=15, seconds=1))
    for _ in range(2):
        limits.check_send(normalized_email="victim@example.com", client_address="203.0.113.7")
    with pytest.raises(AccountAPIError, match="rate_limited"):
        limits.check_send(normalized_email="victim@example.com", client_address="203.0.113.7")

    # The member's own requests, from their own network, still go: by address
    # through the API (the test client's peer) and with a plus tag directly.
    assert _outcome(_reset_request(api, "victim@example.com")) == (202, None)
    limits.check_send(normalized_email="victim+app@example.com", client_address="198.51.100.4")


def test_ipv6_counts_by_its_64_block(api):
    assert rate_limit_ip("2001:db8:1:2:aaaa::1") == "2001:db8:1:2::/64"
    assert rate_limit_ip(" 2001:DB8:1:2:FFFF::9 ") == "2001:db8:1:2::/64"
    assert rate_limit_ip("::ffff:192.0.2.5") == "192.0.2.5"
    assert rate_limit_ip("192.0.2.5") == "192.0.2.5"
    assert rate_limit_ip("testclient") == "testclient"

    limits = api.service.email_limits
    for number in range(3):
        limits.check_send(
            normalized_email="six@example.com", client_address=f"2001:db8:1:2::{number + 1}"
        )
    # A fourth address in the same /64 is the same client.
    with pytest.raises(AccountAPIError, match="rate_limited"):
        limits.check_send(normalized_email="six@example.com", client_address="2001:db8:1:2::99")
    # Another /64 is another client.
    limits.check_send(normalized_email="six@example.com", client_address="2001:db8:1:3::1")


def test_sending_is_limited_per_ip_per_hour_and_24h(api):
    outcomes = [
        _outcome(_reset_request(api, f"member{number}@example.com")) for number in range(11)
    ]
    assert outcomes == [(202, None)] * 10 + [(429, "rate_limited")]

    # After 1 hour the hourly cap resets, up to 30 total per 24 hours.
    api.clock.advance(timedelta(hours=1, seconds=1))
    second_hour = [
        _outcome(_reset_request(api, f"hour2_{number}@example.com")) for number in range(10)
    ]
    assert second_hour == [(202, None)] * 10

    api.clock.advance(timedelta(hours=1, seconds=1))
    third_hour = [
        _outcome(_reset_request(api, f"hour3_{number}@example.com")) for number in range(10)
    ]
    assert third_hour == [(202, None)] * 10

    # 30 sends reached in 24h; advancing another hour does not lift the 24h cap.
    api.clock.advance(timedelta(hours=1, seconds=1))
    assert _outcome(_reset_request(api, "hour4_0@example.com")) == (429, "rate_limited")

    # Once the first batch ages past 24h, sending works again.
    api.clock.advance(timedelta(hours=21))
    assert _outcome(_reset_request(api, "nextday@example.com")) == (202, None)


def test_plus_tags_share_the_same_per_address_sending_limit(api):
    assert canonical_rate_limit_email("alice+news@example.com") == "alice@example.com"
    assert canonical_rate_limit_email("alice+a+b@example.com") == "alice@example.com"
    assert canonical_rate_limit_email("+lead@example.com") == "+lead@example.com"

    assert _outcome(_reset_request(api, "alice@example.com")) == (202, None)
    assert _outcome(_reset_request(api, "alice+one@example.com")) == (202, None)
    assert _outcome(_reset_request(api, "ALICE+two@EXAMPLE.COM")) == (202, None)
    assert _outcome(_reset_request(api, "alice+three@example.com")) == (429, "rate_limited")

    # After 15 minutes, 2 more tagged sends finish the 5/24h quota.
    api.clock.advance(timedelta(minutes=15, seconds=1))
    assert _outcome(_reset_request(api, "alice+four@example.com")) == (202, None)
    assert _outcome(_reset_request(api, "alice+five@example.com")) == (202, None)
    api.clock.advance(timedelta(minutes=16))
    assert _outcome(_reset_request(api, "alice+six@example.com")) == (429, "rate_limited")


def test_signup_reset_and_add_email_count_together(api):
    access = harness._signup(api)["access_token"]
    reauth_token = _link_email_token(api, access)

    # 1: sign-up
    reg_response, _ = _register(api, "combined@example.com")
    assert reg_response.status_code == 200
    # 2: password reset (with +tag)
    assert _outcome(_reset_request(api, "combined+reset@example.com")) == (202, None)
    # 3: add-email
    assert _add_email(api, access, "combined+add@example.com", reauth_token).status_code == 202
    # 4th within 15 minutes across any flow is refused.
    assert _outcome(_reset_request(api, "combined@example.com")) == (429, "rate_limited")
    assert _outcome(_register(api, "combined@example.com")[0]) == (429, "rate_limited")


def test_global_daily_cap_returns_rate_limited_and_logs_warning_without_pii(
    api, caplog: pytest.LogCaptureFixture
):
    limits = EmailAbuseLimits(
        repository=api.service.repository,
        protector=api.service.push_protector,
        limits=EmailSendLimits(
            ip_per_hour=50,
            ip_per_day=50,
            address_per_15m=10,
            address_per_day=10,
            global_per_day=4,
            global_hard_per_day=4,
        ),
        clock=api.clock,
    )
    api.service.email_limits = limits

    with caplog.at_level(logging.WARNING, logger="app.services.email_codes"):
        for number in range(4):
            limits.check_send(
                normalized_email=f"secret-user-{number}@example.com",
                client_address=f"203.0.113.{number}",
            )
        assert _outcome(_reset_request(api, "blocked-victim@example.com")) == (
            429,
            "rate_limited",
        )

    warnings = [
        record.getMessage()
        for record in caplog.records
        if record.levelno == logging.WARNING
    ]
    assert any("Global email code sending limit reached" in message for message in warnings)
    combined_logs = "\n".join(warnings)
    assert "blocked-victim@example.com" not in combined_logs
    assert "secret-user" not in combined_logs
    assert "203.0.113" not in combined_logs
    assert "testclient" not in combined_logs


def test_send_limits_survive_restart_and_store_only_keyed_fingerprints(api):
    target = "persist@example.com"
    for _ in range(3):
        assert _outcome(_reset_request(api, target)) == (202, None)

    # Simulate a process restart: brand-new repository and EmailAbuseLimits
    # pointing at the same database engine and encryption key.
    fresh_factory = sessionmaker(bind=api.engine, expire_on_commit=False)
    fresh_limits = EmailAbuseLimits(
        repository=AccountRepository(fresh_factory),
        protector=PushTokenProtector(b"p" * 32),
        clock=api.clock,
    )
    api.service.email_limits = fresh_limits

    assert _outcome(_reset_request(api, target)) == (429, "rate_limited")

    # Verify rows store only 32-byte keyed fingerprints, never raw email or IP.
    with api.service.repository.transaction() as transaction:
        rows = list(transaction.scalars(select(EmailSendEvent)))
        assert len(rows) == 3
        for row in rows:
            assert len(row.ip_fingerprint) == 32
            assert len(row.address_fingerprint) == 32
            assert b"persist" not in row.address_fingerprint
            assert b"example.com" not in row.address_fingerprint
            assert b"testclient" not in row.ip_fingerprint

    # Records older than 24h are deleted automatically on the next send.
    api.clock.advance(timedelta(hours=24, seconds=1))
    assert _outcome(_reset_request(api, "fresh@example.com")) == (202, None)
    with api.service.repository.transaction() as transaction:
        remaining = list(transaction.scalars(select(EmailSendEvent)))
        assert len(remaining) == 1
        assert remaining[0].address_fingerprint == (
            api.service.push_protector.email_send_address_fingerprint("fresh@example.com")
        )


def test_default_global_caps_keep_first_requests_going_until_the_hard_cap(
    api, caplog: pytest.LogCaptureFixture
):
    limits = api.service.email_limits
    # Whoever fills the soft cap of 150 (here 30 networks at 5 each)...
    for number in range(150):
        limits.check_send(
            normalized_email=f"bulk{number}@example.com",
            client_address=f"198.51.100.{number // 5}",
        )
    # ...cannot send more from those networks...
    with caplog.at_level(logging.WARNING, logger="app.services.email_codes"):
        with pytest.raises(AccountAPIError, match="rate_limited"):
            limits.check_send(
                normalized_email="more@example.com", client_address="198.51.100.0"
            )
    assert any(
        "Global email code soft limit reached (150 in 24h)" in record.getMessage()
        for record in caplog.records
    )
    caplog.clear()

    # ...while a first request of the day from anywhere else still goes, once.
    limits.check_send(normalized_email="member@example.com", client_address="192.0.2.1")
    with pytest.raises(AccountAPIError, match="rate_limited"):
        limits.check_send(normalized_email="member@example.com", client_address="192.0.2.1")

    # The hard cap of 250 stops everyone, below the mailbox's 300 a day.
    for number in range(99):
        limits.check_send(
            normalized_email=f"first{number}@example.com",
            client_address=f"203.0.113.{number}",
        )
    with caplog.at_level(logging.WARNING, logger="app.services.email_codes"):
        with pytest.raises(AccountAPIError, match="rate_limited"):
            limits.check_send(
                normalized_email="late@example.com", client_address="192.0.2.200"
            )
    assert any(
        "Global email code sending limit reached (250 in 24h)" in record.getMessage()
        for record in caplog.records
    )


def test_guessing_is_limited_per_address_and_per_ip(api):
    outcomes = [
        _outcome(_reset_confirm(api, "target@example.com", "000000")) for _ in range(11)
    ]
    assert outcomes == [(400, "invalid_code")] * 10 + [(429, "rate_limited")]

    # The refused eleventh call already counted against the IP: 19 are left.
    spread = [
        _outcome(_reset_confirm(api, f"spread{number}@example.com", "000000"))
        for number in range(20)
    ]
    assert spread == [(400, "invalid_code")] * 19 + [(429, "rate_limited")]


def test_guesses_from_another_ip_never_lock_the_member_out(api):
    limits = api.service.email_limits
    for _ in range(10):
        limits.check_guess(address_key="member", client_address="203.0.113.7")
    with pytest.raises(AccountAPIError, match="rate_limited"):
        limits.check_guess(address_key="member", client_address="203.0.113.7")

    limits.check_guess(address_key="member", client_address="198.51.100.4")
    # A neighbouring IPv6 address is the same client, so it gains nothing.
    for _ in range(10):
        limits.check_guess(address_key="other", client_address="2001:db8::1")
    with pytest.raises(AccountAPIError, match="rate_limited"):
        limits.check_guess(address_key="other", client_address="2001:db8::2")


# ── two sign-in methods on one account ────────────────────────────────


def _link_email_token(api, access_token: str) -> str:
    reauth = _post(
        api,
        "/v1/auth/reauth",
        {
            "provider": "yandex",
            "provider_access_token": "mock-yandex-new",
            "scope": "link_email",
        },
        access_token,
    )
    assert reauth.status_code == 200, reauth.text
    return reauth.json()["reauth_token"]


def _add_email(api, access_token: str, email: str, reauth_token: str):
    return _post(
        api,
        "/v1/auth/email/add",
        {"email": email, "password": PASSWORD, "reauth_token": reauth_token},
        access_token,
    )


def test_a_yandex_member_adds_email_and_password(api):
    tokens = harness._signup(api)
    access = tokens["access_token"]
    reauth_token = _link_email_token(api, access)

    requested = _add_email(api, access, "Second@Example.com", reauth_token)
    assert requested.status_code == 202
    assert requested.json()["status"] == "verification_required"
    assert _outcome(_login(api, "second@example.com", PASSWORD)) == (401, "invalid_credentials")
    # The reauthentication was spent.
    reused = _add_email(api, access, "third@example.com", reauth_token)
    assert _outcome(reused) == (401, "reauth_expired")

    # Another session of the same account cannot finish it.
    other = harness._exchange(api, provider="yandex", provider_token="mock-yandex-new").json()
    code = harness._mailed_code(api, "second@example.com")
    foreign = _post(api, "/v1/auth/email/add/confirm", {"code": code}, other["access_token"])
    assert _outcome(foreign) == (400, "invalid_code")

    confirmed = _post(api, "/v1/auth/email/add/confirm", {"code": code}, access)
    assert confirmed.json() == {"status": "linked", "provider": "email"}
    profile = api.client.get("/v1/me", headers=api.headers(access)).json()
    assert [item["provider"] for item in profile["linked_providers"]] == ["email", "yandex"]
    assert profile["primary_provider"]["provider"] == "yandex"
    login = _login(api, "second@example.com", PASSWORD).json()
    assert login["profile"] == tokens["profile"]

    again = _post(
        api,
        "/v1/auth/reauth",
        {"provider": "yandex", "provider_access_token": "mock-yandex-new", "scope": "link_email"},
        access,
    )
    assert _outcome(again) == (409, "identity_already_linked")


def test_adding_another_members_address_is_refused_without_mail(api):
    harness._email_signup(api, email="owner@example.com", nickname="OwnerLeaf")
    access = harness._signup(api)["access_token"]
    sent_before = len(api.mailer.outbox)

    requested = _add_email(api, access, "owner@example.com", _link_email_token(api, access))

    assert _outcome(requested) == (409, "email_already_registered")
    assert len(api.mailer.outbox) == sent_before
    with api.service.repository.transaction() as transaction:
        assert len(list(transaction.scalars(select(PasswordCredential)))) == 1


def test_an_email_member_links_yandex(api):
    tokens = harness._email_signup(api, email="first@example.com", password=PASSWORD)
    access = tokens["access_token"]
    reauth = _post(
        api,
        "/v1/auth/email/reauth",
        {"password": PASSWORD, "scope": "link_yandex"},
        access,
    ).json()

    linked = _post(
        api,
        "/v1/auth/yandex/link",
        {"provider_access_token": "mock-yandex-new", "reauth_token": reauth["reauth_token"]},
        access,
    )

    assert linked.json() == {"status": "linked", "provider": "yandex"}
    exchanged = harness._exchange(api, provider="yandex", provider_token="mock-yandex-new").json()
    assert exchanged["status"] == "authenticated"
    assert exchanged["profile"] == tokens["profile"]


# ── deletion ──────────────────────────────────────────────────────────


def test_deletion_erases_the_address_before_community_cleanup_succeeds(api):
    tokens = harness._email_signup(api, email="bye@example.com", password=PASSWORD)
    access = tokens["access_token"]
    # A reset code and an unfinished sign-up also refer to the address.
    _reset_request(api, "bye@example.com")
    _register(api, "bye@example.com")
    api.service.deletion_dispatcher = lambda _actor_id: False
    reauth = _post(
        api, "/v1/auth/email/reauth", {"password": PASSWORD, "scope": "deletion"}, access
    ).json()

    deletion = api.client.request(
        "DELETE",
        "/v1/me",
        headers=api.headers(access),
        json={"reauth_token": reauth["reauth_token"]},
    )

    assert deletion.status_code == 202
    with api.service.repository.transaction() as transaction:
        assert transaction.scalar(select(PasswordCredential)).email_ciphertext is None
        assert transaction.scalar(select(PendingPasswordCredential)) is None
        assert transaction.scalar(select(EmailCode)) is None
        live = select(PendingSignup).where(
            PendingSignup.provider == "email",
            PendingSignup.consumed_at.is_(None),
            PendingSignup.cancelled_at.is_(None),
        )
        assert transaction.scalar(live) is None

    api.service.deletion_dispatcher = lambda _actor_id: True
    api.clock.advance(timedelta(days=1))
    assert api.service.process_deletion_jobs()["completed"] == 1
    with api.service.repository.transaction() as transaction:
        assert transaction.scalar(select(Account)) is None
        assert transaction.scalar(select(PasswordCredential)) is None
