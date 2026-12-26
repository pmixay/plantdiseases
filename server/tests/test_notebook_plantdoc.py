"""Exercise §2's actual PlantDoc cap, output files and cross-split cleanup offline."""
from __future__ import annotations

import json
import subprocess
import sys
from dataclasses import asdict, dataclass
from pathlib import Path
from textwrap import dedent

import pytest
from PIL import Image

from tests.test_notebook_snapshot import NBTOOL, REPO, _block, _setup, _tree


@pytest.fixture(scope="module")
def sections():
    cells = {}
    for section, cell in [(1, 2), (2, 6), (3, 8)]:
        text = subprocess.check_output(
            [sys.executable, NBTOOL, "section", str(section)], cwd=REPO, text=True)
        cells[cell] = text.split(f"[cell {cell}] code\n", 1)[1].split("\n", 1)[1]
    return cells


@pytest.mark.parametrize("seed,expected", [(0, [0, 1, 2]), (1, [0, 1, 5]), (2, [0, 3, 4]), (3, [2, 3, 5])])
@pytest.mark.parametrize("duplicate", [False, True])
def test_plantdoc_after_cap(sections, tmp_path, monkeypatch, capsys, seed, expected, duplicate):
    ns = _setup(sections, tmp_path, monkeypatch, SEED=seed)
    ns.update(dataclass=dataclass, asdict=asdict, tqdm=lambda rows, **kw: rows,
              CLASSES=["healthy", "leaf_spot"])
    exec(_block(sections[2], "@dataclass\nclass CropAnnotation", "def read_sidecar("), ns)
    s2, s3 = sections[6], sections[8]
    exec(_block(s3, "def sha256_file(", "def dedup_directory("), ns)
    exec(_block(s3, "def assert_no_exact_split_leakage(", "def resolve_phash_split_leakage("), ns)
    train, test = ns["TRAIN_ROOT"], ns["VAL_PRIMARY"]

    def photo(i):
        return Image.new("RGB", (40, 40), (30 * i, 50, 90))

    # Train crop 4 and the whole test frame have different ids and labels.
    ds = {"train": [{"image_id": i, "image": photo(i),
                     "objects": {"bbox": [[0, 0, 40, 40]], "category": ["leaf spot"]}}
                    for i in range(6)],
          "test": [{"image_id": 99, "image": photo(4 if duplicate else 7), "label_name": "leaf"}]}
    ns["_hf_load_with_retry"] = lambda name: ds
    before = {}

    def fetch(tag, fn, **kwargs):
        # The old §2 path ended at fetch_plantdoc. Freeze its actual JPEG + sidecar bytes.
        assert kwargs == {"max_train_per_class": 500, "max_val_per_class": 120}
        fn(max_train_per_class=3, max_val_per_class=1)
        before.update(_tree(ns["CLS_ROOT"]))
        assert sorted(int(p.stem.split("_")[2]) for p in train.rglob("*.jpg")) == expected
        assert (test / "healthy/plantdoc_test_99_full.jpg").is_file()
        assert (test / "healthy/plantdoc_test_99_full.json").is_file()
        if duplicate and seed == 2:
            with pytest.raises(RuntimeError, match="Exact train/heldout leakage"):
                ns["assert_no_exact_split_leakage"](train, [test])

    ns["_try_fetch"] = fetch
    exec(dedent(_block(s2, "    _try_fetch('plantdoc',", "    _try_fetch('plantvillage',")), ns)
    dropped = int(duplicate and seed == 2)
    if dropped:
        for ext in ("jpg", "json"):
            before.pop(Path(f"train/leaf_spot/plantdoc_train_4_0.{ext}"))
    assert _tree(ns["CLS_ROOT"]) == before
    ns["assert_no_exact_split_leakage"](train, [test])
    assert f"PlantDoc train images matching test (SHA-256) dropped={dropped}" in capsys.readouterr().out

    ns.update(_per_source={}, REQUIRED_SOURCE_FLOORS={}, STRICT_SOURCE_FLOORS=True,
              _per_license={}, SOURCE_LICENSE_POLICY={}, _per_domain={})
    exec(_block(s2, "SOURCE_INVENTORY = {", "log_run({'phase': 'source_inventory'"), ns)
    inventory = json.loads(ns["_INVENTORY_PATH"].read_bytes())
    key = "plantdoc_train_test_duplicates_dropped"
    if dropped:
        assert inventory[key] == 1
    else:
        assert key not in inventory  # Even a new zero field would change the snapshot digest.
