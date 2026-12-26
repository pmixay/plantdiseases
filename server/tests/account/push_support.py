"""A push sender double for account tests: records sends, answers on script."""

from __future__ import annotations

from collections.abc import Callable, Mapping
from dataclasses import dataclass, field

from app.push_sender import PushOutcome, PushResult


@dataclass(slots=True)
class SentPush:
    token: str
    data: dict[str, str]
    collapse_key: str
    ttl_seconds: int


@dataclass(slots=True)
class RecordingPushSender:
    """Answers ``SENT`` unless a token has a scripted result or a hook says otherwise."""

    sent: list[SentPush] = field(default_factory=list)
    results: dict[str, PushResult] = field(default_factory=dict)
    default: PushResult = field(default_factory=lambda: PushResult(PushOutcome.SENT))
    on_send: Callable[[SentPush], None] | None = None

    def send(
        self,
        token: str,
        data: Mapping[str, str],
        *,
        collapse_key: str,
        ttl_seconds: int,
    ) -> PushResult:
        push = SentPush(token, dict(data), collapse_key, ttl_seconds)
        self.sent.append(push)
        if self.on_send is not None:
            self.on_send(push)
        return self.results.get(token, self.default)
