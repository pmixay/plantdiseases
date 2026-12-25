"""Up to three photos of one leaf: how they become one answer, and the route that takes them."""

import json
from uuid import uuid4

import pytest

import live_confirm
import main
import pipeline as pipeline_module
from tests.conftest import FakePipeline
from tests.test_admin_ops import _auth
from tests.test_live_confirm import PATH, _frame, _jpeg, ready  # noqa: F401 - ready is a fixture

NDJSON = "application/x-ndjson"
SPOT, MILDEW = "leaf_spot", "powdery_mildew"


def _view(name, confidence, *, warnings=(), reason=None, width=300):
    """What ``analyze`` says about one photo."""
    names = FakePipeline().classifier.CLASS_NAMES
    rest = (1 - confidence) / (len(names) - 1)
    probs = {n: confidence if n == name else rest for n in names}
    low = ["low_confidence"] if confidence < pipeline_module.HEALTHY_MIN_CONFIDENCE else []
    return {
        "class_name": name, "confidence": confidence, "all_probs": probs, "top_k": [],
        "warnings": [*low, *warnings], "severity": "low", "prediction_set": None,
        "abstained": reason is not None, "abstention_reason": reason,
        "verdict_status": "accepted" if reason is None else "abstained",
        "detection": {
            "is_diseased": reason is None and name not in ("healthy", "not_a_plant") and confidence >= 0.65,
            "detector_confidence": 0.9, "image_width": width, "image_height": 160,
            "regions": [], "primary_region": None,
        },
        "elapsed_ms": 10.0,
    }


def _combine(*views):
    return FakePipeline().combine_views(list(views))


def test_agreeing_sides_give_one_clean_answer():
    leaf = _combine(_view(SPOT, 0.9), _view(SPOT, 0.96), _view(SPOT, 0.84))
    assert leaf["class_name"] == SPOT and leaf["confidence"] == pytest.approx(0.9)
    assert leaf["warnings"] == [] and leaf["detection"]["is_diseased"]
    assert leaf["views"] == {"judged": 3, "agree": 3, "lead": 1}
    assert leaf["elapsed_ms"] == 30.0


def test_a_healthy_side_does_not_weaken_a_disease_two_sides_show():
    leaf = _combine(_view("healthy", 0.97), _view(SPOT, 0.9), _view(SPOT, 0.86))
    assert leaf["class_name"] == SPOT and leaf["confidence"] == pytest.approx(0.88)
    assert leaf["warnings"] == []
    assert leaf["views"] == {"judged": 3, "agree": 2, "lead": 1}


def test_a_disease_on_one_side_only_is_never_a_clean_answer():
    leaf = _combine(_view("healthy", 0.97), _view("healthy", 0.95), _view(SPOT, 0.9))
    assert leaf["class_name"] == "healthy"
    assert pipeline_module.VIEWS_DISAGREE in leaf["warnings"]
    assert not leaf["detection"]["is_diseased"]


def test_two_different_diseases_do_not_outvote_each_other_quietly():
    leaf = _combine(_view(SPOT, 0.95), _view(SPOT, 0.95), _view(MILDEW, 0.95))
    assert leaf["class_name"] == SPOT
    assert pipeline_module.VIEWS_DISAGREE in leaf["warnings"] and "low_confidence" in leaf["warnings"]


def test_a_weak_sign_on_one_side_is_only_part_of_the_average():
    leaf = _combine(_view("healthy", 0.98), _view("healthy", 0.98), _view(SPOT, 0.5))
    assert leaf["class_name"] == "healthy"
    assert pipeline_module.VIEWS_DISAGREE not in leaf["warnings"]


@pytest.mark.parametrize("views,answer", [
    ([_view("unknown", 0.0, reason="image_quality"), _view(SPOT, 0.9), _view(SPOT, 0.9)], None),
    ([_view("unknown", 0.0, reason="image_quality"), _view(SPOT, 0.9)], None),
    ([_view(SPOT, 0.9), _view(SPOT, 0.9), _view(SPOT, 0.4, reason="ood")], None),
    ([_view(SPOT, 0.9), _view(SPOT, 0.4, reason="ood")], "ood"),
    ([_view(SPOT, 0.9), _view("not_a_plant", 0.9, reason="not_a_plant")] * 2, "not_a_plant"),
    ([_view("unknown", 0.0, reason="image_quality")] * 3, "image_quality"),
])
def test_rejected_photos(views, answer):
    leaf = _combine(*views)
    assert leaf["abstention_reason"] == answer
    assert leaf["abstained"] is (answer is not None)
    if answer is None:
        assert leaf["class_name"] == SPOT and leaf["confidence"] == pytest.approx(0.9)


def _judge(monkeypatch, answers):
    """Gamma answers by the width of the photo."""
    seen = []

    def analyze(image):
        seen.append(image.width)
        return dict(answers[image.width], detection={**answers[image.width]["detection"], "image_width": image.width})

    monkeypatch.setattr(main.pipeline, "analyze", analyze)
    return seen


def _send(client, widths, views, *, request_id=None, **headers):
    return client.post(
        PATH, params={"views": views}, files=[_frame(_jpeg(w)) for w in widths],
        headers={**_auth("admin"), "X-Idempotency-Key": request_id or str(uuid4()), **headers},
    )


def test_one_answer_per_leaf_for_one_unit(client, ready, monkeypatch):  # noqa: F811
    seen = _judge(monkeypatch, {
        200: _view(SPOT, 0.9), 201: _view(SPOT, 0.94), 202: _view(SPOT, 0.86), 210: _view("healthy", 0.97),
        220: _view("healthy", 0.97), 221: _view("healthy", 0.97),
    })
    response = _send(client, [200, 201, 202, 210, 220, 221], "3,1,2")
    assert response.status_code == 200
    leaves = response.json()["results"]
    assert [leaf["class_name"] for leaf in leaves] == [SPOT, "healthy", "healthy"]
    assert [leaf.get("views") for leaf in leaves] == [
        {"judged": 3, "agree": 3, "lead": 1}, None, {"judged": 2, "agree": 2, "lead": 0},
    ]
    assert leaves[0]["detection"]["image_width"] == 201
    assert seen == [200, 201, 202, 210, 220, 221]
    assert len(ready.calls) == 1


def test_three_photos_of_eight_leaves_fit(client, ready, monkeypatch):  # noqa: F811
    seen = _judge(monkeypatch, {200: _view("healthy", 0.97)})
    response = _send(client, [200] * 24, ",".join("3" * 8))
    assert response.status_code == 200
    assert len(response.json()["results"]) == 8 and len(seen) == 24


@pytest.mark.parametrize("count,views", [
    (3, "4"), (3, "0,3"), (3, ""), (3, "2,2"), (3, "1,1"), (9, "1,1,1,1,1,1,1,1,1"), (3, "3,"), (3, "three"), (3, "٣"),
])
def test_a_grouping_that_does_not_fit_is_refused_for_free(client, ready, monkeypatch, count, views):  # noqa: F811
    monkeypatch.setattr(main.pipeline, "analyze", lambda image: pytest.fail("unexpected inference"))
    assert _send(client, [200] * count, views).status_code == 400
    assert not ready.calls and main._inference_inflight == 0


def test_the_same_photos_in_other_groups_are_another_batch(client, ready, monkeypatch):  # noqa: F811
    _judge(monkeypatch, {200: _view("healthy", 0.97)})
    pass_id = str(uuid4())
    assert _send(client, [200] * 3, "3", request_id=pass_id).status_code == 200
    assert _send(client, [200] * 3, "3", request_id=pass_id).status_code == 200
    assert _send(client, [200] * 3, "2,1", request_id=pass_id).status_code == 409
    assert len(ready.calls) == 1


def test_frontier_looks_at_the_side_that_shows_the_disease(client, ready, monkeypatch):  # noqa: F811
    _judge(monkeypatch, {
        200: _view("healthy", 0.97), 201: _view("healthy", 0.97), 202: _view(SPOT, 0.9), 210: _view(MILDEW, 0.7),
    })
    frontier, looked = FakePipeline(), []

    def analyze(image):
        looked.append(image.width)
        return _view(SPOT, 0.93, width=image.width)

    frontier.analyze = analyze
    monkeypatch.setattr(main, "pipeline_frontier", frontier)
    monkeypatch.setattr(main, "_family_available", lambda family: True)
    body = _send(client, [210, 200, 201, 202], "1,3").json()
    assert looked == [202, 210]
    leaf = body["results"][1]
    assert leaf["family"] == "frontier" and leaf["class_name"] == SPOT and not leaf["warnings"]
    assert leaf["views"] == {"judged": 3, "agree": None, "lead": 2}
    assert body["frontier"]["frames"][0]["gamma_class"] == "healthy"


def test_short_of_time_every_leaf_still_gets_its_first_photo(client, ready, monkeypatch):  # noqa: F811
    monkeypatch.setattr(live_confirm._Budget, "allows", lambda self, left: left == 0)
    seen = _judge(monkeypatch, {200: _view("healthy", 0.97), 201: _view("healthy", 0.97)})
    response = _send(client, [200, 201, 200, 201], "2,2")
    assert seen == [200, 200, 201]
    assert [leaf.get("views") for leaf in response.json()["results"]] == [None, {"judged": 2, "agree": 2, "lead": 0}]


def test_the_time_for_more_photos():
    import asyncio

    async def run():
        budget = live_confirm._Budget(75.0)
        now = budget._start
        budget._clock = lambda: now + 10.0
        for _ in range(10):
            budget.judged()
        # Ten photos took ten seconds, and 45 of the 75 are for them.
        return budget.allows(34), budget.allows(35)

    assert asyncio.run(run()) == (True, False)


def test_a_streamed_leaf_comes_once_with_all_its_photos(client, ready, monkeypatch):  # noqa: F811
    _judge(monkeypatch, {200: _view(SPOT, 0.9), 201: _view(SPOT, 0.9)})
    response = _send(client, [200, 201], "2", Accept=NDJSON)
    events = [json.loads(line) for line in response.text.splitlines()]
    assert events[0] == {"event": "accepted", "frames": 1}
    leaves = [event for event in events if event["event"] == "leaf"]
    assert len(leaves) == 1 and leaves[0]["result"]["views"]["judged"] == 2
