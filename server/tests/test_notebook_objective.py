"""§4's domain-robust objective knob, executed from the notebook's own source.

``CROSS_SOURCE_SUPCON_WEIGHT`` (ROADMAP P3) adds a supervised-contrastive term
whose positives cross acquisition domains. It is an ablation arm, so the one
property that must never break silently is the default: at ``0.0`` the training
step is exactly the pre-knob one (same forward, same loss value, same RNG draws),
the loader is the plain ``train_ds`` and the optimiser has no extra group.

The block is LIFTED out of the notebook and executed, the way
``test_notebook_holdout.py`` does it. Tests that need torch skip cleanly where it
is absent (the dev venv has none); they run wherever torch is installed.
"""
from __future__ import annotations

import json
import math
from collections import Counter
from contextlib import nullcontext
from pathlib import Path

import pytest

NB_PATH = Path(__file__).resolve().parents[1] / "train_notebook.ipynb"
START = "# ── Domain-robust objective: cross-source supervised contrast"
END = "# ── end domain-robust objective ──"


def _section(number: int) -> str:
    nb = json.loads(NB_PATH.read_text(encoding="utf-8"))
    cells = ["".join(c.get("source", [])) for c in nb["cells"] if c["cell_type"] == "code"]
    matches = [c for c in cells if c.startswith(f"# §{number} ")]
    assert matches, f"no code cell opens with '# §{number} '"
    return matches[0]


def _block(weight: float | None = None) -> str:
    src = _section(4)
    block = src[src.index(START):src.index(END)]
    if weight is not None:
        # The same one-line edit a run spec makes.
        old = "CROSS_SOURCE_SUPCON_WEIGHT = 0.0\n"
        assert block.count(old) == 1
        literal = (f"float('{weight}')" if isinstance(weight, float) and not math.isfinite(weight)
                   else repr(weight))
        block = block.replace(old, f"CROSS_SOURCE_SUPCON_WEIGHT = {literal}\n")
    return block


def _exec(weight=None, *, use_lora=True, torch_mod=None, extra=None) -> dict:
    logged: list[dict] = []
    ns = {
        "math": math, "Counter": Counter, "Path": Path,
        "USE_LORA": use_lora, "LA_TAU": 0.5, "LABEL_SMOOTHING": 0.05,
        "log_run": logged.append, "print": lambda *a, **k: None,
        "read_sidecar": lambda p: None,
    }
    if torch_mod is not None:
        ns.update({"torch": torch_mod, "nn": torch_mod.nn,
                   "F": torch_mod.nn.functional, "amp_ctx": nullcontext})
    else:
        # The config part needs no torch; the class statement does need a base.
        class _Stub:
            class utils:
                class data:
                    Dataset = object
        ns["torch"] = _Stub
    ns.update(extra or {})
    exec(compile(_block(weight), "<§4 objective block>", "exec"), ns)
    ns["_logged"] = logged
    return ns


# ── no torch needed ──────────────────────────────────────────────────────────

def test_default_is_off_and_sealed_as_the_default_objective():
    ns = _exec()
    assert ns["CROSS_SOURCE_SUPCON_WEIGHT"] == 0.0 and ns["SUPCON_ON"] is False
    rec = ns["TRAINING_OBJECTIVE"]
    assert rec["version"] == "logit_adjusted_ce_v1"
    assert rec["cross_source_supcon_weight"] == 0.0
    assert rec["domain_of_source"] is None
    assert ns["_logged"] == [{"phase": "training_objective", **rec}]


def test_an_arm_is_sealed_under_its_own_version_with_its_strength():
    ns = _exec(0.2)
    rec = ns["TRAINING_OBJECTIVE"]
    assert ns["SUPCON_ON"] is True
    assert rec["version"] == "logit_adjusted_ce+cross_source_supcon_v1"
    assert rec["cross_source_supcon_weight"] == 0.2
    assert rec["cross_source_supcon_temperature"] == 0.1
    assert rec["domain_of_source"]["doctorp_pepper"] == "doctorp_app"


@pytest.mark.parametrize("bad", [-0.1, float("nan"), float("inf"), True, "0.1"])
def test_weight_is_validated(bad):
    with pytest.raises(ValueError, match="CROSS_SOURCE_SUPCON_WEIGHT"):
        _exec(bad)


def test_an_arm_without_lora_is_refused():
    _exec(0.0, use_lora=False)  # off never needs LoRA
    with pytest.raises(ValueError, match="needs USE_LORA"):
        _exec(0.2, use_lora=False)


def test_off_path_wiring_is_the_default_recipe():
    """The loop-level wiring the block cannot exercise alone: off loads
    train_ds itself, adds no optimiser group and no projection, and the step
    is ``objective_step`` with no projection."""
    s4 = _section(4)
    assert "_train_loader_ds = IndexedDataset(train_ds) if SUPCON_ON else train_ds" in s4
    assert s4.count("DataLoader(_train_loader_ds,") == 3
    assert "DataLoader(train_ds," not in s4
    opt_block = s4[s4.index("supcon_proj = None\nif SUPCON_ON:"):s4.index("sched = _make_sched(")]
    assert "opt.add_param_group(" in opt_block
    assert "if supcon_proj is None:\n            loss, _ = objective_step(model, x, y)" in s4
    # The sampler and the LA prior never see the knob.
    assert "sampler = make_source_weighted_sampler(train_ds, SOURCE_WEIGHTS)" in s4
    assert "priors = class_priors_from_source_weights(train_ds, PRIOR_SOURCE_WEIGHTS)" in s4


def test_objective_reaches_every_evidence_record():
    s6 = _section(6)
    manifest = s6[s6.index("_run_manifest_payload = {"):s6.index("Path('models/run_manifest.json')")]
    assert "'training_objective': TRAINING_OBJECTIVE," in manifest
    card = s6[s6.index("model_card = {"):s6.index("_run_manifest_payload = {")]
    assert "'training_objective': TRAINING_OBJECTIVE," in card
    persist = s6.index("final_metrics['training_objective'] = TRAINING_OBJECTIVE")
    assert persist < s6.index("Path('models/training_metrics.json').write_text")


# ── torch: the maths and the off-path identity ───────────────────────────────

@pytest.fixture
def torch():
    return pytest.importorskip("torch")


class _Model:
    """backbone -> head with dropout in both, so a step consumes RNG draws."""

    def __init__(self, torch, d=8, k=3):
        torch.manual_seed(1)
        nn = torch.nn
        self.backbone = nn.Sequential(nn.Linear(5, d), nn.Dropout(0.3))
        self.head = nn.Sequential(nn.Linear(d, d), nn.GELU(), nn.Dropout(0.3), nn.Linear(d, k))

    def __call__(self, x):
        return self.head(self.backbone(x))

    def parameters(self):
        return [*self.backbone.parameters(), *self.head.parameters()]


def _loss_fn(torch):
    prior = torch.log(torch.tensor([0.5, 0.3, 0.2]))
    return lambda logits, y: torch.nn.functional.cross_entropy(
        logits + 0.5 * prior, y, label_smoothing=0.05)


def _batch(torch, n=12):
    g = torch.Generator().manual_seed(7)
    x = torch.randn(n, 5, generator=g)
    y = torch.tensor([0, 1, 2] * (n // 3))
    dom = torch.tensor([0, 0, 1, 1, 2, 2] * (n // 6))
    return x, y, dom


def test_off_step_is_exactly_the_pre_knob_step(torch):
    """Same loss value, same gradients, same RNG state afterwards."""
    model = _Model(torch)
    loss_fn = _loss_fn(torch)
    ns = _exec(torch_mod=torch, extra={"loss_fn": loss_fn})
    x, y, _ = _batch(torch)

    torch.manual_seed(123)
    ref = loss_fn(model(x), y)                       # the pre-knob loop body
    ref_grads = torch.autograd.grad(ref, model.parameters())
    ref_rng = torch.get_rng_state()

    torch.manual_seed(123)
    got, extra = ns["objective_step"](model, x, y)
    got_grads = torch.autograd.grad(got, model.parameters())
    assert extra is None
    assert torch.equal(got, ref)
    assert all(torch.equal(a, b) for a, b in zip(got_grads, ref_grads, strict=True))
    assert torch.equal(torch.get_rng_state(), ref_rng)


def test_on_step_adds_the_weighted_term_to_the_same_logits(torch):
    model = _Model(torch)
    loss_fn = _loss_fn(torch)
    ns = _exec(0.5, torch_mod=torch, extra={"loss_fn": loss_fn})
    x, y, dom = _batch(torch)

    before = torch.get_rng_state()
    proj = ns["make_supcon_projection"](8, 4, seed=0)
    assert torch.equal(torch.get_rng_state(), before), "building the projection drew RNG"

    torch.manual_seed(123)
    ce = loss_fn(model(x), y)
    rng_after_forward = torch.get_rng_state()
    torch.manual_seed(123)
    total, (sc, n_anchors) = ns["objective_step"](model, x, y, domain=dom, proj=proj)
    assert torch.equal(torch.get_rng_state(), rng_after_forward)
    assert int(n_anchors) == len(y)
    assert torch.allclose(total, ce + 0.5 * sc)
    assert float(sc) > 0


def _naive_supcon(z, y, d, t):
    import math as m
    n = len(y)
    losses = []
    for i in range(n):
        pos = [j for j in range(n) if y[j] == y[i] and d[j] != d[i]]
        if not pos:
            continue
        den = [j for j in range(n) if j != i and not (y[j] == y[i] and d[j] == d[i])]
        s = {j: sum(a * b for a, b in zip(z[i], z[j], strict=True)) / t for j in den}
        lse = m.log(sum(m.exp(v) for v in s.values()))
        losses.append(-sum(s[j] - lse for j in pos) / len(pos))
    return (sum(losses) / len(losses) if losses else 0.0), len(losses)


def test_supcon_matches_a_hand_written_reference(torch):
    """Positives cross domains; same-class same-domain pairs are in neither the
    numerator nor the denominator; anchors without a positive drop out."""
    ns = _exec(0.5, torch_mod=torch)
    g = torch.Generator().manual_seed(3)
    z = torch.nn.functional.normalize(torch.randn(9, 4, generator=g, dtype=torch.float64), dim=1)
    y = torch.tensor([0, 0, 0, 1, 1, 2, 2, 2, 1])
    d = torch.tensor([0, 1, 0, 0, 0, 1, 1, 2, 0])   # class 1 lives in one domain only
    got, n = ns["cross_source_supcon_loss"](z, y, d, 0.1)
    want, n_want = _naive_supcon(z.tolist(), y.tolist(), d.tolist(), 0.1)
    assert int(n) == n_want == 6      # the three class-1 rows have no cross-domain positive
    assert math.isclose(float(got), want, rel_tol=1e-9)


def test_batch_without_cross_domain_positives_is_an_exact_zero(torch):
    ns = _exec(0.5, torch_mod=torch)
    z = torch.nn.functional.normalize(torch.randn(5, 3), dim=1).requires_grad_()
    y = torch.tensor([0, 0, 1, 1, 1])
    d = torch.zeros(5, dtype=torch.long)       # one domain only
    loss, n = ns["cross_source_supcon_loss"](z, y, d, 0.1)
    assert int(n) == 0 and loss.detach().item() == 0.0
    (grad,) = torch.autograd.grad(loss, z)
    assert torch.equal(grad, torch.zeros_like(z))
    # A lone row (every other entry masked) is finite too.
    loss1, _ = ns["cross_source_supcon_loss"](z[:1], y[:1], d[:1], 0.1)
    assert loss1.detach().item() == 0.0


def test_domains_merge_siblings_and_keep_unknown_sources_apart(torch, tmp_path):
    sidecars = {"a": "supplement", "b": "supplement_boundary", "c": "doctorp_pepper",
                "d": "brand_new_source", "e": None}

    class _Ds:
        samples = [(str(tmp_path / k), 0) for k in sidecars]

    ns = _exec(0.5, torch_mod=torch, extra={
        "read_sidecar": lambda p: ({"source": sidecars[p.name]} if sidecars[p.name] else None)})
    ids, rows = ns["source_domain_ids"](_Ds, ns["CROSS_SOURCE_DOMAIN_OF"])
    assert rows == {"brand_new_source": 1, "doctorp_app": 1, "supplement": 2, "unknown": 1}
    assert ids[0] == ids[1] and len(set(ids.tolist())) == 4


def test_indexed_dataset_returns_the_base_row_and_its_index(torch):
    ns = _exec(0.5, torch_mod=torch)

    class _Base:
        def __len__(self):
            return 3

        def __getitem__(self, i):
            return f"x{i}", i % 2

    ds = ns["IndexedDataset"](_Base())
    assert len(ds) == 3 and ds[2] == ("x2", 0, 2)
