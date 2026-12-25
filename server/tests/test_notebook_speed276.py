"""Small deterministic probes of the actual KD dataset and export options."""
import ast
import multiprocessing
import os
import random
import re
import subprocess
import sys
from pathlib import Path
from textwrap import dedent
from types import SimpleNamespace
from unittest.mock import MagicMock, Mock

import numpy as np
import pytest
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture(scope="module")
def cells(tmp_path_factory):
    out = tmp_path_factory.mktemp("speed")
    tool = ROOT / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"
    subprocess.run([sys.executable, tool, "dump", out], cwd=ROOT, check=True)
    return [(out / n).read_text() for n in ("cell02_s1.py", "cell12_s5.py", "cell14_s6.py", "cell10_s4.py")]


class Resize:
    def __init__(self):
        self.calls = 0

    def __call__(self, im):
        self.calls += 1
        return im.resize((im.width, 8))


class Compose:
    def __init__(self, transforms):
        self.transforms = transforms

    def __call__(self, image):
        for op in self.transforms:
            image = op(image)
        return image


class Folder:
    @staticmethod
    def loader(path):
        with Image.open(path) as im:
            return im.convert("RGB")

    def __len__(self):
        return len(self.samples)

    def __getitem__(self, i):
        path, y = self.samples[i]
        return self.transform(self.loader(path)), y


@pytest.fixture
def photos(cells, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    setup, kd, _, head = cells
    rows, logs = [], []
    for i, (mode, width) in enumerate([("RGB", 11), ("L", 10), ("RGBA", 9), ("RGB", 29)]):
        path = tmp_path / (f"{i}.png" if i else "0.jpg")
        pixels = np.arange(10 * width * 3, dtype=np.uint8).reshape(10, width, 3)
        Image.fromarray(pixels).convert(mode).save(path)
        rows.append((path, i + 3))

    rng = random.Random(12)

    def crop(im):
        left = rng.randrange(im.width - 7)
        return im.crop((left, 0, left + 8, 8))

    aug = Compose([Resize(), crop])
    ops = SimpleNamespace(resize=lambda im, size: im.resize((size, size)), center_crop=lambda im, _: im)
    ns = dict(S4_COMPILE_BLOCKS=True, _PILImage=Image, PILImage=Image, ImageFolder=Folder,
              _mp=multiprocessing, MP_CONTEXT="fork",
              IMG=8, EVAL_RESIZE_RATIO=1., STUDENT_IMG=4, log_run=logs.append, os=os,
              shutil=SimpleNamespace(disk_usage=lambda path: SimpleNamespace(free=2**34)),
              torch=SimpleNamespace(utils=SimpleNamespace(data=SimpleNamespace(Dataset=object))),
              _geo_aug=aug, indoor_train_pil_tx=aug, rng=rng, logs=logs,
              T=SimpleNamespace(Compose=Compose, functional=ops, Resize=Resize),
              _to_norm=Mock(side_effect=lambda im, size: im.resize((size, size)).tobytes()))
    exec(setup[setup.index("TRAIN_RGB_CACHE ="):setup.index("HIRES_FINETUNE =")], ns)
    exec(head[head.index("TRAINING_EXECUTION ="):head.index("# ── Datasets / loaders")], ns)
    exec(dedent(kd[kd.index("        class _KDPairDataset"):kd.index("        _kd_src =")]), ns)
    data = ns["train_ds"] = ns["_TrainPhotos"]()
    data.samples, data.transform = rows, Compose([aug, Image.Image.tobytes])
    yield ns
    data.close_cache()


def test_both_loaders_identical_across_replacement_draws(photos):
    data = photos["train_ds"]
    rng = photos["rng"]
    resize = photos["_geo_aug"].transforms[0]

    def collect():
        rng.seed(12)
        kd = photos["_KDPairDataset"](data.samples)
        assert kd.cache is data.cache
        return [[ds[i] for i in [3, 0, 1, 2, 0, 3]] for ds in [data, kd] * 2], rng.getstate()

    photos["TRAIN_RGB_CACHE"] = False
    data.open_cache()
    live = collect()
    assert resize.calls == 24 and data.cache is None
    photos["TRAIN_RGB_CACHE"] = True
    data.open_cache()
    file = data.cache.file
    assert os.fstat(file.fileno()).st_size == os.fstat(file.fileno()).st_nlink == 0
    assert collect() == live and resize.calls == 28
    assert all(a != b for a, b in zip(live[0][1][1][:2], live[0][1][4][:2], strict=True))
    assert os.fstat(file.fileno()).st_size == 3 * 8 * (11 + 10 + 9 + 29)
    with os.fdopen(os.dup(file.fileno()), "rb") as inherited:
        data.close_cache()
        assert file.closed and os.fstat(inherited.fileno()).st_size == 0


@pytest.mark.parametrize("failure", ["disk", "fork", "write", "read", "order"])
def test_disk_fallback_is_live_and_visible(photos, failure, monkeypatch, capsys):
    data, rng = photos["train_ds"], photos["rng"]
    if failure == "disk":
        photos["shutil"].disk_usage = lambda path: SimpleNamespace(free=100)
    elif failure == "fork":
        photos["MP_CONTEXT"] = None
    data.open_cache()
    if failure in ("disk", "fork"):
        assert data.cache is None
    elif failure == "write":
        monkeypatch.setattr(data.cache.file, "write", lambda raw: 1)
    elif failure == "read":
        data[0]
        data.cache.file.truncate(1)
    else:
        assert photos["_KDPairDataset"](data.samples[::-1]).cache is None
    rng.seed(15)
    actual = data[0]
    rng.seed(15)
    assert actual == Folder.__getitem__(data, 0)
    if failure == "write":
        assert not data.cache.index[1]
    row = photos["logs"][-1]
    assert "fallback" in row["phase"] and row["reason"] in capsys.readouterr().out


def test_validation_never_normalises_a_teacher(photos):
    data = photos["_KDPairDataset"](photos["train_ds"].samples, train=False)
    norm = photos["_to_norm"]
    assert data[0] == data[0] and norm.call_count == 2
    assert [call.args[1] for call in norm.call_args_list] == [4, 4]


@pytest.mark.skipif("fork" not in multiprocessing.get_all_start_methods(), reason="needs fork")
def test_simultaneous_worker_misses_publish_once(photos):
    data = photos["train_ds"]
    data.open_cache()
    ctx = multiprocessing.get_context("fork")
    barrier = ctx.Barrier(2)
    image = data.resize(data.loader(data.samples[3][0]))

    def miss():
        barrier.wait(timeout=5)
        return image

    def worker():
        assert data.cache.get(3, miss).tobytes() == image.tobytes()
        assert data.cache.get(3, None).tobytes() == image.tobytes()

    workers = [ctx.Process(target=worker) for _ in range(2)]
    for proc in workers:
        proc.start()
    for proc in workers:
        proc.join(timeout=10)
        assert proc.exitcode == 0
    assert os.fstat(data.cache.file.fileno()).st_size == len(image.tobytes())
    assert data.cache.get(3, None).tobytes() == image.tobytes()


def test_loss_logging_still_sums_in_order(cells):
    src = cells[1]
    values = np.array([1e10, .1, -1e10, .3], dtype=np.float32)
    ns = dict(_kd_losses=values, torch=SimpleNamespace(stack=lambda x: SimpleNamespace(cpu=lambda: x)))
    exec(dedent(src[src.index("            run = 0.0"):src.index("            _kd_train_s =")]), ns)
    expected = 0.
    for x in values:
        expected += x.item()
    assert ns["run"] == expected
    assert src.index("loss.backward()") < src.index("_kd_losses.append(loss.detach())")
    assert "with amp_ctx():\n                    with torch.no_grad():\n                        t_feats" in src


@pytest.mark.parametrize("skip", [False, True])
def test_converter_preserves_float32_gate(cells, tmp_path, skip):
    setup, kd, _, _ = cells
    (tmp_path / "bin").mkdir()
    (tmp_path / "bin/python").touch()
    proc = Mock(return_value=SimpleNamespace(returncode=0))
    ns = dict(Path=Path, os=SimpleNamespace(environ={}, pathsep=":"), AQUA_EXPORT_ENV=tmp_path,
              subprocess=SimpleNamespace(run=proc))
    exec(setup[setup.index("AQUA_SKIP_DYNAMIC_RANGE ="):setup.index("def aqua_verify_tflite")], ns)
    assert ns["AQUA_SKIP_DYNAMIC_RANGE"] is False
    ns["AQUA_SKIP_DYNAMIC_RANGE"] = skip
    (tmp_path / "int8.tflite").touch()
    with pytest.raises(RuntimeError, match="exactly one"):
        ns["aqua_onnx_to_tflite"]("graph", tmp_path)
    chosen = tmp_path / "student_float32.tflite"
    chosen.touch()
    assert ns["aqua_onnx_to_tflite"]("graph", tmp_path) == chosen
    code = proc.call_args.args[0][2]
    compile(code, "<converter>", "exec")
    assert f"output_dynamic_range_quantized_tflite={not skip}," in code
    assert "aqua_verify_tflite(aqua_onnx_to_tflite(" in setup
    assert kd.index("aqua_verify_tflite(") < kd.index("AQUA_EXPORT_SUCCEEDED = True")


def test_only_candidate_sessions_bound_their_pools(cells):
    src = cells[2]
    runtime = Mock()
    ns = dict(ort=runtime)
    exec(src[src.index("def _ort_session"):src.index("def _ort_logits")], ns)
    ns["_ort_session"]("default")
    opts = runtime.SessionOptions.return_value
    opts.add_session_config_entry.assert_not_called()
    assert "intra_op_num_threads" not in vars(opts)
    ns["_ort_session"]("bounded", threads=8)
    assert opts.intra_op_num_threads == 8 and opts.inter_op_num_threads == 1
    opts.add_session_config_entry.assert_called_once_with("session.intra_op.allow_spinning", "0")
    assert runtime.InferenceSession.call_args.kwargs["providers"] == ["CPUExecutionProvider"]


def test_failed_retry_cannot_reuse_aqua_success(cells):
    kd = cells[1]
    start = kd.index("if FAMILY_CONFIG.get('distill'):")
    ns = dict(FAMILY_CONFIG={"distill": True}, AQUA_EXPORT_SUCCEEDED=True)
    exec(kd[start:kd.index("    try:", start)] + "    pass\n", ns)
    assert ns["AQUA_EXPORT_SUCCEEDED"] is False


def test_validation_replay_preserves_seed_tail_and_macro_f1(cells):
    from contextlib import nullcontext

    class Tensor(np.ndarray):
        def clone(self):
            return self.copy()

        def to(self, *args, **kwargs):
            return self

        cpu = numpy = to

    rng, workers, seen = random.Random(7), [], []

    class Loader:
        def __init__(self, rows, batch_size, shuffle, num_workers):
            assert not shuffle and (batch_size, num_workers) in [(2, 4), (None, 0)]
            self.rows, self.n = rows, num_workers

        def __iter__(self):
            workers.append(self.n)
            rng.random()  # iterator base seed
            return iter(self.rows)

    def student(x):
        seen.append(x.tobytes())
        return x

    def score(y, p, average, zero_division):
        assert (average, zero_division) == ("macro", 0)
        return np.mean([2 * ((p == c) & (y == c)).sum() / ((p == c).sum() + (y == c).sum()) for c in [0, 1]])

    kd = cells[1]
    student.eval = Mock()
    torch = SimpleNamespace(no_grad=lambda: lambda fn: fn, cat=lambda xs: np.concatenate(xs).view(Tensor))
    ns = dict(torch=torch, student=student, amp_ctx=nullcontext, device="cpu", DataLoader=Loader,
              f1_score=score, _fallback=Mock())
    exec(dedent(kd[kd.index("        def _validation_batches"):kd.index("        best_student_f1,")]), ns)
    x = np.eye(2)[[0, 1, 0]].view(Tensor)
    y = np.array([0, 1, 1]).view(Tensor)
    loader = Loader([(x[:2], y[:2]), (x[2:], y[2:])], 2, False, 4)

    def run(cache):
        rng.seed(7)
        seen.clear()
        workers.clear()
        scores = [ns["_student_macro_f1"](ns["_validation_batches"](loader, cache)) for _ in range(3)]
        return scores, seen.copy(), rng.getstate()

    live = run(None)
    assert workers == [4, 4, 4] and live[0] == [2 / 3] * 3
    cache = []
    assert run(cache) == live and workers == [4, 0, 0]
    assert [len(batch[0]) for batch in cache] == [2, 1]
    assert not np.shares_memory(cache[0][0], x)
    with pytest.MonkeyPatch.context() as patch:
        patch.setattr(Tensor, "clone", Mock(side_effect=MemoryError))
        assert run([]) == live and workers == [4, 4, 4]
        assert ns["_fallback"].call_count == 3


class Block:
    weight = 1

    def forward(self, x):
        return x + self.weight


class Backbone:
    def __init__(self):
        self.blocks = [Block(), Block()]

    def __call__(self, x):
        for block in self.blocks:
            x = block.forward(x)
        return x

    def state_dict(self):
        return {f"blocks.{i}.weight": b.weight for i, b in enumerate(self.blocks) if type(b) is Block}

    def merge_and_unload(self):
        self.blocks[0].weight += 5
        return self


@pytest.fixture
def execution(cells):
    head = cells[3]
    logs = []
    torch = Mock()
    torch.compile.side_effect = lambda fn, options: lambda x: fn(x) + 10
    ns = dict(torch=torch, random=random.Random(18), opt=Mock(), logs=logs, log_run=logs.append)
    exec(head[head.index("def _fallback("):head.index("class _TrainRGB")], ns)
    exec(head[head.index("class _CompiledBlocks"):head.index("def _fit_head(")], ns)
    return ns


@pytest.mark.parametrize("failure", [None, "setup", "backward"])
def test_compiled_frontier_retries_before_step_and_restores_keys(execution, failure):
    import time

    ns = execution
    torch, opt, vit = ns["torch"], ns["opt"], Backbone()
    wrapped = SimpleNamespace(get_base_model=lambda: vit)
    model = Mock(backbone=wrapped, lora_active=True)
    model.parameters.return_value = []
    torch.isfinite.side_effect = np.isfinite
    if failure == "setup":
        torch.compile.side_effect = RuntimeError("setup")
    before = vit.state_dict()
    grads, draws, updates = [], [], []
    opt.zero_grad.side_effect = lambda **kw: grads.clear()
    opt.step.side_effect = lambda: updates.append(grads.copy())

    def objective(model, x, y):
        assert len(x) == len(y) == 32 and vit.state_dict() == before
        draws.append(ns["random"].random())
        value = vit(0)
        loss, scaled = MagicMock(), Mock()
        loss.__mul__.return_value = scaled
        scaled.detach.return_value = .25

        def backward():
            grads.append(value)
            if value == 22 and failure == "backward" and len(grads) == 2:
                raise RuntimeError("backward")

        scaled.backward.side_effect = backward
        return loss, None

    tensor = Mock()
    tensor.to.return_value = np.arange(128)
    ns.update(model=model, time=time, device="cuda", _set_backbone_train_mode=Mock(),
              TRAIN_MODE="frontier", IMG=336, SUPCON_ON=False, CROP_CONSISTENCY_WEIGHT=0,
              train_dl=[(tensor, tensor)] * 2, objective_step=objective, supcon_proj=None, sched=Mock())
    compiled = ns["_CompiledBlocks"](wrapped, "s4")
    ns["_train_head_epoch"](0, compiled)
    assert updates == [[2 if failure else 22] * 4] * 2 and ns["sched"].step.call_count == 2
    assert vit(0) == 2 and vit.state_dict() == before and all("forward" not in vars(b) for b in vit.blocks)
    assert torch.compile.call_count == (1 if failure == "setup" else 2)
    assert all(c.kwargs == {"options": {"fallback_random": True}} for c in torch.compile.call_args_list)
    if failure:
        assert len(ns["logs"]) == 1 and failure in ns["logs"][0]["reason"]
        torch.set_rng_state.assert_called_once_with(torch.get_rng_state.return_value)
        torch.cuda.set_rng_state.assert_called_once_with(torch.cuda.get_rng_state.return_value)
        if failure == "backward":
            assert draws[:2] == draws[2:4]
    else:
        assert not ns["logs"]


@pytest.mark.parametrize("mode", ["original", "merged", "merged_compile", "merge_error", "compile_error"])
def test_kd_teacher_copy_and_fallback(cells, execution, mode, monkeypatch):
    class Teacher:
        def __init__(self):
            self.backbone = Backbone()
            self.lora_active = True

        def eval(self):
            return self

        def requires_grad_(self, flag):
            assert flag is False
            return self

        def head(self, x):
            return 2 * x

    kd, ns = cells[1], execution
    if mode == "merge_error":
        monkeypatch.setattr(Backbone, "merge_and_unload", Mock(side_effect=RuntimeError(mode)))
    if mode == "compile_error":
        ns["torch"].compile.side_effect = RuntimeError(mode)
    ns.update(model=Teacher(), KD_TEACHER="merged_compile" if "error" in mode else mode,
              USE_LORA=True, KD_CACHE_VALIDATION=True)
    exec(dedent(kd[kd.index("        def _kd_teacher"):kd.index("        for ep in range(KD_EPOCHS)")]), ns)
    runner, outputs = ns["_kd_compiled"], ns["_teacher_outputs"]
    expected = {"original": 2, "merged": 7, "merged_compile": 27, "merge_error": 2, "compile_error": 7}
    feats, logits = runner(outputs, 0) if runner else outputs(0)
    assert feats == expected[mode] and logits == 2 * feats
    assert (ns["_teacher"] is ns["model"]) == (mode in ("original", "merge_error"))
    assert ns["model"].backbone(0) == 2 and ns["model"].lora_active
    assert ns["torch"].compile.called == (mode in ("merged_compile", "compile_error"))
    assert bool(ns["logs"]) == ("error" in mode)


def test_execution_defaults_and_provenance(cells, photos):
    assert photos["TRAINING_EXECUTION"] == dict(train_rgb_cache=True, kd_cache_validation=True,
                                                 s4_compile_blocks=True, kd_teacher="merged_compile")
    s6 = cells[2]
    card, manifest = s6[s6.index("model_card = {"):].split("_run_manifest_payload = {")
    for section in (card, manifest):
        assert "'training_execution': TRAINING_EXECUTION," in section


def test_frontier_training_defaults_to_eager_compile_path(cells):
    # One assignment, after the mode is final: a later default once switched compile back on.
    body = ast.parse("\n".join(re.sub(r"^[%!].*", "", line) for line in cells[0].splitlines())).body
    lines = {name: [node.lineno for node in body for sub in ast.walk(node) if isinstance(sub, ast.Assign)
                    and any(isinstance(t, ast.Name) and t.id == name for t in sub.targets)]
             for name in ("TRAIN_MODE", "S4_COMPILE_BLOCKS")}
    choice, = lines["S4_COMPILE_BLOCKS"]
    assert choice > max(lines["TRAIN_MODE"])
    node = next(n for n in body if n.lineno == choice)
    for mode in ("combined", "gamma", "frontier"):
        ns = {"TRAIN_MODE": mode}
        exec(compile(ast.Module([node], []), "setup", "exec"), ns)
        assert ns["S4_COMPILE_BLOCKS"] is (mode != "frontier")
