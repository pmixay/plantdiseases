from __future__ import annotations

import pytest
from app.config import Settings
from app.main import create_app
from app.providers.registry import build_provider_registry
from fastapi.testclient import TestClient


class _FakeDatabase:
    def __init__(self, *, available: bool = True):
        self.available = available
        self.closed = False

    def ping(self) -> None:
        if not self.available:
            raise RuntimeError("postgresql://private-user:private-password@db.invalid/accounts")

    def close(self) -> None:
        self.closed = True


def _settings() -> Settings:
    return Settings.from_env(
        {
            "ENVIRONMENT": "test",
            "AUTH_PROVIDER_MODE": "mock",
            "ACCOUNT_ISSUER": "http://beta-account-api:8000",
            "ACCOUNT_AUDIENCE": "plantdiseases-app",
            "ACCOUNT_DATABASE_URL": (
                "postgresql+psycopg://beta:synthetic-test-only@beta-postgres/plantdisease_beta"
            ),
        }
    )


def test_health_and_readiness_contracts():
    database = _FakeDatabase()
    with TestClient(create_app(_settings(), database=database)) as client:
        health = client.get("/health")
        assert health.status_code == 200
        assert health.json() == {
            "status": "ok",
            "service": "account-api",
            "environment": "test",
            "provider_mode": "mock",
        }

        ready = client.get("/ready")
        assert ready.status_code == 200
        assert ready.json() == {
            "status": "ready",
            "providers": ["vk", "yandex"],
            "database": "ok",
            "push_delivery": "disabled",
            "mail_delivery": "disabled",
        }
    assert database.closed is True


def _mail_settings(tmp_path, **overrides: str) -> Settings:
    secret = tmp_path / "smtp-password"
    secret.write_text("synthetic-smtp-password\n", encoding="utf-8")
    secret.chmod(0o400)
    env = {
        "ENVIRONMENT": "test",
        "AUTH_PROVIDER_MODE": "mock",
        "ACCOUNT_ISSUER": "http://beta-account-api:8000",
        "ACCOUNT_AUDIENCE": "plantdiseases-app",
        "ACCOUNT_DATABASE_URL": (
            "postgresql+psycopg://beta:synthetic-test-only@beta-postgres/plantdisease_beta"
        ),
        "ACCOUNT_ALLOW_EPHEMERAL_KEYS": "true",
        "EMAIL_PASSWORD_AUTH_ENABLED": "true",
        "SMTP_HOST": "smtp-private-host.invalid",
        "SMTP_PORT": "587",
        "SMTP_USER": "mailer@example.com",
        "SMTP_FROM": "PlantDiseases <mailer@example.com>",
        "SMTP_PASSWORD_FILE": str(secret),
    }
    env.update(overrides)
    return Settings.from_env(env)


class _SessionDatabase(_FakeDatabase):
    def __init__(self, engine):
        super().__init__()
        from sqlalchemy.orm import Session, sessionmaker

        self.session_factory = sessionmaker(bind=engine, class_=Session)


@pytest.mark.parametrize(
    ("overrides", "expected"),
    [
        ({}, "configured"),
        ({"SMTP_PORT": "not-a-port"}, "unavailable"),
        ({"EMAIL_PASSWORD_AUTH_ENABLED": "false"}, "disabled"),
    ],
)
def test_readiness_reports_mail_configuration_without_connecting(
    tmp_path, db_engine, monkeypatch, overrides, expected
):
    import smtplib

    def refuse(*_args, **_kwargs):
        raise AssertionError("/ready must not open an SMTP connection")

    monkeypatch.setattr(smtplib, "SMTP", refuse)
    monkeypatch.setattr(smtplib, "SMTP_SSL", refuse)
    settings = _mail_settings(tmp_path, **overrides)
    with TestClient(create_app(settings, database=_SessionDatabase(db_engine))) as client:
        ready = client.get("/ready")
    assert ready.status_code == 200
    assert ready.json()["mail_delivery"] == expected
    assert "smtp-private-host" not in ready.text
    assert "mailer@example.com" not in ready.text


def _push_settings(key_file) -> Settings:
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
            "FCM_SERVICE_ACCOUNT_FILE": str(key_file),
        }
    )


def _firebase_key_file(tmp_path):
    import json

    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    path = tmp_path / "fcm-service-account.json"
    path.write_text(
        json.dumps(
            {
                "type": "service_account",
                "project_id": "synthetic-plants-1",
                "private_key_id": "synthetic-key-id",
                "private_key": private_key.private_bytes(
                    serialization.Encoding.PEM,
                    serialization.PrivateFormat.PKCS8,
                    serialization.NoEncryption(),
                ).decode("ascii"),
                "client_email": "push@synthetic-plants-1.iam.gserviceaccount.com",
                "token_uri": "https://oauth2.googleapis.com/token",
            }
        ),
        encoding="utf-8",
    )
    path.chmod(0o400)
    return path


def test_a_firebase_key_turns_push_on_without_contacting_google(
    tmp_path, db_engine, monkeypatch
):
    import urllib.request

    def refuse(*_args, **_kwargs):
        raise AssertionError("starting up or /ready must not call Google")

    monkeypatch.setattr(urllib.request.OpenerDirector, "open", refuse)
    settings = _push_settings(_firebase_key_file(tmp_path))
    application = create_app(settings, database=_SessionDatabase(db_engine))
    with TestClient(application) as client:
        ready = client.get("/ready")

    assert ready.json()["push_delivery"] == "configured"
    assert application.state.push_delivery_service is not None
    assert application.state.account_service.notification_sink is not None
    assert "synthetic-plants-1" not in ready.text


def test_a_rejected_firebase_key_leaves_sign_in_up_and_push_unavailable(tmp_path, db_engine):
    settings = _push_settings(tmp_path / "absent.json")
    application = create_app(settings, database=_SessionDatabase(db_engine))
    with TestClient(application) as client:
        ready = client.get("/ready")

    assert ready.status_code == 200
    assert ready.json()["push_delivery"] == "unavailable"
    assert application.state.push_delivery_service is None


def test_every_response_gets_fresh_server_owned_request_id_and_safety_headers():
    with TestClient(create_app(_settings(), database=_FakeDatabase())) as client:
        first = client.get("/health", headers={"X-Request-ID": "caller-controlled"})
        second = client.get("/health")

    first_id = first.headers["X-Request-ID"]
    second_id = second.headers["X-Request-ID"]
    assert len(first_id) == 32
    assert first_id != "caller-controlled"
    assert second_id != first_id
    assert first.headers["Cache-Control"] == "no-store"
    assert first.headers["X-Content-Type-Options"] == "nosniff"
    assert first.headers["X-Frame-Options"] == "DENY"
    assert first.headers["Referrer-Policy"] == "no-referrer"


def test_at_least_one_provider_adapter_is_required():
    try:
        create_app(_settings(), providers={}, database=_FakeDatabase())
    except ValueError as exc:
        assert str(exc) == "At least one supported provider adapter is required"
    else:
        raise AssertionError("create_app accepted an empty provider registry")


def test_one_provider_adapter_is_a_ready_service():
    yandex = build_provider_registry(_settings())["yandex"]
    with TestClient(
        create_app(_settings(), providers={"yandex": yandex}, database=_FakeDatabase())
    ) as client:
        assert client.get("/ready").json()["providers"] == ["yandex"]


def test_cors_allows_only_the_explicit_origin():
    settings = Settings.from_env(
        {
            "ENVIRONMENT": "test",
            "AUTH_PROVIDER_MODE": "mock",
            "ACCOUNT_ISSUER": "http://beta-account-api:8000",
            "ACCOUNT_AUDIENCE": "plantdiseases-app",
            "ACCOUNT_DATABASE_URL": (
                "postgresql+psycopg://beta:synthetic-test-only@beta-postgres/plantdisease_beta"
            ),
            "CORS_ORIGINS": "https://allowed.invalid",
        }
    )
    with TestClient(create_app(settings, database=_FakeDatabase())) as client:
        allowed = client.options(
            "/health",
            headers={
                "Origin": "https://allowed.invalid",
                "Access-Control-Request-Method": "GET",
            },
        )
        denied = client.get("/health", headers={"Origin": "https://denied.invalid"})
        push_preflight = client.options(
            "/v1/push/device",
            headers={
                "Origin": "https://allowed.invalid",
                "Access-Control-Request-Method": "PUT",
            },
        )

    assert allowed.status_code == 200
    assert allowed.headers["Access-Control-Allow-Origin"] == "https://allowed.invalid"
    assert push_preflight.status_code == 200
    assert "PUT" in push_preflight.headers["Access-Control-Allow-Methods"]
    assert "Access-Control-Allow-Origin" not in denied.headers


def test_readiness_failure_is_redacted():
    with TestClient(create_app(_settings(), database=_FakeDatabase(available=False))) as client:
        response = client.get("/ready")
    assert response.status_code == 503
    assert response.json() == {"status": "unavailable"}
    assert "private-password" not in response.text
