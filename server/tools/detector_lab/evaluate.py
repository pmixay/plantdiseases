"""Measure the detector on CPU and supplement paired_eval with served accuracy."""

from __future__ import annotations

import argparse
import json
import time
from pathlib import Path

import numpy as np
from PIL import Image

from config import onnx_intra_op_threads
from detector import LeafDetector
from tools.eval_bootstrap import _prepare_groups, _resample_indices


def benchmark(folder: Path, images: Path, repeats: int) -> dict:
    """Time the complete batch-one detector, excluding decode, load and warmup."""
    import onnxruntime as ort

    path = folder / "detector.onnx"
    det = LeafDetector(path)
    paths = sorted(p for p in images.rglob("*") if p.suffix.lower() in {".jpg", ".jpeg", ".png", ".webp"})
    if not paths or repeats < 1:
        raise ValueError("Need images and positive repeat count")
    rng = np.random.default_rng(0)
    with Image.open(paths[0]) as im:
        rgb = im.convert("RGB")
    for _ in range(10):
        det.detect(rgb)
    ms = []
    for _ in range(repeats):
        for i in rng.permutation(len(paths)):
            with Image.open(paths[i]) as im:
                rgb = im.convert("RGB")
            start = time.perf_counter_ns()
            det.detect(rgb)
            ms.append((time.perf_counter_ns() - start) / 1e6)
    return dict(layout=det.output_layout, ort=ort.__version__, threads=onnx_intra_op_threads(),
                images=len(paths), samples=len(ms), bytes=path.stat().st_size,
                mean_ms=float(np.mean(ms)), p50_ms=float(np.median(ms)),
                p95_ms=float(np.percentile(ms, 95)))


def detector_ap(folder: Path, work: Path) -> None:
    """Common diagnostic on §3 detector val after served filtering, not training fitness."""
    from pycocotools.coco import COCO
    from pycocotools.cocoeval import COCOeval

    det = LeafDetector(folder / "detector.onnx")
    truth = COCO(str(work / "val.json"))
    predictions = []
    for item in truth.dataset["images"]:
        with Image.open(work / "val" / item["file_name"]) as im:
            result = det.detect(im)
        for box in result["detections"]:
            predictions.append(dict(image_id=item["id"], category_id=0, score=box["confidence"],
                                    bbox=[box[k] for k in ("x", "y", "width", "height")]))
    if not predictions:
        raise ValueError("No validation detections")
    evaluator = COCOeval(truth, truth.loadRes(predictions), "bbox")
    evaluator.evaluate()
    evaluator.accumulate()
    evaluator.summarize()


def accuracy(payload: dict, draws: int = 5000) -> dict:
    """A minus B, as in eval_bootstrap. Keep all abstentions in the denominator."""
    if payload["mode"] != "served" or not all(payload[f"bundle_{arm}"]["bound"] for arm in "ab"):
        raise ValueError("Require paired --served predictions from bound bundles")
    y = np.asarray(payload["y_true"])
    groups = _prepare_groups(payload.get("group_ids"), len(y))
    if not groups or y.ndim != 1 or (y < 0).any():
        raise ValueError("Require truth and complete capture family IDs")
    a, b = (np.asarray(payload[f"y_pred_{arm}"]) for arm in "ab")
    if a.shape != y.shape or b.shape != y.shape:
        raise ValueError("Unpaired predictions")
    diff = (a == y).astype(float) - (b == y)
    rng = np.random.default_rng(0)
    estimates = [diff[_resample_indices(rng, len(y), groups)].mean() for _ in range(draws)]
    return dict(rows=len(y), families=len(groups), accuracy_a=float((a == y).mean()),
                accuracy_b=float((b == y).mean()), delta_a_minus_b=float(diff.mean()),
                paired_ci95=np.quantile(estimates, [.025, .975]).tolist(),
                abstention_a=payload["abstention_a"], abstention_b=payload["abstention_b"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    bench = modes.add_parser("bench")
    bench.add_argument("folder", type=Path)
    bench.add_argument("images", type=Path)
    bench.add_argument("--repeats", type=int, default=3)
    ap = modes.add_parser("ap")
    ap.add_argument("folder", type=Path)
    ap.add_argument("work", type=Path)
    modes.add_parser("accuracy").add_argument("predictions", type=Path)
    args = parser.parse_args()
    if args.mode == "ap":
        detector_ap(args.folder, args.work)
    elif args.mode == "bench":
        print(json.dumps(benchmark(args.folder, args.images, args.repeats), indent=2))
    else:
        print(json.dumps(accuracy(json.loads(args.predictions.read_text())), indent=2))
