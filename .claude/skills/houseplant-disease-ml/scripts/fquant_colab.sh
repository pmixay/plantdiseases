#!/usr/bin/env bash
# Run from the private Colab package. One CPU experiment at a time.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
export CUDA_VISIBLE_DEVICES="" PYTHONDONTWRITEBYTECODE=1 PYTHONHASHSEED=0
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
export ONNX_INTRA_OP_THREADS=4
PY=${FQUANT_PYTHON:-/content/pvenv/bin/python}
VAL=${VAL:-/content/corpus/s1/corpus/classification/val}
OUT=${OUT:-/content/fquant-results}
BUNDLE=${BUNDLE:-/content/f336/models}
if (( $# == 0 )); then set -- screen; fi
# Pin before importing numerical libraries. Spawned workers inherit priority and affinity.
exec "$PY" -c '
import os, sys
from importlib.metadata import version
if os.nice(0) < 10:
    os.setpriority(os.PRIO_PROCESS, 0, 10)
cpus = sorted(os.sched_getaffinity(0))[-4:]
os.sched_setaffinity(0, cpus)
if version("onnxruntime") != "1.32.0":
    sys.exit("Use the designated ORT 1.32.0 CPU venv")
print("CPU affinity", cpus, "nice", os.nice(0), flush=True)
if len(cpus) < 4:
    print("Warning: fewer than four available CPUs, do not interpret thread scaling", flush=True)
os.execv(sys.executable, [sys.executable, "-u", "int8_sweep.py", *sys.argv[1:]])
' --bundle "$BUNDLE" --val "$VAL" --out "$OUT" "$@"
