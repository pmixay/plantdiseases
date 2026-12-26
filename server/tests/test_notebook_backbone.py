"""The backbone a run trains, and the preprocessing it ships, come from its mode.

SigLIP 2 (``siglip2_gamma`` / ``siglip2_frontier``) is loaded by timm at a pinned
Hugging Face revision, normalised with mean = std = 0.5, and read through its own
attention-pooled embedding. The DINOv2 modes must behave exactly as before:
torch.hub, ImageNet normalisation, 14 px patches, no timm install.

The §1 mode block and the §4 backbone block are executed here for real against
stub ``timm`` / ``torch`` / ``peft`` modules: no GPU, torch or weights needed.
"""

from __future__ import annotations

import json
import re
import sys
import types
from pathlib import Path

import pytest

NB_PATH = Path(__file__).resolve().parents[1] / "train_notebook.ipynb"
IMAGENET = ([0.485, 0.456, 0.406], [0.229, 0.224, 0.225])
DINOV2_MODES = ("gamma", "combined", "frontier")
SIGLIP_MODES = {
    "siglip2_gamma": ("vit_base_patch32_siglip_256.v2_webli", 256, 32, "gamma"),
    "siglip2_frontier": ("vit_base_patch16_siglip_224.v2_webli", 224, 16, "frontier"),
}


def _section(number: int) -> str:
    nb = json.loads(NB_PATH.read_text(encoding="utf-8"))
    cells = ["".join(c.get("source", [])) for c in nb["cells"] if c["cell_type"] == "code"]
    matches = [c for c in cells if c.startswith(f"# §{number} ")]
    assert matches, f"no code cell opens with '# §{number} '"
    return matches[0]


def _mode_block() -> str:
    src = _section(1)
    start = src.index("TRAIN_MODE = 'combined'\nTRAIN_MODES = {")
    end = src.index("# ── Run boundary / hardware preflight")
    return src[start:end]


# ── stubs ────────────────────────────────────────────────────────────────────
class _Param:
    def __init__(self):
        self.requires_grad = True

    def requires_grad_(self, flag):
        self.requires_grad = flag


class _FakeViT:
    """The attributes of a timm VisionTransformer the notebook reads."""

    def __init__(self, model_id, img_size, *, mean=(0.5, 0.5, 0.5), std=(0.5, 0.5, 0.5),
                 patch=None, pool="map", n_blocks=12):
        patch = patch or int(re.search(r"patch(\d+)", model_id).group(1))
        self.pretrained_cfg = {"mean": mean, "std": std, "input_size": (3, img_size, img_size)}
        self.patch_embed = types.SimpleNamespace(patch_size=(patch, patch))
        self.global_pool = pool
        self.attn_pool = object() if pool == "map" else None
        self.num_features = 768
        self.embed_dim = 768
        self.blocks = [object()] * n_blocks
        self._params = [_Param(), _Param()]

    def eval(self):
        return self

    def to(self, _device):
        return self

    def parameters(self):
        return iter(self._params)


@pytest.fixture
def fake_timm(monkeypatch):
    calls: list[dict] = []
    overrides: dict = {}

    def create_model(model_id, **kw):
        calls.append({"model_id": model_id, **kw})
        return _FakeViT(model_id, kw["img_size"], **overrides)

    monkeypatch.setitem(sys.modules, "timm", types.SimpleNamespace(create_model=create_model))
    return types.SimpleNamespace(calls=calls, overrides=overrides)


def _run_mode_block(mode: str) -> tuple[dict, list]:
    pip_calls: list = []
    src = _mode_block().replace("TRAIN_MODE = 'combined'\n", f"TRAIN_MODE = {mode!r}\n", 1)
    ns = {
        "CLASS_LOGIT_BIAS": {},
        "sys": sys,
        "subprocess": types.SimpleNamespace(check_call=lambda args: pip_calls.append(list(args))),
    }
    exec(compile(src, "§1-modes", "exec"), ns)
    return ns, pip_calls


# ── §1 ───────────────────────────────────────────────────────────────────────
@pytest.mark.parametrize("mode", DINOV2_MODES)
def test_dinov2_modes_keep_torch_hub_and_imagenet_without_timm(mode, fake_timm):
    ns, pip_calls = _run_mode_block(mode)
    assert ns["BACKBONE_LOADER"] == "torch_hub"
    assert (ns["NORM_MEAN"], ns["NORM_STD"]) == IMAGENET
    assert ns["BACKBONE_PATCH"] == 14
    assert ns["FAMILY_CONFIG"]["img_size"] == 336
    assert pip_calls == [], "a DINOv2 run must not install timm"
    assert fake_timm.calls == [], "a DINOv2 run must not load a timm model"
    # The DINOv2 entries carry no new field, so their behaviour is the old one.
    assert not {"loader", "norm_mean", "norm_std", "patch_size", "embedding"} & set(
        ns["TRAIN_MODES"][mode])


@pytest.mark.parametrize("mode", SIGLIP_MODES)
def test_siglip_modes_resolve_timm_pinned_weights_and_their_own_normalisation(mode, fake_timm):
    model_id, img, patch, family = SIGLIP_MODES[mode]
    ns, pip_calls = _run_mode_block(mode)
    cfg = ns["FAMILY_CONFIG"]
    assert ns["BACKBONE_LOADER"] == "timm"
    assert (ns["NORM_MEAN"], ns["NORM_STD"]) == ([0.5] * 3, [0.5] * 3)
    assert ns["MODEL_FAMILY"] == family
    assert (cfg["hub_id"], cfg["img_size"], ns["BACKBONE_PATCH"]) == (model_id, img, patch)
    assert re.fullmatch(r"[0-9a-f]{40}", cfg["hub_revision"]), "weights must be pinned to a commit"
    assert len(pip_calls) == 1 and pip_calls[0][-1].startswith("timm>=")
    # §1 preflight loaded the weights once, at the pinned revision, classifier dropped.
    (call,) = fake_timm.calls
    assert call["model_id"] == model_id
    assert call["pretrained"] is True and call["num_classes"] == 0
    assert call["img_size"] == img
    assert call["pretrained_cfg_overlay"] == {"hf_hub_id": f"timm/{model_id}@{cfg['hub_revision']}"}


@pytest.mark.parametrize("override, message", [
    ({"mean": (0.485, 0.456, 0.406)}, "normalisation"),
    ({"patch": 14}, "patch"),
    ({"pool": "token"}, "attention-pool"),
])
def test_timm_loader_fails_loud_when_checkpoint_disagrees_with_mode(override, message, fake_timm):
    fake_timm.overrides.update(override)
    with pytest.raises(RuntimeError, match=message):
        _run_mode_block("siglip2_gamma")


def test_img_size_must_be_a_multiple_of_the_patch():
    src = _mode_block().replace("TRAIN_MODE = 'combined'\n", "TRAIN_MODE = 'siglip2_frontier'\n", 1)
    src = src.replace("'img_size': 224, 'patch_size': 16,", "'img_size': 230, 'patch_size': 16,", 1)
    with pytest.raises(ValueError, match="multiple"):
        exec(compile(src, "§1-modes", "exec"), {"CLASS_LOGIT_BIAS": {}, "sys": sys})


def test_eval_transform_uses_the_mode_normalisation():
    src = _section(1)
    assert "NORM = T.Normalize(NORM_MEAN, NORM_STD)" in src
    assert src.index("NORM_MEAN = list(") < src.index("NORM = T.Normalize(")


# ── §3 / §4 ──────────────────────────────────────────────────────────────────
def _backbone_block() -> str:
    src = _section(4)
    return src[src.index("_HUB_ID = FAMILY_CONFIG['hub_id']"):src.index("def _set_backbone_train_mode")]


def _run_backbone_block(mode: str, monkeypatch, *, use_lora=True, use_registers=False) -> dict:
    ns1, _ = _run_mode_block(mode)
    lora: dict = {}

    def get_peft_model(model, config):
        lora["regex"] = config.target_modules
        return model

    monkeypatch.setitem(sys.modules, "peft", types.SimpleNamespace(
        LoraConfig=lambda **kw: types.SimpleNamespace(**kw), get_peft_model=get_peft_model))
    hub_calls: list = []

    def hub_load(ref, hub_id, skip_validation):
        hub_calls.append((ref, hub_id, skip_validation))
        m = _FakeViT("dinov2_patch14", ns1["FAMILY_CONFIG"]["img_size"])
        m.embed_dim = 384 if "vits" in hub_id else 768
        return m

    ns = {
        **{k: ns1[k] for k in ("FAMILY_CONFIG", "BACKBONE_LOADER", "load_timm_backbone")},
        "torch": types.SimpleNamespace(hub=types.SimpleNamespace(load=hub_load)),
        "DINOV2_REPO_REF": "facebookresearch/dinov2:abc", "device": "cpu",
        "USE_REGISTERS": use_registers, "USE_LORA": use_lora, "LORA_LAST_K_BLOCKS": 8,
        "LORA_RANK": 16, "LORA_ALPHA": 32, "LORA_DROPOUT": 0.05,
    }
    exec(compile(_backbone_block(), "§4-backbone", "exec"), ns)
    ns["_hub_calls"], ns["_lora"] = hub_calls, lora
    return ns


@pytest.mark.parametrize("mode, hub_id, dim", [
    ("combined", "dinov2_vits14", 384), ("frontier", "dinov2_vitb14", 768),
])
def test_dinov2_backbone_block_unchanged(mode, hub_id, dim, monkeypatch, fake_timm):
    ns = _run_backbone_block(mode, monkeypatch)
    assert ns["_hub_calls"] == [("facebookresearch/dinov2:abc", hub_id, True)]
    assert ns["ARCHITECTURE"] == f"{hub_id}+mlp_head+lora"
    assert ns["EMBED_DIM"] == dim
    assert ns["BACKBONE_SOURCE"] == "facebookresearch/dinov2 (torch.hub)"
    assert ns["BACKBONE_EMBEDDING"] == "CLS"


@pytest.mark.parametrize("mode", SIGLIP_MODES)
def test_siglip_backbone_block_reads_pooled_embedding_and_targets_last_8_blocks(
        mode, monkeypatch, fake_timm):
    model_id = SIGLIP_MODES[mode][0]
    ns = _run_backbone_block(mode, monkeypatch)
    assert ns["_hub_calls"] == [], "a timm mode must not touch torch.hub"
    assert ns["EMBED_DIM"] == 768
    assert ns["BACKBONE_EMBEDDING"] == "attention-pooled"
    assert ns["BACKBONE_SOURCE"].startswith(f"timm/{model_id}@")
    assert ns["ARCHITECTURE"] == f"{model_id}+mlp_head+lora"
    # timm ViT module names: the same four Linears in blocks 4..11, never the pool head.
    rx = ns["_lora"]["regex"]
    for i in range(12):
        for leaf in ("attn.qkv", "attn.proj", "mlp.fc1", "mlp.fc2"):
            assert bool(re.fullmatch(rx, f"blocks.{i}.{leaf}")) == (i >= 4), (i, leaf)
    for name in ("attn_pool.q", "attn_pool.kv", "attn_pool.proj", "attn_pool.mlp.fc1",
                 "attn_pool.mlp.fc2", "blocks.11.norm1", "patch_embed.proj"):
        assert not re.fullmatch(rx, name), name


def test_registers_refused_for_a_timm_backbone(monkeypatch, fake_timm):
    with pytest.raises(ValueError, match="USE_REGISTERS"):
        _run_backbone_block("siglip2_gamma", monkeypatch, use_registers=True)


def test_probe_uses_the_run_backbone_for_timm_modes():
    src = _section(3)
    assert "PROBE_SIZE = FAMILY_CONFIG['img_size'] if BACKBONE_LOADER == 'timm' else 224" in src
    assert "backbone = load_timm_backbone(FAMILY_CONFIG)" in src
    assert "torch.hub.load(DINOV2_REPO_REF, 'dinov2_vits14'" in src


# ── §6: what the bundle tells the server ─────────────────────────────────────
def test_bundle_writes_the_mode_normalisation_and_backbone_source():
    src = _section(6)
    assert src.count("'normalize_mean': list(NORM_MEAN),") == 2   # classes.json + serving_contract
    assert src.count("'normalize_std': list(NORM_STD),") == 2
    # No ImageNet literal is left in §6 (the aqua student's own preprocessing is §5's).
    assert "0.485" not in src and "0.229" not in src
    assert "'source': BACKBONE_SOURCE," in src
    assert "(on {BACKBONE_EMBEDDING} embedding)" in src
    assert "**({'backbone_weights': BACKBONE_SOURCE} if BACKBONE_LOADER == 'timm' else {})" in src
    # The OOD bank and the head read the same vector: the exported second output
    # is exactly what the backbone returns.
    assert "_export_teacher(model," in src
    src = _section(5)
    assert "feats = self.clf.backbone(x)" in src
    assert "return self.clf.head(feats), feats" in src
