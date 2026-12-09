"""AI Plant Doctor: the chat sheet's per-session conversation over the chat backend.

Owns the session map, its turn/token/message caps and the doctor's counters; the
transport (``_call_llm``), the shared prompt prefix and the key check stay
in ``ai_services`` and are reached as ``ai_services.name`` at call time, so a
test that patches one there is seen here.
"""
from __future__ import annotations

import json
import logging
import re
import threading
import time
from typing import Any, NamedTuple

try:
    from . import ai_services
    from .config import get_int, get_str
except ImportError:
    import ai_services
    from config import get_int, get_str

logger = logging.getLogger(__name__)

# ── Configuration (config.json + env fallback) ──────────────────────


CHAT_SESSION_TURN_CAP = get_int("CHAT_SESSION_TURN_CAP", 20)
# Reasoning tokens count in completion_tokens, so they draw down this budget
# too. At 8000 a medium-effort conversation hit the cap after ~5 turns and the
# doctor went silent well before the 20-turn cap that is meant to be the
# binding limit. 32000 keeps turn_count the thing that ends a session (20 turns
# of this size is still well under a cent on luna pricing).
CHAT_SESSION_TOKEN_CAP = get_int("CHAT_SESSION_TOKEN_CAP", 32000)
CHAT_SESSION_TTL_SEC = get_int("CHAT_SESSION_TTL_SEC", 3600)
# Hard cap on retained messages per session — independent of the turn
# count cap, this protects against very long single-turn messages
# accumulating unbounded memory before the TTL GC reclaims the session.
CHAT_SESSION_MAX_MESSAGES = get_int("CHAT_SESSION_MAX_MESSAGES", 60)
# How many recent messages we forward to the LLM each turn. Keeps the
# context window predictable independent of total session history.
CHAT_HISTORY_KEEP_LAST = get_int("CHAT_HISTORY_KEEP_LAST", 12)
# Hardcap on live sessions: a client spamming unique session_ids must not grow
# the map unbounded between the per-turn TTL sweeps.
CHAT_SESSION_MAX_SESSIONS = get_int("CHAT_SESSION_MAX_SESSIONS", 10000)


# ── Plans ────────────────────────────────────────────────────────────
# Free members get the base doctor (``LLM_MODEL``, the limits above). Plus and
# Pro get a stronger one: their own model, more reasoning, a longer answer, a
# longer memory of the conversation and roomier session caps. A model left
# blank keeps the base model, so a deployment without these set behaves as
# before; a plan model the backend refuses falls back to the base model for
# that turn instead of silencing the doctor.
CHAT_MODEL_PLUS = get_str("CHAT_MODEL_PLUS", "").strip()
CHAT_MODEL_PRO = get_str("CHAT_MODEL_PRO", "").strip()
CHAT_MAX_TOKENS_PLUS = get_int("CHAT_MAX_TOKENS_PLUS", 3072)
CHAT_MAX_TOKENS_PRO = get_int("CHAT_MAX_TOKENS_PRO", 4096)
CHAT_REASONING_EFFORT_PLUS = get_str("CHAT_REASONING_EFFORT_PLUS", "medium").strip().lower()
CHAT_REASONING_EFFORT_PRO = get_str("CHAT_REASONING_EFFORT_PRO", "high").strip().lower()

_PLUS_DEPTH = (
    "## Depth for this owner\n\n"
    "This owner has the Plus plan. Replace the 3-6 sentence limit with a complete, "
    "well-organised answer: the most likely cause and why, what to do today, and what "
    "to check over the next two weeks. Stay specific to their plant and symptoms."
)
_PRO_DEPTH = (
    "## Depth for this owner\n\n"
    "This owner has the Pro plan. Replace the 3-6 sentence limit with an expert, "
    "thorough answer: rank the plausible causes and say how to tell them apart, give a "
    "step-by-step treatment plan with timing, name the mistakes that would make it "
    "worse, and say what recovery should look like and when to re-check. Ask one "
    "sharp follow-up question when a missing detail would change the advice."
)


class _DoctorTier(NamedTuple):
    """How one plan's doctor differs from the base one."""

    name: str
    model: str | None
    max_tokens: int | None
    reasoning_effort: str | None
    history_keep: int
    turn_cap: int
    token_cap: int
    total_timeout: float | None
    depth: str

    def call_kwargs(self) -> dict:
        kwargs: dict = {}
        if self.model:
            kwargs["model"] = self.model
        if self.max_tokens:
            kwargs["max_tokens"] = self.max_tokens
        if self.reasoning_effort:
            kwargs["reasoning_effort"] = self.reasoning_effort
        if self.total_timeout:
            kwargs["total_timeout"] = self.total_timeout
        return kwargs


def _tier_for(plan: str | None) -> _DoctorTier:
    """The doctor a plan gets; anything but ``plus`` or ``pro`` is the base one.
    Read at call time so a test (or a hot config) can change the knobs."""
    name = (plan or "").strip().lower()
    if name == "pro":
        return _DoctorTier(
            "pro", CHAT_MODEL_PRO or None, CHAT_MAX_TOKENS_PRO,
            CHAT_REASONING_EFFORT_PRO or None,
            history_keep=max(CHAT_HISTORY_KEEP_LAST, 24),
            turn_cap=max(CHAT_SESSION_TURN_CAP, 40),
            token_cap=max(CHAT_SESSION_TOKEN_CAP, 80000),
            total_timeout=60.0, depth=_PRO_DEPTH,
        )
    if name == "plus":
        return _DoctorTier(
            "plus", CHAT_MODEL_PLUS or None, CHAT_MAX_TOKENS_PLUS,
            CHAT_REASONING_EFFORT_PLUS or None,
            history_keep=max(CHAT_HISTORY_KEEP_LAST, 16),
            turn_cap=max(CHAT_SESSION_TURN_CAP, 30),
            token_cap=max(CHAT_SESSION_TOKEN_CAP, 48000),
            total_timeout=45.0, depth=_PLUS_DEPTH,
        )
    return _DoctorTier(
        "free", None, None, None,
        history_keep=CHAT_HISTORY_KEEP_LAST,
        turn_cap=CHAT_SESSION_TURN_CAP,
        token_cap=CHAT_SESSION_TOKEN_CAP,
        total_timeout=None, depth="",
    )


# The chat doctor's own task block. Everything it used to restate — the
# taxonomy, the scope and injection rules, "generic active ingredients only" —
# now lives once in _HOUSE_PREAMBLE above.
_DOCTOR_TASK = """## Your task

You are the app's AI Plant Doctor, answering the owner's question in a chat sheet.

- 3-6 sentences. Specific, actionable, friendly.
- Ground the answer in the taxonomy above and in the classifier verdict the owner already
  has (supplied below when the app has one).
- If the owner describes edema or sunburn, ask about the watering, light and fertiliser
  routine, advise from first principles, and say plainly that the model has not diagnosed
  it.
- For a symptom outside the taxonomy entirely, say so, and suggest a photo scan or a local
  nursery.
- Cite the care guide with a token like [[doc:leaf_spot]] immediately after the
  condition's name. At most one per reply, only where it is relevant, double square
  brackets exactly as shown, and only a key from the care-guide list above or `healthy`."""


class _ChatSession:
    __slots__ = (
        "session_id", "messages", "tokens_in", "tokens_out", "turn_count",
        "created_at", "last_active",
    )

    def __init__(self, session_id: str):
        self.session_id = session_id
        self.messages: list[dict] = []   # [{"role": "user"|"assistant", "content": str}]
        self.tokens_in = 0
        self.tokens_out = 0
        self.turn_count = 0
        self.created_at = time.time()
        self.last_active = self.created_at

    def trim_for_context(self, keep_last: int = 12) -> list[dict]:
        """Trim message history for the next request — send at most the last N.

        Trimming happens in BLOCKS, not one message at a time. A plain
        ``messages[-keep_last:]`` window slides forward on every turn, so the
        moment a session outgrows ``keep_last`` the request prefix changes
        every single turn and the provider's prompt cache misses forever after
        — exactly when the history is longest and caching would pay the most.
        Dropping a block at a time instead holds the prefix byte-identical for
        several consecutive turns, then re-pays the cache write once.

        The block is even so the surviving window still opens on a "user"
        message, and the result never exceeds ``keep_last``.
        """
        n = len(self.messages)
        if n <= keep_last:
            return list(self.messages)
        block = max(2, keep_last // 2)
        block -= block % 2
        drop = -(-(n - keep_last) // block) * block   # round up to a whole block
        return self.messages[drop:]

    def append(self, role: str, content: str) -> None:
        """Append a message and enforce CHAT_SESSION_MAX_MESSAGES."""
        self.messages.append({"role": role, "content": content})
        excess = len(self.messages) - CHAT_SESSION_MAX_MESSAGES
        if excess > 0:
            del self.messages[:excess]


_chat_sessions: dict[str, _ChatSession] = {}
_chat_lock = threading.Lock()


def _gc_chat_sessions(now: float) -> None:
    stale = [
        sid for sid, sess in _chat_sessions.items()
        if now - sess.last_active > CHAT_SESSION_TTL_SEC
    ]
    for sid in stale:
        del _chat_sessions[sid]
    # Hardcap even within TTL: evict the least-recently-active beyond the cap
    # so a flood of unique session_ids can't OOM the process before the sweep.
    over = len(_chat_sessions) - CHAT_SESSION_MAX_SESSIONS
    if over > 0:
        for sid in sorted(
            _chat_sessions, key=lambda s: _chat_sessions[s].last_active
        )[:over]:
            del _chat_sessions[sid]


_DIAG_TOKEN_RE = re.compile(r"^[a-z][a-z0-9_]{0,40}(:[a-z0-9_]{1,40})?$")


def _sanitize_diagnosis_context(ctx: dict) -> dict:
    """Coerce the (client-supplied) diagnosis context into a strict
    shape before it is embedded in the system prompt.

    ``/api/chat`` callers control ``diagnosis_context``, so the raw
    ``class`` / ``warnings`` strings are an untrusted prompt-injection
    surface (free text in a *system* message carries the most weight).
    We keep only values that match a tight token shape — lowercase
    identifiers, no whitespace, no newlines — so no natural-language
    instruction can ride along, and clamp confidence to [0, 1].
    """
    raw_class = ctx.get("class_name") or ctx.get("disease_name") or ""
    cls = raw_class if _DIAG_TOKEN_RE.match(str(raw_class)) else None

    severity = ctx.get("severity")
    if severity not in ("low", "medium", "high"):
        severity = None

    raw_conf: Any = ctx.get("confidence")
    try:
        conf = float(raw_conf)
        conf = round(max(0.0, min(1.0, conf)), 4)
    except (TypeError, ValueError):
        conf = None

    warnings: list[str] = []
    for w in (ctx.get("warnings") or [])[:8]:
        if isinstance(w, str) and _DIAG_TOKEN_RE.match(w):
            warnings.append(w)

    # Species is a plant NAME (spaces, capitals, Cyrillic) so the strict
    # lowercase-token filter can't apply — but it's still client-supplied, so
    # drop newlines/control chars (an injected value can't break out of its
    # JSON line into a fake system instruction), collapse whitespace, and cap
    # length. It stays a labeled data value the model reads as context.
    species = None
    raw_species = ctx.get("species")
    if isinstance(raw_species, str):
        cleaned = " ".join(raw_species.split())
        cleaned = "".join(ch for ch in cleaned if ch.isprintable())[:80].strip()
        species = cleaned or None

    return {
        "class": cls, "species": species, "confidence": conf,
        "severity": severity, "warnings": warnings,
    }


def _build_system_text(
    locale: str, diagnosis_context: dict | None, depth: str = "",
) -> str:
    """Compose the doctor's system prompt: house preamble + doctor task +
    locale hint + optional structured diagnosis context. Plain string so
    the backend receives one clean system message.

    The two volatile parts trail the two stable ones deliberately — the
    diagnosis blob changes the moment the owner scans a different plant, and
    ahead of the preamble it would cost a full-price re-read of every cached
    token behind it (see ``_system_prompt``).
    """
    locale_hint = (
        "Reply in Russian." if locale.lower().startswith("ru")
        else "Reply in English."
    )
    diagnosis = ""
    if diagnosis_context:
        compact = _sanitize_diagnosis_context(diagnosis_context)
        diagnosis = "Latest classifier output:\n" + json.dumps(compact, ensure_ascii=False)
    return ai_services._system_prompt(_DOCTOR_TASK, locale_hint, diagnosis, depth)


@ai_services._plain_punctuation_result
def chat_reply(
    *,
    session_id: str,
    user_message: str,
    locale: str = "en",
    diagnosis_context: dict | None = None,
    plan: str | None = None,
) -> dict:
    """Reply to a single user turn within a session.

    Enforces per-session caps (turn count + token budget) BEFORE making
    the API call so a rogue client can't drain the budget by spamming
    long messages. ``diagnosis_context`` is the optional last analyse
    response so the doctor can ground the reply in actual classifier
    output. ``plan`` (``plus`` or ``pro``) selects the stronger doctor.
    """
    now = time.time()
    tier = _tier_for(plan)
    user_message = (user_message or "").strip()
    if not user_message:
        return {"available": False, "reply": "", "reason": "empty_message"}
    if len(user_message) > 2000:
        return {"available": False, "reply": "", "reason": "message_too_long"}

    if not ai_services.llm_configured():
        # "no_api_key" is the wire reason the app maps to its "not configured"
        # message; it now means "no chat backend set", the same thing to a user.
        return {
            "available": False,
            "reply": "",
            "reason": "no_api_key",
            "fallback": (
                "AI Plant Doctor is offline (not configured). "
                "Use the diagnosis treatment list for now."
            ),
        }

    with _chat_lock:
        _gc_chat_sessions(now)
        sess = _chat_sessions.get(session_id)
        if sess is None:
            sess = _ChatSession(session_id)
            _chat_sessions[session_id] = sess
        if sess.turn_count >= tier.turn_cap:
            return {
                "available": False,
                "reply": "",
                "reason": "session_turn_cap",
                "turn_cap": tier.turn_cap,
            }
        if sess.tokens_in + sess.tokens_out >= tier.token_cap:
            return {
                "available": False,
                "reply": "",
                "reason": "session_token_cap",
                "token_cap": tier.token_cap,
            }
        sess.last_active = now
        history = sess.trim_for_context(keep_last=tier.history_keep)

    system_text = _build_system_text(locale, diagnosis_context, tier.depth)
    user_blocks = list(history) + [{"role": "user", "content": user_message}]

    kwargs = tier.call_kwargs()
    kwargs["feature"] = "doctor"
    model_used = kwargs.get("model") or ai_services.LLM_MODEL
    try:
        # The surface where prompt caching pays MOST: the system prompt plus a
        # growing history is re-sent verbatim every turn, so each turn reads
        # back what the last one wrote; `prompt_cache_key` (set in `_call_llm`)
        # routes every turn to the machine holding that prefix.
        try:
            reply_text, tin, tout, cache_stats = ai_services._call_llm(
                system_text, user_blocks, **kwargs,
            )
        except Exception:  # noqa: BLE001 - one retry on the base model, see below
            if "model" not in kwargs:
                raise
            # A plan model the backend does not know (or has no capacity for)
            # must not cost a paying member their answer.
            logger.warning("AI Plant Doctor plan model failed; retrying on the base model")
            kwargs.pop("model")
            model_used = ai_services.LLM_MODEL
            reply_text, tin, tout, cache_stats = ai_services._call_llm(
                system_text, user_blocks, **kwargs,
            )
    except Exception:  # noqa: BLE001 - prompt/provider details stay out of logs
        logger.warning("AI Plant Doctor chat failed")
        return {"available": False, "reply": "", "reason": "api_error"}

    if not reply_text:
        # Empty completion (provider stutter, content filter, etc.).
        # Don't burn the user's turn or token budget on it — the client
        # will resurface the prompt and retry.
        logger.warning("AI Plant Doctor got an empty reply")
        return {"available": False, "reply": "", "reason": "empty_reply"}

    with _chat_lock:
        sess.append("user", user_message)
        sess.append("assistant", reply_text)
        sess.tokens_in += tin
        sess.tokens_out += tout
        sess.turn_count += 1
        sess.last_active = time.time()
        # Snapshot session counters inside the lock — another concurrent
        # turn for the same session_id would otherwise mutate them
        # between the increment and the response build.
        turns_used = sess.turn_count
        tokens_used = sess.tokens_in + sess.tokens_out
        budget_left_tokens = max(0, tier.token_cap - tokens_used)
        budget_left_turns = max(0, tier.turn_cap - turns_used)

    return {
        "available": True,
        "reply": reply_text,
        "model": model_used,
        "provider": "llm",
        # cached_input_tokens is a SUBSET of input_tokens (the part the
        # provider served from its prompt cache), not an addition to it.
        "usage": {
            "input_tokens": tin,
            "output_tokens": tout,
            "cached_input_tokens": cache_stats["cached_tokens"],
        },
        "session": {
            "session_id": session_id,
            "turns_used": turns_used,
            "turns_remaining": budget_left_turns,
            "tokens_used": tokens_used,
            "tokens_remaining": budget_left_tokens,
        },
    }
