"""The prompt-cache check: per-call totals (``ai_services.record_prompt_cache``)
and the staff status component that reads them (``routes_admin_ops``).

Every completion adds counts only (feature, requests, cacheable requests, hits,
prompt and cached-prompt tokens) to the daily usage totals; the "Prompt cache"
component turns a week of them into up / degraded without any extra request.
"""

from __future__ import annotations

import pytest

import ai_services
import main
import routes_admin_ops
import usage_metrics
from tests.llm_stub import TEST_BASE_URL, mock_llm_post

METRIC = ai_services.PROMPT_CACHE_METRIC


@pytest.fixture
def store(tmp_path, monkeypatch):
    """A private usage store with an empty buffer and a configured backend."""
    usage_metrics.discard_pending()
    monkeypatch.setattr(usage_metrics, "USAGE_METRICS_DB_PATH", tmp_path / "usage.db")
    monkeypatch.setattr(ai_services, "LLM_BASE_URL", TEST_BASE_URL)
    yield usage_metrics
    usage_metrics.discard_pending()


def _totals() -> dict[tuple[str, str], int]:
    day = usage_metrics.today()
    return {
        (feature, field): n
        for _day, _metric, feature, field, _k3, n in usage_metrics.rows([METRIC], day, day)
    }


def test_a_completion_adds_its_cache_counts(store, monkeypatch):
    usage = {
        "prompt_tokens": 2000, "completion_tokens": 50,
        "prompt_tokens_details": {"cached_tokens": 1536},
    }
    mock_llm_post(monkeypatch, finish_reason="stop", usage=usage)
    ai_services._call_llm("system", [{"role": "user", "content": "hi"}], feature="doctor")

    assert _totals() == {
        ("doctor", "requests"): 1,
        ("doctor", "eligible"): 1,
        ("doctor", "hits"): 1,
        ("doctor", "input_tokens"): 2000,
        ("doctor", "cached_tokens"): 1536,
    }


def test_a_short_prompt_is_counted_but_not_cacheable(store, monkeypatch):
    mock_llm_post(monkeypatch, finish_reason="stop", usage={"prompt_tokens": 300})
    ai_services._call_llm("system", [{"role": "user", "content": "hi"}], feature="nonsense")

    assert _totals() == {("other", "requests"): 1, ("other", "input_tokens"): 300}


def test_a_truncated_reply_still_counts(store, monkeypatch):
    mock_llm_post(monkeypatch, finish_reason="length", usage={"prompt_tokens": 1500})
    with pytest.raises(RuntimeError):
        ai_services._call_llm(
            "system", [{"role": "user", "content": "hi"}],
            require_complete=True, feature="species",
        )

    assert _totals()[("species", "eligible")] == 1


def _add(feature: str, *, requests: int, eligible: int, hits: int, tokens: int, cached: int):
    usage_metrics.add([
        (METRIC, feature, "requests", requests),
        (METRIC, feature, "eligible", eligible),
        (METRIC, feature, "hits", hits),
        (METRIC, feature, "input_tokens", tokens),
        (METRIC, feature, "cached_tokens", cached),
    ])


def test_status_is_up_when_the_cache_serves(store):
    _add("doctor", requests=4, eligible=4, hits=3, tokens=8000, cached=4000)
    _add("species", requests=2, eligible=2, hits=0, tokens=4000, cached=0)

    component = routes_admin_ops._prompt_cache_component(main)

    assert component["state"] == "up"
    assert component["summary"].startswith("33.3% of prompt tokens came from the cache")
    details = component["details"]
    assert details["requests"] == 6 and details["requests_with_cache_hit"] == 3
    assert details["cached_token_percent"] == 33.3
    assert details["doctor_cached"] == "3 of 4 requests, 50% of prompt tokens"
    assert details["species_cached"] == "0 of 2 requests, 0% of prompt tokens"
    assert "care_plan_cached" not in details


def test_status_is_degraded_when_cacheable_requests_never_hit(store):
    _add("doctor", requests=7, eligible=5, hits=0, tokens=9000, cached=0)

    component = routes_admin_ops._prompt_cache_component(main)

    assert component["state"] == "degraded"
    assert "No cache hit in 5 cacheable requests" in component["summary"]


def test_status_waits_for_enough_evidence(store):
    _add("care_plan", requests=9, eligible=2, hits=0, tokens=4000, cached=0)

    component = routes_admin_ops._prompt_cache_component(main)

    assert component["state"] == "up"
    assert component["summary"].startswith("Too few cacheable requests to judge (2 in")


def test_status_without_traffic_or_backend(store, monkeypatch):
    assert routes_admin_ops._prompt_cache_component(main)["summary"].startswith(
        "No LLM request in"
    )
    monkeypatch.setattr(ai_services, "LLM_BASE_URL", "")
    assert routes_admin_ops._prompt_cache_component(main)["state"] == "disabled"
