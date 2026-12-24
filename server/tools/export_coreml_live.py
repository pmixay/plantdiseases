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
    kind = header["model"]
    (root / "release.json").write_bytes(bundle._canonical_json(header))
    entries = []
    digest = hashlib.sha256()
    with (output / f"{kind}.pack").open("xb") as stream:
        for path in bundle.COREML_MEMBERS[kind]:
            source = root / path
            if source.is_symlink() or not source.resolve().is_relative_to(root.resolve()):
                raise ValueError(f"unsafe member {path}")
            data = source.read_bytes()
            entries.append({"path": path, "sha256": hashlib.sha256(data).hexdigest(), "size_bytes": len(data)})
            stream.write(data)
            digest.update(data)
        manifest = {**header, "members": entries, "size_bytes": stream.tell(), "sha256": digest.hexdigest()}
    (output / f"{kind}.json").write_bytes(bundle._canonical_json(manifest))


def check_program(program, fp16: int) -> None:
    """Inspect what coremltools actually wrote, including any inserted operators."""
    for function in program.functions.values():
        for block in function.block_specializations.values():
            constants = {}
            for op in block.operations:
                if (op.blocks or "gather" in op.type or "non_maximum_suppression" in op.type
                        or op.type in {"transpose", "reshape_like", "reshape_dynamic"}):
                    raise ValueError(f"unexpected ML Program operation: {op.type}")
                if op.type in {"conv", "linear"}:
                    weight, = op.inputs["weight"].arguments
                    if constants.get(weight.name) != fp16 or op.outputs[0].type.tensorType.dataType != fp16:
                        raise ValueError(f"expected constant FP16 weights and FP16 execution for {op.type}")
                if op.type == "reshape":
                    shape, = op.inputs["shape"].arguments
                    if not shape.HasField("value") and shape.name not in constants:
                        raise ValueError("dynamic reshape")
                for output in op.outputs:
                    if op.type == "const":
                        constants[output.name] = output.type.tensorType.dataType
                    tensor_type = output.type.tensorType
                    if (tensor_type.rank != len(tensor_type.dimensions)
                            or any(not d.HasField("constant") for d in tensor_type.dimensions)):
                        raise ValueError(f"dynamic ML Program shape: {output.name}")


def convert(release: bundle.VerifiedBundle, args, work: Path, stage: Path) -> None:
    # Only the iOS worker imports the conversion stack. Verification needs stdlib alone.
    sys.path.insert(0, str(SERVER.parent / "ios" / "Tools"))
    import coreml_graphs
    from coremltools.proto import MIL_pb2

    root = release.root
    profile = bundle.verify_live_profile(root / "live", bound=release.manifest)
    classes = profile["models"]["640"]["classes"]
    selected = classes["training"].get("checkpoint", "stage1")
    if selected != "stage1" and not (args.checkpoint or args.detector_onnx):
        raise ValueError("Supply the selected live checkpoint or its static ONNX for this release")
    source = args.detector_onnx or release.detector_path
    if args.checkpoint:
        source = coreml_graphs.export_checkpoint(args.checkpoint, work)
    aqua = root / "aqua/classes.json"
    (work / "aqua.json").write_bytes(aqua.read_bytes())
    for name, graph, sidecar in (
        ("detector", source, classes),
        ("aqua", root / "aqua/aqua_student.onnx", bundle._strict_json(aqua)),
    ):
        program = coreml_graphs.convert(name, graph, sidecar, work)
        check_program(program, MIL_pb2.FLOAT16)
        header = bundle.coreml_release(release.manifest, name, bundle._sha256_file(source))
        pack(work, stage, header)
        verify(release, stage, name)


def verify(release: bundle.VerifiedBundle, directory: Path, kind: str) -> dict:
    static = release.root / ("live" if kind == "detector" else "aqua")
    return bundle.verify_coreml_pack(directory, release.manifest, kind, static)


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
            convert(release, args, work, stage)
            stage.rename(target)
    for kind in bundle.COREML_MEMBERS:
        result = verify(release, target, kind)
        print("Verified", kind, result["version"], result["size_bytes"], result["sha256"])


if __name__ == "__main__":
    main()
