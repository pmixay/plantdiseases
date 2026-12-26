"""Execute §4 crop consistency and spec composition without importing training dependencies."""

import random
import runpy
import subprocess
import sys
from contextlib import nullcontext
from functools import lru_cache
from pathlib import Path

import numpy as np
import pytest

from tools import remote_train

ROOT = Path(__file__).resolve().parents[2]
SPECS = ROOT / "server/tools/remote_runs"


@lru_cache
def section(number):
    return subprocess.check_output(
        [sys.executable, ".claude/skills/houseplant-disease-ml/scripts/nbtool.py", "section", str(number)],
        cwd=ROOT, text=True)


def test_crop_spec_composes_with_snapshot_in_either_order():
    cells = [{} for _ in range(11)]
    for i, n in [(2, 1), (10, 4)]:
        cells[i] = {"cell_type": "code", "source": section(n).splitlines(keepends=True)}
    specs = [runpy.run_path(str(SPECS / name))["EDITS"] for name in ("crop_aug.py", "corpus_read.py")]
    applied = remote_train.apply_edits({"cells": cells}, specs[0] + specs[1])
    assert applied == remote_train.apply_edits({"cells": cells}, specs[1] + specs[0])
    config = "".join(applied["cells"][2]["source"])
    assert "TRAIN_MODE = 'gamma'" in config and "CORPUS_SNAPSHOT_MODE = 'read'" in config
    assert "CROP_CONSISTENCY_WEIGHT = 0.25\n" in applied["cells"][10]["source"]


def arm(weight=...):
    src = section(4)
    code = src[src.index("# Crop consistency arm."):src.index("# End crop consistency arm.")]
    if weight is not ...:
        code = code.replace("CROP_CONSISTENCY_WEIGHT = 0.0", f"CROP_CONSISTENCY_WEIGHT = {weight!r}")
    ns = {"TRAINING_OBJECTIVE": {"version": "original"}, "SUPCON_ON": False}
    exec(code, ns)
    return ns


@pytest.mark.parametrize("bad", [-.1, 1.01, True, None, "1"])
def test_invalid_weight(bad):
    with pytest.raises(ValueError, match="CROP_CONSISTENCY_WEIGHT"):
        arm(bad)


def test_default_step_unmodified():
    assert_default_step()


def assert_default_step():
    import textwrap

    initial = random.getstate()
    ns = arm()
    assert ns["CROP_CONSISTENCY_WEIGHT"] == 0
    assert ns["TRAINING_OBJECTIVE"] == {"version": "original"}
    calls = []
    ns.update(model=1, x=2, y=3, supcon_proj=None, microbatch=None,
              objective_step=lambda *args: (calls.append(args) or 42, None))
    s = section(4).split("def backward(batch, x, y):", 1)[1]
    exec(textwrap.dedent(s[s.index("        if microbatch:"):
                           s.index("        if not torch.isfinite(loss)")]), ns)
    assert calls == [(1, 2, 3)] and ns["loss"] == 42
    assert random.getstate() == initial


def test_window_and_agreement_filter():
    ns = arm(.25)
    assert ns["TRAINING_OBJECTIVE"]["crop_consistency_weight"] == .25
    rng = random.Random(37)
    for _ in range(100):
        i, j, side = ns["_crop_window"](224, rng)
        assert 134 <= side <= 190
        assert min(i, j) >= 0 and max(i, j) + side <= 224
    # Valid, wrong leaf, weak teacher, crop more certain, rejected, wrong parent.
    frame = np.array([[.9, .1], [.9, .1], [.7, .3], [.8, .2], [.1, .9], [.2, .8]])
    crop = np.array([[.7, .3], [.1, .9], [.6, .4], [.9, .1], [.2, .8], [.7, .3]])

    class Probs(np.ndarray):
        amax = np.ndarray.max

    keep = ns["_crop_agreement"](frame.view(Probs), crop.view(Probs), np.array([0, 0, 0, 0, 1, 0]), 1)
    assert keep.tolist() == [True, False, False, False, False, False]


def test_soft_loss_detaches_teacher_and_skips_disagreement():
    torch = pytest.importorskip("torch")
    ns = arm(.25)
    ns.update(torch=torch, F=torch.nn.functional, amp_ctx=nullcontext, random=random.Random(12),
              TRAIN_CLASS_TO_IDX={"not_a_plant": 2}, loss_fn=lambda z, y: z.sum() * 0)
    logits = torch.tensor([[3., 0., 0.]] * 8 + [[1., 0., 0.], [0., 2., 0.]], requires_grad=True)

    def model(x):
        assert tuple(x.shape) == (10, 3, 32, 32)
        return logits

    loss, kept, tried = ns["crop_consistency_step"](
        model, torch.ones((8, 3, 32, 32)), torch.zeros(8, dtype=torch.long))
    assert int(kept) == 1 and tried == 2 and loss.item() > 0
    loss.backward()
    assert logits.grad[:8].abs().sum() == logits.grad[9].abs().sum() == 0
    assert logits.grad[8, 0] < 0
