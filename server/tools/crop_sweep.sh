#!/usr/bin/env bash
# Run on the box. Stage server/*.py and tools/{paired_eval,crop_gap,vote_cv}.py
# under /plantvision/cropgap/ctx/server, alongside this script in tools/.
set -euo pipefail
umask 077
version=${1:-275}
threads=${2:-8}
[[ "$version" =~ ^27[56]$ && "$threads" =~ ^[1-9][0-9]*$ ]] || {
    echo 'Usage: crop_sweep.sh [275|276] [CPU budget, default 8]' >&2
    exit 2
}
root=/plantvision/cropgap
cd "$root"
mkdir -p ctx/out
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
export VECLIB_MAXIMUM_THREADS=1 OPENCV_FOR_THREADS_NUM=1 ONNX_INTRA_OP_THREADS=1
export KAGGLEHUB_CACHE="$root/cache/kagglehub"
py="$root/ctx/venv/bin/python"
if [[ ! -x "$py" ]]; then
    uv venv -q -p 3.12 "$root/ctx/venv"
fi
uv pip install --python "$py" -q onnxruntime numpy pillow opencv-python-headless
manifest="$root/manifest_v9_for275.csv"
test -s "$manifest"
if [[ "$version" == 275 ]]; then
    archive="$root/bundle275.tar"
    supp="$KAGGLEHUB_CACHE/datasets/maxayyt5/houseplant-disease-eval-supplement/versions/9"
    if [[ ! -d "$supp" ]]; then
        uv pip install --python "$py" -q kagglehub
        (
            set -a
            . "$HOME/.plantvision_env"
            set +a
            "$py" -c "import kagglehub; kagglehub.dataset_download('maxayyt5/houseplant-disease-eval-supplement/versions/9')"
        )
    fi
    mapfile -t manifests < <(find "$supp" -maxdepth 2 -name manifest.csv -type f)
    [[ ${#manifests[@]} == 1 ]] || { echo 'Need exactly one v9 manifest' >&2; exit 1; }
    tree=$(dirname "${manifests[0]}")
    filters=(--eval-through-version 2.7.5 --expected-rows 1487)
else
    run=${RUN276:-/plantvision/runs/2.7.6-default}
    shopt -s nullglob
    archives=("$run"/models/*.tar)
    mapfile -t holds < <(find "$run/data_v2" -maxdepth 3 -type d -name holdout)
    [[ ${#archives[@]} == 1 && ${#holds[@]} == 1 ]] || {
        echo 'Need a single completed run tar and holdout' >&2
        exit 1
    }
    archive=${archives[0]}
    tree=${holds[0]}
    # Only the run's own holdout. Use v9 for family IDs alone.
    filters=(--provenance '')
fi
# Never merge extractions or edit the run. The verified manifest keys the durable cache.
work=$(mktemp -d "$root/ctx/bundle.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
tar -xf "$archive" -C "$work"
mapfile -t bundles < <(find "$work" -name bundle_manifest.json -type f)
[[ ${#bundles[@]} == 1 ]] || { echo 'Need exactly one bundle' >&2; exit 1; }
bundle=$(dirname "${bundles[0]}")
"$py" -c 'import json, sys
if json.load(open(sys.argv[1]))["model_version"] != "2.7."+sys.argv[2][-1]:
    sys.exit("Unexpected bundle version")' "${bundles[0]}" "$version"
"$py" ctx/server/tools/crop_gap.py sweep --bundle "$bundle" --eval-dir "$tree" \
    --manifest "$manifest" --split-hint eval_ok "${filters[@]}" --cache ctx/cache \
    --workers "$threads" --threads 1 --margins 0 0.15 0.3 0.5 --boot 2000 --seed 275 \
    --out "ctx/out/grid$version.json" --md "ctx/out/grid$version.md"
