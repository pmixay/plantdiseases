#!/usr/bin/env python3
"""Offline iPhone pack builder. Run via coreml_worker.sh on a private worker."""

from __future__ import annotations

import argparse
import hashlib
import sys
import tempfile
from pathlib import Path

SERVER = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SERVER))
import bundle  # noqa: E402


def pack(root: Path, output: Path, header: dict) -> None:
    """Fixed order, no filenames or offsets in the binary stream."""
    (root / "release.json").write_bytes(bundle._canonical_json(header))
    entries = []
    digest = hashlib.sha256()
    with (output / "live.pack").open("xb") as stream:
        for path in bundle.COREML_MEMBERS:
            source = root / path
            if source.is_symlink() or not source.resolve().is_relative_to(root.resolve()):
                raise ValueError(f"unsafe member {path}")
            data = source.read_bytes()
            entries.append({"path": path, "sha256": hashlib.sha256(data).hexdigest(), "size_bytes": len(data)})
            stream.write(data)
            digest.update(data)
        manifest = {**header, "members": entries, "size_bytes": stream.tell(), "sha256": digest.hexdigest()}
    (output / "manifest.json").write_bytes(bundle._canonical_json(manifest))


def convert(release: bundle.VerifiedBundle, args, work: Path) -> dict:
    # Only the iOS worker imports the conversion stack. Verification needs stdlib alone.
    sys.path.insert(0, str(SERVER.parent / "ios" / "Tools"))
    import coreml_graphs

    root = release.root
    profile = bundle.verify_live_profile(root / "live", bound=release.manifest)
    classes = profile["models"]["640"]["classes"]
    selected = classes["training"].get("checkpoint", "stage1")
    if selected != "stage1" and not (args.checkpoint or args.detector_onnx):
        raise ValueError("Supply the selected live checkpoint or its static ONNX for this release")
    source = args.detector_onnx or release.detector_path
    if args.checkpoint:
        source = coreml_graphs.export_checkpoint(args.checkpoint, work)
    header = bundle.coreml_release(release.manifest, bundle._sha256_file(source))
    aqua = root / "aqua/classes.json"
    (work / "aqua.json").write_bytes(aqua.read_bytes())
    for name, graph, sidecar, lite in (
        ("detector", source, classes, "live/detector_640.tflite"),
        ("aqua", root / "aqua/aqua_student.onnx", bundle._strict_json(aqua), "aqua/aqua_classifier.tflite"),
    ):
        coreml_graphs.convert(name, graph, sidecar, root / lite, work)
    return header


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--verify-only", action="store_true")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--detector-onnx", type=Path)
    source.add_argument("--checkpoint", type=Path)
    args = parser.parse_args()
    release = bundle.verify_bundle(args.bundle)
    target = args.output_dir.resolve()
    if not args.verify_only:
        if (target.is_relative_to(release.root.resolve()) or target.is_relative_to(SERVER.parent)
                or target.exists()):
            parser.error("Use a new directory outside the release and checkout")
        target.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
            work = Path(tmp)
            stage = work / "pack"
            stage.mkdir()
            pack(work, stage, convert(release, args, work))
            bundle.verify_coreml_pack(stage, release.manifest, release.root / "live")
            stage.rename(target)
    result = bundle.verify_coreml_pack(target, release.manifest, release.root / "live")
    print("Verified", result["version"], result["size_bytes"], result["sha256"])


if __name__ == "__main__":
    main()
