#!/usr/bin/env python3
"""Prepare a private T_v1 candidate CSV for two human reviewers.

    python tools/carve_test_set.py --bundle training-bundle-....tar.gz \
        --supplement-manifest v9/manifest.csv --out T_v1_candidates.csv

Repeat --supplement-manifest for earlier revisions. A match excludes the
entire export family. A miss cannot establish never-trained provenance.
The CSV reserves families for review only. Never feed it into a supplement,
calibration or evaluation. See docs/DATASET_LABELING_PLAN.md for the lock.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import os
import re
import sys
import tarfile
from collections import Counter
from pathlib import Path, PurePosixPath

import imagehash
from PIL import Image

try:
    from ..feedback_labels import FEEDBACK_IN_HEAD_CLASSES
except ImportError:  # direct script execution
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from feedback_labels import FEEDBACK_IN_HEAD_CLASSES

LOCKED_PERMILLE = 500
FIELDS = (
    "acquisition_batch_id", "sample_id", "image", "sha256", "immutable_source_id",
    "capture_family_id", "family_size", "bucket", "locked_permille", "source",
    "consent_version", "recorded_under_model_version", "first_seen_model_version",
    "adjudication_status", "verified_by", "class",
)


def locked_bucket(family: str) -> int:
    """Same bucket arithmetic as §2, with a separate namespace for T."""
    digest = hashlib.sha1(f"locked|{family}".encode()).digest()
    return int.from_bytes(digest[:4], "big") % 1000


def _supplement(paths: list[Path]) -> tuple[set[str], set[int]]:
    """Index all rows, even filtered, eval-only or marked never."""
    if not paths:
        raise ValueError("supply the supplement manifest history")
    ids: set[str] = set()
    hashes: set[int] = set()
    keys = {"immutable_source_id", "source_item_id", "sample_id", "capture_family_id",
            "capture_family", "sha256"}
    for path in paths:
        with path.open(encoding="utf-8-sig", newline="") as stream:
            reader = csv.DictReader(stream, strict=True)
            fields = reader.fieldnames or []
            if len(set(fields)) != len(fields) or not (keys | {"phash"}) & set(fields):
                raise ValueError(f"{path}: need unambiguous supplement identity columns")
            for line, row in enumerate(reader, 2):
                if None in row or None in row.values():
                    raise ValueError(f"{path}:{line}: malformed supplement row")
                values = {row.get(k, "").strip().lower() for k in keys} - {""}
                phash = row.get("phash", "").strip()
                sha = row.get("sha256", "").strip()
                if not values and not phash:
                    raise ValueError(f"{path}:{line}: no supplement identity")
                if sha and not re.fullmatch("[a-fA-F0-9]{64}", sha):
                    raise ValueError(f"{path}:{line}: invalid sha256")
                if phash:
                    if not re.fullmatch("[a-fA-F0-9]{16}", phash):
                        raise ValueError(f"{path}:{line}: invalid phash")
                    hashes.add(int(phash, 16))
                ids.update(values)
                ids.add(PurePosixPath(row.get("filename", "")).stem.lower())
    return ids, hashes


def _read_bundle(path: Path, *, check_phash: bool) -> tuple[str, list[dict], dict[str, int]]:
    """One sequential pass. Verify the exporter's checksums without extracting files."""
    digests = {}
    phashes = {}
    documents = {}
    with tarfile.open(path, "r|gz") as archive:
        for member in archive:
            name = member.name
            if not member.isfile() or name in digests:
                raise ValueError("duplicate or non-file archive member")
            stream = archive.extractfile(member)
            if stream is None:
                raise ValueError("unreadable archive member")
            with stream:
                body = stream.read()
            digests[name] = hashlib.sha256(body).hexdigest()
            if name in {"checksums.sha256", "metadata.json", "manifest.jsonl"}:
                documents[name] = body
            elif check_phash and name.startswith("images/"):
                # filter_supplement hashes the JPEG with ImageHash. The store
                # uses a different DCT and may hash before JPEG encoding.
                with Image.open(io.BytesIO(body)) as image:
                    phashes[name] = int(str(imagehash.phash(image.convert("RGB"))), 16)

    digests.pop("checksums.sha256")
    expected = "".join(f"{digest}  {name}\n" for name, digest in sorted(digests.items()))
    if documents["checksums.sha256"] != expected.encode():
        raise ValueError("bundle checksum mismatch")
    meta = json.loads(documents["metadata.json"])
    samples = [json.loads(line) for line in documents["manifest.jsonl"].splitlines()]
    if (meta["bundle_version"] != "1" or meta["sample_count"] != len(samples)
            or meta["split_policy"] != "capture_family_locked"
            or meta["label_policy"] != "hints_only_until_offline_review"):
        raise ValueError("unsupported export version, policy or sample count")
    seen = set()
    for row in samples:
        sid = row["sample_id"]
        if (row["origin"] not in {"training_store", "forum"}
                or not re.fullmatch(r"[a-f0-9-]{36}|forum-[a-f0-9]{32}", sid)
                or sid in seen or row["image"] != f"images/{sid}.jpg"
                or not re.fullmatch(r"family-[0-9a-f]{16}", row["capture_family"])
                or not re.fullmatch(r"[0-9a-f]{16}", row["perceptual_hash"])
                or not row["sha256"] or digests.get(row["image"]) != row["sha256"]):
            raise ValueError("invalid sample identity, family or image checksum")
        seen.add(sid)
    return "export-" + digests["manifest.jsonl"], samples, phashes


def _has_feedback(row: dict) -> bool:
    """A prior for selecting the review queue, never a class assignment."""
    if row["origin"] != "training_store":
        return False
    store = row["training_store"]
    if store["source"] not in {"consented_scan", "feedback_upload"}:
        raise ValueError("unknown training source")
    if store["review_status"] not in {"pending", "auto_yes", "offline_yes"}:
        return False
    feedback = row["hints"]["user_feedback"]
    if not feedback or feedback["out_of_head"] is True:
        return False
    if feedback["correct"] is True:
        return (store["source"] == "consented_scan"
                and row["hints"]["model"]["class"] in FEEDBACK_IN_HEAD_CLASSES)
    return (feedback["correct"] is False
            and feedback["corrected_class"] in FEEDBACK_IN_HEAD_CLASSES)


def carve(bundle: Path, supplement_manifests: list[Path], out: Path,
          locked_permille: int = LOCKED_PERMILLE) -> dict[str, int]:
    if not 0 <= locked_permille <= 1000:
        raise ValueError("locked_permille must be in [0, 1000]")
    ids, hashes = _supplement(supplement_manifests)
    batch, samples, phashes = _read_bundle(bundle, check_phash=bool(hashes))
    sizes = Counter(row["capture_family"] for row in samples)
    excluded = set()
    for row in samples:
        family, sha = row["capture_family"], row["sha256"]
        identities = {family, row["sample_id"], sha, f"scan:{sha}", f"sha256:{sha}"}
        if not ids.isdisjoint(identities):
            excluded.add(family)
        elif hashes:
            stored = int(row["perceptual_hash"], 16)
            jpeg = phashes[row["image"]]
            if any((stored ^ h).bit_count() <= 6 or (jpeg ^ h).bit_count() <= 6 for h in hashes):
                excluded.add(family)

    candidates = []
    for row in sorted(samples, key=lambda r: (r["capture_family"], r["sample_id"])):
        family = row["capture_family"]
        bucket = locked_bucket(family)
        if family in excluded or bucket >= locked_permille or not _has_feedback(row):
            continue
        store = row["training_store"]
        version = row["hints"]["model"]["version"]
        if not version or not store["consent_version"]:
            raise ValueError("missing model or consent version")
        candidates.append({
            "acquisition_batch_id": batch, "sample_id": row["sample_id"],
            "image": row["image"], "sha256": row["sha256"],
            "immutable_source_id": "scan:" + row["sha256"],
            "capture_family_id": family, "family_size": sizes[family],
            "bucket": bucket, "locked_permille": locked_permille,
            "source": store["source"], "consent_version": store["consent_version"],
            "recorded_under_model_version": version, "adjudication_status": "pending",
            "first_seen_model_version": "", "verified_by": "", "class": "",
        })
    # Exclusive creation also protects the input archive and manifests against
    # an accidental --out alias (including hard links).
    with open(out, "x", encoding="utf-8", newline="",
              opener=lambda path, flags: os.open(path, flags, 0o600)) as stream:
        writer = csv.DictWriter(stream, fieldnames=FIELDS, lineterminator="\n")
        writer.writeheader()
        writer.writerows(candidates)
    return {"export_rows": len(samples), "supplement_excluded_families": len(excluded),
            "candidate_rows": len(candidates),
            "candidate_families": len({r["capture_family_id"] for r in candidates})}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, required=True)
    parser.add_argument("--supplement-manifest", type=Path, action="append", required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--locked-permille", type=int, default=LOCKED_PERMILLE)
    args = parser.parse_args(argv)
    try:
        counts = carve(args.bundle, args.supplement_manifest, args.out, args.locked_permille)
    except (OSError, EOFError, tarfile.TarError, csv.Error, KeyError, TypeError, ValueError) as exc:
        parser.error(f"carve refused: {exc}")
    print(json.dumps(counts, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
