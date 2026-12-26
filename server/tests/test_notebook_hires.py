"""Execute §4's two stages with fake gradients, then exercise the real serving transform."""

import ast
import hashlib
import json
import math
import runpy
import subprocess
import sys
import time
from functools import cache
from types import SimpleNamespace
from unittest.mock import MagicMock, call

import numpy as np
import pytest
from PIL import Image

from classifier import DiseaseClassifier, _resolve_eval_resize_ratio, _resolve_img_size
from tests.test_notebook_snapshot import NBTOOL, REPO, _block

SPEC = dict(img_size=336, epochs=3, lr_scale=0.1, params="head+lora")


@cache
def section(number):
    return subprocess.check_output(
        [sys.executable, NBTOOL, "section", str(number)], cwd=REPO, text=True)


def config(cfg=None, **extra):
    ns = dict(IMG=224, BACKBONE_PATCH=14, TRAIN_MODE="gamma", BACKBONE_LOADER="torch_hub",
              USE_LORA=True, CROP_CONSISTENCY_WEIGHT=0, SUPCON_ON=False, math=math,
              S4_COMPILE_BLOCKS=False, FAMILY_CONFIG={}, time=time)
    ns.update(extra)
    exec(_block(section(1), "HIRES_FINETUNE = None", "DATA_WORKERS = "), ns)
    exec(_block(section(4), "def _validate_hires(", "def class_priors_from_imagefolder"), ns)
    assert ns["HIRES_FINETUNE"] is None
    if cfg is not None:
        ns["_validate_hires"](cfg)
        ns["HIRES_FINETUNE"] = cfg
    return ns


@pytest.mark.parametrize("changes", [
    {"img_size": 224}, {"img_size": 337}, {"img_size": 4200}, {"epochs": True}, {"epochs": 0},
    {"lr_scale": float("inf")}, {"lr_scale": float("nan")}, {"lr_scale": 0}, {"lr_scale": True},
    {"params": "all"}, {"extra": 1},
])
def test_bad_options(changes):
    with pytest.raises(ValueError, match="HIRES_FINETUNE"):
        config(SPEC | changes)


@pytest.mark.parametrize("extra", [
    {"TRAIN_MODE": "combined"}, {"BACKBONE_LOADER": "timm"}, {"USE_LORA": False},
    {"SUPCON_ON": True}, {"CROP_CONSISTENCY_WEIGHT": 0.1},
])
def test_incompatible_modes(extra):
    with pytest.raises(ValueError, match="HIRES_FINETUNE"):
        config(SPEC, **extra)


def test_hub_probe_checks_interpolation_and_position_addition():
    torch = MagicMock()
    torch.cat.side_effect = lambda xs, dim: np.concatenate(xs, axis=dim)
    torch.testing = SimpleNamespace(assert_close=np.testing.assert_array_equal)
    vit = MagicMock(cls_token=np.zeros((1, 1, 2)))
    vit.patch_embed.return_value = np.ones((1, 576, 2))
    vit.interpolate_pos_encoding.return_value = np.full((1, 577, 2), 3.)
    # Four registers after CLS. Patch tokens should still be the last 576.
    vit.prepare_tokens_with_masks.return_value = np.full((1, 581, 2), 4.)
    ns = dict(torch=torch, device="cpu", BACKBONE_PATCH=14, EMBED_DIM=2)
    exec(_block(section(4), "def _check_hires_grid(", "if HIRES_FINETUNE is not None:"), ns)
    ns["_check_hires_grid"](vit, 336)
    assert vit.interpolate_pos_encoding.call_args.args[1:] == (336, 336)
    vit.prepare_tokens_with_masks.return_value[:, -1] = 0.
    with pytest.raises(AssertionError):
        ns["_check_hires_grid"](vit, 336)
    vit.interpolate_pos_encoding.return_value = np.zeros((1, 257, 2))
    with pytest.raises(RuntimeError, match="position grid"):
        ns["_check_hires_grid"](vit, 336)


def run_stages(ns, scores=(), device="cpu"):
    """One fake batch per epoch. State IDs distinguish restoration from last weights."""
    events = []
    values = iter([.9, .8, .7, *scores])
    model, torch, tx = MagicMock(), MagicMock(), MagicMock()
    model.lora_active = True
    model.weight = 0
    tensor = MagicMock()
    tensor.detach.return_value.cpu.return_value.clone.side_effect = lambda: model.weight
    model.state_dict.return_value = {"id": tensor}

    def restore(state):
        model.weight = state["id"]
        events.append(("restore", model.weight))

    def step():
        model.weight += 1
        events.append(("step", ns["IMG"], model.weight, model.lora_active))

    def objective(_, x, y):
        expected = 32 if ns["TRAIN_MODE"] == "frontier" and ns["IMG"] == 336 else 128
        assert len(x) == len(y) == expected
        return MagicMock(), None

    def evaluate(model, tag, studio, phase="head"):
        assert tag.startswith(phase + " ep")
        events.append((tag, model.weight, studio))
        return {"indomain": {"disease_macro_f1": next(values)}}

    model.load_state_dict.side_effect = restore
    x = MagicMock()
    x.to.return_value = np.arange(128)
    batch = [(x, x)]
    loader = MagicMock(sampler=object(), generator=object())
    loader.__iter__.return_value = batch
    loaders = MagicMock(return_value=batch)
    ns.update(model=model, torch=torch, T=tx, train_ds=MagicMock(), train_dl=loader,
              objective_step=objective, _weakclass_fbeta=lambda *args: 0., step_eval=evaluate,
              SELECT_WEAKCLASS_PRECISION_WEIGHT=0, STUDIO_EVAL_EVERY=5,
              HEAD_PATIENCE=2, HEAD_EPOCHS=30, HEAD_LR=1e-3, LORA_LR=1e-4, _lora_params=[object()],
              _set_backbone_train_mode=MagicMock(), opt=MagicMock(), sched=MagicMock(),
              supcon_proj=None, device=device, log_run=events.append, TRAINING_OBJECTIVE={"v": 1},
              DataLoader=loaders, _loader_kwargs=lambda n, **kw: kw, _photometric_tx=[],
              _make_sched=MagicMock(), EVAL_RESIZE_RATIO=1.05, BATCH=128, LOADER_WORKERS=2,
              make_eval_loader=lambda root, img, class_to_idx: (root, (root, img, class_to_idx)),
              NORM=object(), TRAIN_CLASS_TO_IDX={"a": 0}, holdout_dl=1, val_studio_dl=1,
              VAL_INDOMAIN="id", VAL_PRIMARY="rw", TEMP_CAL="temp", HOLDOUT="ho", VAL_STUDIO="studio")
    ns["opt"].step.side_effect = step
    torch.optim.AdamW.return_value.step.side_effect = step
    torch.cuda.max_memory_allocated.return_value = 7 * 2**30
    torch.cuda.max_memory_reserved.return_value = 9 * 2**30
    ns["time"] = SimpleNamespace(perf_counter=MagicMock(side_effect=range(50)))
    exec(_block(section(4), "def _frontier_microbatch(", "Path('models').mkdir"), ns)
    if ns["HIRES_FINETUNE"] is not None:
        assert loaders.call_args.kwargs["sampler"] is loader.sampler
        assert loaders.call_args.kwargs["generator"] is loader.generator
    return json.dumps(events).encode()


def test_off_matches_parity_bytes():
    ns = config()
    trace = run_stages(ns)
    # SHA-256 of this same fixture's serialized event stream on 38aec423 + parity.patch.
    assert hashlib.sha256(trace).hexdigest() == "99ac3554bad992649117c5b5609cad45bfcaef1a9af323bce1bf3ac3ef0cef00"
    assert (ns["IMG"], ns["best_ep"], ns["best_f1"], ns["model"].weight) == (224, 1, .9, 1)
    ns["DataLoader"].assert_not_called()
    ns["torch"].optim.AdamW.assert_not_called()
    assert ns["TRAINING_OBJECTIVE"] == {"v": 1}
    assert ns["opt"].step.call_count == ns["sched"].step.call_count == 3


@pytest.mark.parametrize("mode", ["frontier", "gamma", "combined"])
def test_tracks_cuda_peaks_and_selection(mode):
    ns = config(IMG=336, TRAIN_MODE=mode, FAMILY_CONFIG={"distill": mode == "combined"})
    events = json.loads(run_stages(ns, device="cuda"))
    profiles = [e for e in events if isinstance(e, dict) and e["phase"] == mode + "_epoch"]
    assert profiles == [
        dict(phase=mode + "_epoch", tag=f"head ep{i}", img_size=336, batch=128,
             microbatch=32 if mode == "frontier" else 128, loader_wait_s=1,
             train_s=4, eval_s=1, peak_allocated_gib=7, peak_reserved_gib=9)
        for i in [1, 2, 3]
    ]
    ns["torch"].compile.assert_not_called()
    ns["train_ds"].open_cache.assert_called_once()
    assert ns["train_ds"].close_cache.call_count == int(mode != "combined")
    assert ns["torch"].cuda.reset_peak_memory_stats.call_count == 3
    assert (ns["best_ep"], ns["model"].weight) == (1, 1)


def test_head_only_keeps_new_grid_even_if_epoch_zero_wins():
    ns = config(SPEC | {"params": "head"})
    run_stages(ns, [.6, .6, .4])
    assert (ns["IMG"], ns["best_ep"], ns["best_f1"], ns["model"].weight) == (336, 0, .6, 1)
    assert ns["TRAINING_OBJECTIVE"]["hires_finetune"]["epochs_run"] == 2
    ns["model"].backbone.requires_grad_.assert_called_once_with(False)
    assert ns["model"].backbone.eval.call_count == 2 and ns["_set_backbone_train_mode"].call_count == 3
    assert len(ns["torch"].optim.AdamW.call_args.args[0]) == 1
    assert ns["USE_LORA"]  # §6 still merges the trained adapters.


@pytest.mark.parametrize(("spec", "base", "ft"), [
    ("frontier", 336, None), ("frontier_224", 224, None), ("hires_frontier_336", 224, SPEC),
])
def test_frontier_specs(spec, base, ft):
    src = section(1)
    for cell, old, new in runpy.run_path(str(REPO / f"server/tools/remote_runs/{spec}.py"))["EDITS"]:
        assert cell == 2 and src.count(old) == 1
        src = src.replace(old, new)
    assert "TRAIN_MODE = 'frontier'" in src and "SERVED_PASS_WORKERS = 0" in src
    assert "SERVE_VOTE = {'rule': 'area_weighted_mean', 'frame_weight': 1.0}" in src
    modes = ast.literal_eval(_block(src, "TRAIN_MODES = {", "\n}").split(" = ", 1)[1] + "\n}")
    assert modes["frontier"]["img_size"] == base
    ns = {"FAMILY_CONFIG": modes["frontier"]}
    exec(_block(src, "HIRES_FINETUNE = ", "def _read_text("), ns)
    assert ns["HIRES_FINETUNE"] == ft
    assert ns["SHM_GB_PER_WORKER"] == (0.32 if spec == "frontier_224" else 0.35)


def test_frontier_continuation_through_export_and_serving():
    size = 336
    ns = config(SPEC, TRAIN_MODE="frontier")
    events = json.loads(run_stages(ns, [.5, .6, .8, .7]))
    assert ["hires ep0", 1, False] in events
    assert (ns["best_ep"], ns["best_f1"], ns["model"].weight) == (2, .8, 3)
    assert ns["TRAINING_OBJECTIVE"]["hires_finetune"]["base_best_epoch"] == 1
    assert ns["_set_backbone_train_mode"].call_count == 6
    assert [g["lr"] for g in ns["torch"].optim.AdamW.call_args.args[0]] == [1e-4, 1e-5]
    ns["_make_sched"].assert_called_once_with(ns["opt"], 3, 1)
    ns["T"].RandomCrop.assert_called_once_with(size)
    ns["T"].Resize.assert_called_once_with(int(size * 1.05))
    assert ns["train_ds"].transform is ns["indoor_train_tx"]
    s6 = section(6)
    ns.update(CONFORMAL_CAL="conf", NORM_MEAN=[.485, .456, .406], NORM_STD=[.229, .224, .225],
              np=np, PILImage=Image)
    exec(_block(s6, "cal_dataset, cal_dl = make_eval_loader(", "_vote_fields = {}"), ns)
    for name, root in zip(("val_indomain", "val_realworld", "temp_cal", "holdout", "val_studio", "cal"),
                          ("id", "rw", "temp", "ho", "studio", "conf"), strict=True):
        assert ns[name + "_dl"] == (root, size, ns["TRAIN_CLASS_TO_IDX"])
    exec(_block(section(5), "dummy = torch.randn(1, 3, IMG", "torch.onnx.export("), ns)
    ns["torch"].randn.assert_called_once_with(1, 3, size, size)
    assert "quantize_dynamic(fp32_onnx, int8_onnx" in s6
    assert "_benchmark_onnx(eval_sess_path, IMG)" in s6
    assert "'path': _selected_classifier, 'img_size': IMG" in s6

    # Execute the classes.json training dictionary, then read it as the server does.
    ns.update(ARCHITECTURE="test", LA_TAU=.5, LABEL_SMOOTHING=.05,
              USE_WEIGHTED_SAMPLER=False, USE_SOURCE_WEIGHTED_SAMPLER=False)
    training = _block(s6[s6.index("classes_payload = {"):], "'training': {", "    'backbone': {")
    meta = eval("{" + training + "}", ns)
    server = DiseaseClassifier.__new__(DiseaseClassifier)
    server.img_size = _resolve_img_size(meta)
    server.eval_resize_ratio = _resolve_eval_resize_ratio(meta)
    server.norm_mean, server.norm_std = (np.array(ns[k], np.float32) for k in ("NORM_MEAN", "NORM_STD"))
    exec(_block(s6, "def _vote_chw(", "def _vote_weights("), ns)
    image = Image.fromarray(np.random.default_rng(42).integers(256, size=(361, 523, 3), dtype=np.uint8))
    served = server._to_chw(image)
    assert served.shape == (3, size, size)
    assert served.tobytes() == ns["_vote_chw"](image).tobytes()


@pytest.mark.parametrize(("mode", "img", "supcon", "crop", "expected"), [
    ("frontier", 336, False, 0, 32), ("frontier", 224, False, 0, None),
    ("frontier", 336, True, 0, None), ("frontier", 336, False, .25, None),
    ("gamma", 336, False, 0, None), ("combined", 336, False, 0, None),
    ("siglip2_frontier", 224, False, 0, None),
])
def test_microbatch_scope(mode, img, supcon, crop, expected):
    ns = config(TRAIN_MODE=mode, IMG=img, SUPCON_ON=supcon, CROP_CONSISTENCY_WEIGHT=crop)
    exec(_block(section(4), "def _frontier_microbatch(", "def _accumulate_ce("), ns)
    assert ns["_frontier_microbatch"]() == expected


@pytest.mark.parametrize("bad", [False, True])
def test_one_update_per_sampler_batch_or_skip_whole_nonfinite_batch(bad):
    ns = config(IMG=336, TRAIN_MODE="frontier")
    events = []
    torch, model, batch, opt, sched = (MagicMock() for _ in range(5))
    batch.to.return_value = np.arange(128)
    torch.isfinite.side_effect = np.isfinite
    torch.nn.utils.clip_grad_norm_.side_effect = lambda *a, **kw: events.append("clip")
    opt.step.side_effect = lambda: events.append("step")
    sched.step.side_effect = lambda: events.append("sched")

    def objective(_, x, y):
        assert np.array_equal(x, y)
        events.extend(x.tolist())
        loss, weighted = MagicMock(), MagicMock()
        loss.__mul__.return_value = weighted
        weighted.backward.side_effect = lambda: events.append("backward")
        weighted.detach.return_value = np.nan if bad and x[0] == 64 else .25
        return loss, None

    ns.update(torch=torch, model=model, _set_backbone_train_mode=MagicMock(), device="cpu",
              opt=opt, sched=sched, train_dl=[(batch, batch)], objective_step=objective, supcon_proj=None)
    exec(_block(section(4), "def _frontier_microbatch(", "def _fit_head("), ns)
    ns["_train_head_epoch"](0)
    assert batch.to.call_args_list == [call("cpu", non_blocking=True)] * 2
    expected = []
    for start in range(0, 128, 32):
        expected.extend(range(start, start + 32))
        expected.append("backward")
    assert events == expected + ([] if bad else ["clip", "step", "sched"])
    assert opt.zero_grad.call_count == (2 if bad else 1)


def test_microbatch_matches_full_attention_and_logit_adjustment_gradients():
    """Compare tiny CPU SDPA slices to a full explicit attention block, without dropout."""
    from contextlib import nullcontext

    torch = pytest.importorskip("torch")
    f = torch.nn.functional
    ns = dict(torch=torch, nn=torch.nn, F=f, LA_TAU=.5, LABEL_SMOOTHING=.05, amp_ctx=nullcontext)
    src = section(4)
    exec(_block(src, "class LogitAdjustmentLoss(", "# ── Domain-robust objective"), ns)
    exec(_block(src, "def objective_step(", "# Crop consistency arm."), ns)
    exec(_block(src, "def _accumulate_ce(", "def _train_head_epoch("), ns)
    ns["loss_fn"] = ns["LogitAdjustmentLoss"](torch.tensor([.1, .2, .7]))
    gen = torch.Generator().manual_seed(7)
    x = torch.randn(7, 5, 8, generator=gen)
    y = torch.arange(len(x)) % 3
    qkv = torch.randn(8, 24, generator=gen, requires_grad=True)
    head = torch.randn(8, 3, generator=gen, requires_grad=True)

    def block(z, fused=True):
        q, k, v = (z @ qkv).view(len(z), 5, 3, 2, 4).permute(2, 0, 3, 1, 4).unbind()
        if fused:
            a = f.scaled_dot_product_attention(q, k, v)
        else:
            a = ((q * .5) @ k.transpose(-2, -1)).softmax(-1) @ v
        return a[:, :, 0].reshape(len(z), 8) @ head

    full = ns["loss_fn"](block(x, False), y)
    grads = torch.autograd.grad(full, (qkv, head))
    actual = ns["_accumulate_ce"](block, x, y, 3)  # includes a short last slice
    torch.testing.assert_close(actual, full)
    for param, expected in zip((qkv, head), grads, strict=True):
        torch.testing.assert_close(param.grad, expected, atol=1e-5, rtol=1e-4)
