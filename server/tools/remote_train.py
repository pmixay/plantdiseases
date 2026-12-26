#!/usr/bin/env python3
"""remote_train: run the training notebook on a rented GPU box through its Jupyter server.

The notebook stays the only recipe. This tool copies it to the box, applies the
run's knob edits (the same exact-replacement format as the ML skill's
``nbtool.py edit``), executes it there with papermill as a detached process, and
brings the bundle back. Nothing trains on the machine this runs on.

Connection (environment, or ``--env-file`` with the same ``KEY=value`` lines):

    JUPYTER_URL        https://host:port/   (a pasted ``...?token=...`` link also works)
    JUPYTER_TOKEN      the server token, when the URL does not carry it
    JUPYTER_CA_BUNDLE  PEM file of the CA that signed the server's certificate
                       (vast.ai: the ``jvastai_root.cer`` it asks you to install).
    JUPYTER_PINNED_CERT  PEM file of the server's own certificate, for a box that
                       presents a self-signed one no CA vouches for. Only that exact
                       certificate is then accepted. Save it only after its SHA-256
                       fingerprint was confirmed on the box itself.
                       TLS is always verified; there is no insecure mode.

Run secrets (``KAGGLE_API_TOKEN`` required by the notebook, ``HF_TOKEN`` optional)
are read from the same place by ``secrets`` and written to an owner-only file on
the box; they are never passed on a command line or printed.

    remote_train.py status                      server, GPU, disk, runs
    remote_train.py setup                       install papermill; upload server/ code
    remote_train.py secrets                     push KAGGLE_API_TOKEN / HF_TOKEN to the box
    remote_train.py sh 'nvidia-smi'             run a shell command on the box
    remote_train.py put LOCAL REMOTE            upload a file (chunked)
    remote_train.py get REMOTE LOCAL            download a file (streamed)
    remote_train.py launch NAME [--edits E.py]  start a run in runs/NAME (detached)
    remote_train.py tail NAME [-n 40]           last lines of the run log + state
    remote_train.py wait NAME [--timeout S]     block until the run exits
    remote_train.py fetch NAME DIR              download the run's bundle tar and extract it
    remote_train.py stop NAME                   stop a run this tool started

Remote paths are relative to the work directory: ``plantvision/`` under the Jupyter
root, or ``REMOTE_TRAIN_WORKDIR`` (also relative to that root) when the box's main
disk is small, e.g. ``dev/shm/plantvision``. Runs live in ``runs/NAME`` there and
share the Hugging Face download cache in ``cache/``; each run has its own Kaggle cache.

Start the first run of a corpus alone and let it finish notebook §2 before adding
others: iNaturalist rate-limits an address that fetches for several runs at once,
and the notebook's source floors then stop every one of them.
A run's edits are stored beside it as ``edits.json`` so a bundle can always be
traced to the knobs that produced it.

Needs ``requests`` and ``websocket-client`` (dev-only; never imported by the server).
"""
from __future__ import annotations

import argparse
import base64
import io
import json
import os
import re
import runpy
import ssl
import subprocess
import sys
import tarfile
import time
import uuid
from pathlib import Path
from urllib.parse import parse_qs, quote, urlsplit

WORKDIR = (os.environ.get("REMOTE_TRAIN_WORKDIR") or "plantvision").strip("/")
SECRETS_FILE = ".plantvision_env"          # in the box's home directory, mode 0600
SECRET_NAMES = ("KAGGLE_API_TOKEN", "KAGGLE_USERNAME", "KAGGLE_KEY", "HF_TOKEN")
CHUNK = 8 * 1024 * 1024
RUN_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
REPO = Path(__file__).resolve().parents[2]
NOTEBOOK = REPO / "server" / "train_notebook.ipynb"

# The script a run executes. The notebook runs in its own directory, so its
# ``models/`` and ``data_v2/`` belong to that run alone.
RUN_SH = """#!/bin/bash
cd "$(dirname "$0")" || exit 97
set -a
[ -f "$HOME/{secrets}" ] && . "$HOME/{secrets}"
set +a
# Downloads stay off the home directory (the box's main disk can be small).
# Hugging Face's cache is shared between runs: it locks each file. Kaggle's is
# per run: two runs filling one kagglehub cache at once corrupted each other's
# archives (checksum failures that silently dropped the supplement).
export KAGGLEHUB_CACHE="$PWD/cache/kagglehub" HF_HOME="$PWD/../../cache/huggingface"
# Cap the CPU thread pools. On a many-core box every process otherwise opens one
# thread per core in each pool, and a few parallel runs exhaust the container's
# task limit ("can't start new thread", a dead kernel) long before the CPU is busy.
export OMP_NUM_THREADS={threads} MKL_NUM_THREADS={threads} OPENBLAS_NUM_THREADS={threads} \
    NUMEXPR_NUM_THREADS={threads} VECLIB_MAXIMUM_THREADS={threads}
echo $$ > pid
date -u +%Y-%m-%dT%H:%M:%SZ > started_at
"{python}" -m papermill train_notebook.ipynb executed.ipynb -k "{kernel}" \\
    --log-output --no-progress-bar --request-save-on-cell-execute > run.log 2>&1
echo $? > exit_code
date -u +%Y-%m-%dT%H:%M:%SZ > finished_at
"""


# ── configuration ────────────────────────────────────────────────────────────

def load_env_file(path: Path | None) -> dict[str, str]:
    """``KEY=value`` lines; blank lines and ``#`` comments skipped; quotes stripped."""
    out: dict[str, str] = {}
    if path is None:
        return out
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        out[key.strip()] = value
    return out


def resolve_connection(env: dict[str, str]) -> tuple[str, str, str | None, str | None]:
    """``(base_url, token, ca_bundle, pinned_cert)`` from the settings; exits with the fix when unusable."""
    url = (env.get("JUPYTER_URL") or "").strip()
    if not url:
        sys.exit("JUPYTER_URL is not set (environment or --env-file)")
    parts = urlsplit(url)
    if parts.scheme not in ("http", "https") or not parts.netloc:
        sys.exit("JUPYTER_URL must look like https://host:port/")
    token = (env.get("JUPYTER_TOKEN") or "").strip() or (
        parse_qs(parts.query).get("token") or [""])[0]
    if not token:
        sys.exit("no Jupyter token: set JUPYTER_TOKEN or keep ?token=... in JUPYTER_URL")
    path = parts.path.rstrip("/")
    for tail in ("/lab", "/tree"):
        if path.endswith(tail):
            path = path[: -len(tail)]
    ca = (env.get("JUPYTER_CA_BUNDLE") or "").strip() or None
    if ca and not Path(ca).is_file():
        sys.exit(f"JUPYTER_CA_BUNDLE points at {ca}, which is not a file")
    if parts.scheme == "http" and parts.hostname not in ("localhost", "127.0.0.1"):
        sys.exit("refusing a plain-http Jupyter server on another host: the token "
                 "and the run secrets would cross the network unencrypted")
    pinned = (env.get("JUPYTER_PINNED_CERT") or "").strip() or None
    if pinned and not Path(pinned).is_file():
        sys.exit(f"JUPYTER_PINNED_CERT points at {pinned}, which is not a file")
    if pinned and ca:
        sys.exit("set JUPYTER_CA_BUNDLE or JUPYTER_PINNED_CERT, not both")
    return f"{parts.scheme}://{parts.netloc}{path}", token, ca, pinned


def cert_sha256(pem_path: str) -> str:
    """Hex SHA-256 of the DER certificate in a PEM file."""
    import hashlib
    return hashlib.sha256(ssl.PEM_cert_to_DER_cert(
        Path(pem_path).read_text(encoding="ascii"))).hexdigest()


def ca_bundle_as_pem(path: str) -> str:
    """Path of a PEM copy of ``path``. vast.ai hands its CA out as ``.cer``,
    which may be DER; ``requests`` and ``ssl`` want PEM."""
    data = Path(path).read_bytes()
    if b"-----BEGIN CERTIFICATE-----" in data:
        return path
    pem = Path(path).with_suffix(".pem")
    pem.write_text(ssl.DER_cert_to_PEM_cert(data), encoding="ascii")
    return str(pem)


# ── the Jupyter client ───────────────────────────────────────────────────────

class RemoteError(RuntimeError):
    pass


class Jupyter:
    def __init__(self, base: str, token: str, ca: str | None = None,
                 pinned: str | None = None) -> None:
        import requests
        from requests.adapters import HTTPAdapter

        self.base, self.token = base, token
        self.ca = ca_bundle_as_pem(ca) if ca else None
        self.pinned = pinned
        self.http = requests.Session()
        self.http.headers["Authorization"] = f"token {token}"
        if self.ca:
            self.http.verify = self.ca
        if pinned:
            fingerprint = cert_sha256(pinned)

            # The pinned certificate is the only trust anchor (a self-signed
            # certificate anchors itself), and urllib3 also compares the peer
            # certificate's digest. Its name is not the box's address, so the
            # hostname comparison alone is replaced by that digest check.
            self.http.verify = pinned

            class _Pinned(HTTPAdapter):
                def init_poolmanager(self, *a, **kw):
                    kw.update(assert_fingerprint=fingerprint, assert_hostname=False)
                    return super().init_poolmanager(*a, **kw)

                def build_connection_pool_key_attributes(self, request, verify, cert=None):
                    host, pool = super().build_connection_pool_key_attributes(
                        request, verify, cert)
                    pool.update(assert_fingerprint=fingerprint, assert_hostname=False)
                    return host, pool

            self.http.mount("https://", _Pinned())
        self._kernel: str | None = None

    # REST ------------------------------------------------------------------
    def _url(self, path: str) -> str:
        return f"{self.base}/{path.lstrip('/')}"

    def request(self, method: str, path: str, **kw):
        kw.setdefault("timeout", 60)
        r = self.http.request(method, self._url(path), **kw)
        if r.status_code >= 400:
            raise RemoteError(f"{method} {path} -> HTTP {r.status_code}: {r.text[:300]}")
        return r

    def status(self) -> dict:
        return self.request("GET", "api/status").json()

    # kernel ----------------------------------------------------------------
    def kernel(self) -> str:
        if self._kernel is None:
            self._kernel = self.request(
                "POST", "api/kernels", json={"name": "python3"}).json()["id"]
        return self._kernel

    def close(self) -> None:
        if self._kernel is not None:
            try:
                self.request("DELETE", f"api/kernels/{self._kernel}")
            except Exception:  # noqa: BLE001 - best effort on the way out
                pass
            self._kernel = None

    def execute(self, code: str, timeout: float = 600, echo: bool = False) -> str:
        """Run ``code`` in the kernel; return its stdout/stderr. Raises on a Python error."""
        import websocket

        ws_url = (self.base.replace("http", "ws", 1)
                  + f"/api/kernels/{self.kernel()}/channels")
        sslopt: dict = {"ca_certs": self.ca} if self.ca else {}
        if self.pinned:
            # The pinned certificate is the only trust anchor, so the handshake
            # succeeds for that certificate alone; its name is not the box's address.
            sslopt = {"ca_certs": self.pinned, "check_hostname": False}
        ws = websocket.create_connection(
            ws_url, header=[f"Authorization: token {self.token}"],
            sslopt=sslopt, timeout=30)
        msg_id = uuid.uuid4().hex
        try:
            ws.send(json.dumps({
                "header": {"msg_id": msg_id, "username": "remote_train", "session": uuid.uuid4().hex,
                           "msg_type": "execute_request", "version": "5.3"},
                "parent_header": {}, "metadata": {}, "channel": "shell",
                "content": {"code": code, "silent": False, "store_history": False,
                            "user_expressions": {}, "allow_stdin": False, "stop_on_error": True},
            }))
            out: list[str] = []
            deadline = time.time() + timeout
            while True:
                if time.time() > deadline:
                    raise RemoteError(f"remote code still running after {timeout:.0f}s")
                ws.settimeout(max(1.0, min(30.0, deadline - time.time())))
                try:
                    raw = ws.recv()
                except websocket.WebSocketTimeoutException:
                    continue
                if not isinstance(raw, str):
                    continue
                msg = json.loads(raw)
                if msg.get("parent_header", {}).get("msg_id") != msg_id:
                    continue
                kind, content = msg["msg_type"], msg["content"]
                if kind == "stream":
                    out.append(content["text"])
                    if echo:
                        sys.stdout.write(content["text"])
                        sys.stdout.flush()
                elif kind in ("execute_result", "display_data"):
                    out.append(str(content["data"].get("text/plain", "")) + "\n")
                elif kind == "error":
                    tb = re.sub(r"\x1b\[[0-9;]*m", "", "\n".join(content.get("traceback", [])))
                    raise RemoteError(f"{content.get('ename')}: {content.get('evalue')}\n{tb}")
                elif kind == "status" and content.get("execution_state") == "idle":
                    return "".join(out)
        finally:
            ws.close()

    def call(self, func_src: str, *args, timeout: float = 600):
        """Define the function in ``func_src`` remotely, call it with JSON ``args``,
        return its JSON result. Arguments travel as data, never as code."""
        name = re.search(r"def (\w+)\(", func_src).group(1)  # type: ignore[union-attr]
        blob = base64.b64encode(json.dumps(args).encode()).decode()
        code = (f"{func_src}\nimport json as _j, base64 as _b\n"
                f"print('\\x02' + _j.dumps({name}(*_j.loads(_b.b64decode('{blob}')))) + '\\x03')")
        out = self.execute(code, timeout=timeout)
        m = re.search(r"\x02(.*)\x03", out, re.S)
        if not m:
            raise RemoteError(f"remote call {name} returned nothing: {out[-300:]}")
        return json.loads(m.group(1))

    def sh(self, command: str, timeout: float = 600, echo: bool = False) -> tuple[int, str]:
        code = ("import subprocess as _s, sys as _y\n"
                f"_p = _s.Popen({command!r}, shell=True, executable='/bin/bash', "
                f"cwd=_WORK, stdout=_s.PIPE, stderr=_s.STDOUT, text=True)\n"
                "for _l in _p.stdout:\n    print(_l, end='')\n"
                "print('\\x02%d\\x03' % _p.wait())")
        out = self.execute(_WORK_PRELUDE + code, timeout=timeout, echo=echo)
        m = re.search(r"\x02(-?\d+)\x03\s*$", out)
        if not m:
            raise RemoteError(f"no exit status from: {command}")
        return int(m.group(1)), out[: m.start()]

    # files -----------------------------------------------------------------
    def mkdirs(self, remote_dir: str) -> None:
        self.call(_MKDIRS, remote_dir)

    def put(self, local: Path, remote: str) -> None:
        """Upload through the contents API in base64 chunks (``remote`` under WORKDIR)."""
        self.mkdirs(str(Path(remote).parent))
        api = "api/contents/" + quote(f"{WORKDIR}/{remote}")
        size = local.stat().st_size
        with local.open("rb") as fh:
            n = 0
            while True:
                block = fh.read(CHUNK)
                n += 1
                last = fh.tell() >= size
                body = {"type": "file", "format": "base64",
                        "content": base64.b64encode(block).decode()}
                if not (n == 1 and last):
                    body["chunk"] = -1 if last else n
                self.request("PUT", api, json=body, timeout=600)
                if last:
                    break

    def get(self, remote: str, local: Path) -> int:
        local.parent.mkdir(parents=True, exist_ok=True)
        r = self.request("GET", "files/" + quote(f"{WORKDIR}/{remote}"),
                         stream=True, timeout=600)
        tmp = local.with_name(local.name + ".part")
        n = 0
        with tmp.open("wb") as fh:
            for block in r.iter_content(1 << 20):
                fh.write(block)
                n += len(block)
        tmp.replace(local)
        return n


# Code that runs on the box. Each is a plain function taking JSON arguments.
_WORK_PRELUDE = (
    "import os as _o\n"
    "_ROOT = globals().get('_ROOT') or _o.getcwd()\n"   # the kernel starts in the Jupyter root
    f"_WORK = _o.path.join(_ROOT, {WORKDIR!r})\n"
    "_o.makedirs(_WORK, exist_ok=True)\n")

_MKDIRS = _WORK_PRELUDE + """
def _mkdirs(rel):
    import os
    os.makedirs(os.path.join(_WORK, rel), exist_ok=True)
    return True
"""

_WRITE_SECRETS = """
def _write_secrets(name, values):
    import os
    path = os.path.join(os.path.expanduser('~'), name)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w') as fh:
        for key, value in sorted(values.items()):
            fh.write("%s='%s'\\n" % (key, value.replace("'", "'\\\\''")))
    os.chmod(path, 0o600)
    return sorted(values)
"""

_LAUNCH = _WORK_PRELUDE + """
def _launch(name, rerun):
    import os, subprocess
    run = os.path.join(_WORK, 'runs', name)
    script = os.path.join(run, 'run.sh')
    # One launch per run directory: mkdir is atomic, so of two launches that both
    # saw a free name only one gets here. Two notebooks in one directory would
    # share data_v2/ and models/.
    lock = os.path.join(run, '.launched')
    try:
        os.mkdir(lock)
    except FileExistsError:
        if not rerun:
            return None
    os.chmod(script, 0o700)
    for stale in ('exit_code', 'finished_at', 'pid'):
        try:
            os.remove(os.path.join(run, stale))
        except FileNotFoundError:
            pass
    subprocess.Popen(['/bin/bash', script], cwd=run, start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL)
    return run
"""

_RUN_STATE = _WORK_PRELUDE + """
def _run_state(name, tail):
    import os, glob, collections
    run = os.path.join(_WORK, 'runs', name)
    def read(n):
        try:
            with open(os.path.join(run, n)) as fh:
                return fh.read().strip()
        except OSError:
            return None
    pid, code = read('pid'), read('exit_code')
    alive = bool(pid) and os.path.exists('/proc/%s' % pid)
    state = ('missing' if not os.path.isdir(run) else 'finished' if code is not None
             else 'running' if alive else 'died' if pid else 'not started')
    lines = []
    try:
        with open(os.path.join(run, 'run.log'), errors='replace') as fh:
            lines = list(collections.deque(fh, maxlen=tail))
    except OSError:
        pass
    return {'state': state, 'exit_code': None if code is None else int(code),
            'started_at': read('started_at'), 'finished_at': read('finished_at'),
            'bundles': sorted(os.path.basename(p) for p in
                              glob.glob(os.path.join(run, 'models', 'plantvision_*.tar'))),
            'log_tail': ''.join(lines)}
"""

_STOP = _WORK_PRELUDE + """
def _stop(name):
    import os, signal
    try:
        with open(os.path.join(_WORK, 'runs', name, 'pid')) as fh:
            pid = int(fh.read().strip())
    except (OSError, ValueError):
        return 'no pid file'
    try:
        os.killpg(os.getpgid(pid), signal.SIGTERM)
    except ProcessLookupError:
        return 'not running'
    return 'sent SIGTERM to the process group of %d' % pid
"""

_LIST_RUNS = _WORK_PRELUDE + """
def _list_runs():
    import os
    root = os.path.join(_WORK, 'runs')
    return sorted(os.listdir(root)) if os.path.isdir(root) else []
"""


# ── building a run ───────────────────────────────────────────────────────────

def _cell_source(cell: dict) -> str:
    src = cell.get("source", "")
    return "".join(src) if isinstance(src, list) else src


def _split_lines(src: str) -> list[str]:
    parts = src.split("\n")
    lines = [ln + "\n" for ln in parts[:-1]]
    if parts[-1]:
        lines.append(parts[-1])
    return lines


def apply_edits(nb: dict, edits: list) -> dict:
    """Apply ``[(cell_index, old, new), ...]`` to a notebook dict, all or nothing.
    Each ``old`` must occur exactly once in its cell (the ``nbtool.py edit`` rule)."""
    out = json.loads(json.dumps(nb))
    problems = []
    for n, (ci, old, new) in enumerate(edits):
        cell = out["cells"][ci]
        src = _cell_source(cell)
        if cell["cell_type"] != "code":
            problems.append(f"edit {n}: cell {ci} is not a code cell")
        elif src.count(old) != 1:
            problems.append(f"edit {n} (cell {ci}): {src.count(old)} matches for {old[:70]!r}")
        else:
            cell["source"] = _split_lines(src.replace(old, new))
    if problems:
        raise ValueError("; ".join(problems))
    return out


def build_run_notebook(notebook: Path, edits_file: Path | None) -> tuple[str, list]:
    nb = json.loads(notebook.read_text(encoding="utf-8"))
    edits = [list(e) for e in runpy.run_path(str(edits_file))["EDITS"]] if edits_file else []
    return json.dumps(apply_edits(nb, edits), indent=1, ensure_ascii=False) + "\n", edits


def server_code_tar() -> bytes:
    """The committed ``server/`` Python the eval tools need, from git (no local
    databases, logs, config or model files can ride along)."""
    names = subprocess.run(
        ["git", "-C", str(REPO), "ls-files", "-z", "--", "server/*.py", "server/tools/*.py"],
        check=True, capture_output=True).stdout.decode().split("\0")
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        for name in sorted(n for n in names if n and "/tests/" not in n and "/admin_" not in n):
            tar.add(REPO / name, arcname=name)
    return buf.getvalue()


# ── commands ─────────────────────────────────────────────────────────────────

def _run_name(name: str) -> str:
    if not RUN_NAME_RE.match(name):
        sys.exit("run name: letters, digits, '.', '_' and '-' only, up to 64 characters")
    return name


def cmd_status(j: Jupyter, _args) -> None:
    print(f"jupyter: {j.status()}")
    _code, out = j.sh(
        "nvidia-smi --query-gpu=name,memory.total,memory.used,utilization.gpu "
        "--format=csv,noheader; nproc; free -g | sed -n 2p; df -h . | tail -1; "
        # The container's task limit, not its core count, bounds parallel runs.
        "for d in /sys/fs/cgroup /sys/fs/cgroup/pids; do [ -r $d/pids.max ] && "
        "echo \"tasks: $(cat $d/pids.current) of $(cat $d/pids.max)\" && break; done")
    print(out.rstrip())
    for name in j.call(_LIST_RUNS):
        st = j.call(_RUN_STATE, name, 0)
        print(f"run {name}: {st['state']} exit={st['exit_code']} "
              f"started={st['started_at']} finished={st['finished_at']} bundles={st['bundles']}")


def cmd_setup(j: Jupyter, _args) -> None:
    py = j.call(_KERNEL_PYTHON)
    code, out = j.sh(f"{py} -m pip install -q papermill ipykernel 2>&1 | tail -3",
                     timeout=900)
    if code:
        sys.exit(f"pip install failed on the box:\n{out}")
    tmp = Path(os.environ.get("TMPDIR", "/tmp")) / f"remote_train_{uuid.uuid4().hex}.tgz"
    try:
        tmp.write_bytes(server_code_tar())
        j.put(tmp, "repo/server_code.tgz")
    finally:
        tmp.unlink(missing_ok=True)
    code, out = j.sh("cd repo && rm -rf server && tar xzf server_code.tgz && "
                     "ls server/tools | tr '\\n' ' '")
    if code:
        sys.exit(f"could not unpack the server code on the box:\n{out}")
    print(f"box ready; repo/server/tools: {out.strip()}")


_KERNEL_PYTHON = """
def _kernel_python():
    import sys
    return sys.executable
"""


def cmd_secrets(j: Jupyter, args) -> None:
    values = {k: args.env[k] for k in SECRET_NAMES if args.env.get(k)}
    if not (values.get("KAGGLE_API_TOKEN")
            or (values.get("KAGGLE_USERNAME") and values.get("KAGGLE_KEY"))):
        sys.exit("no Kaggle credential found locally: set KAGGLE_API_TOKEN (or "
                 "KAGGLE_USERNAME and KAGGLE_KEY) in the environment or the env file")
    print(f"wrote ~/{SECRETS_FILE} on the box (mode 0600) with: "
          f"{', '.join(j.call(_WRITE_SECRETS, SECRETS_FILE, values))}")


def cmd_sh(j: Jupyter, args) -> None:
    code, _out = j.sh(args.command, timeout=args.timeout, echo=True)
    if code:
        sys.exit(code)


def cmd_put(j: Jupyter, args) -> None:
    j.put(Path(args.local), args.remote)
    print(f"uploaded {args.local} -> {WORKDIR}/{args.remote}")


def cmd_get(j: Jupyter, args) -> None:
    n = j.get(args.remote, Path(args.local))
    print(f"downloaded {WORKDIR}/{args.remote} -> {args.local} ({n / 1e6:.1f} MB)")


def cmd_launch(j: Jupyter, args) -> None:
    name = _run_name(args.name)
    state = j.call(_RUN_STATE, name, 0)["state"]
    if state == "running":
        sys.exit(f"run {name} is already running")
    if state != "missing" and not args.rerun:
        sys.exit(f"runs/{name} exists ({state}); pick another name or pass --rerun")
    text, edits = build_run_notebook(Path(args.notebook), Path(args.edits) if args.edits else None)
    # Provenance of the notebook actually sent, which may live in another checkout.
    nb_path = Path(args.notebook).resolve()
    commit = subprocess.run(["git", "-C", str(nb_path.parent), "rev-parse", "HEAD"],
                            capture_output=True, text=True).stdout.strip()
    dirty = bool(subprocess.run(
        ["git", "-C", str(nb_path.parent), "status", "--porcelain", "--", nb_path.name],
        capture_output=True, text=True).stdout.strip())
    py = j.call(_KERNEL_PYTHON)
    scratch = Path(os.environ.get("TMPDIR", "/tmp")) / f"remote_train_{uuid.uuid4().hex}"
    scratch.mkdir()
    try:
        files = {
            "train_notebook.ipynb": text,
            "edits.json": json.dumps({"name": name, "edits": edits, "repo_commit": commit,
                                      "notebook_uncommitted_changes": dirty}, indent=1),
            "run.sh": RUN_SH.format(secrets=SECRETS_FILE, python=py, kernel=args.kernel,
                                    threads=args.threads),
        }
        for fname, body in files.items():
            (scratch / fname).write_text(body, encoding="utf-8")
            j.put(scratch / fname, f"runs/{name}/{fname}")
    finally:
        for f in scratch.iterdir():
            f.unlink()
        scratch.rmdir()
    started = j.call(_LAUNCH, name, bool(args.rerun))
    if started is None:
        sys.exit(f"run {name} was launched by someone else a moment ago; nothing started")
    print(f"started {started}  ({len(edits)} edit(s), repo {commit[:10]}"
          f"{', notebook has uncommitted changes' if dirty else ''})")


def cmd_tail(j: Jupyter, args) -> None:
    st = j.call(_RUN_STATE, _run_name(args.name), args.n)
    print(st.pop("log_tail").rstrip())
    print(f"--- {args.name}: {st}")


def cmd_wait(j: Jupyter, args) -> None:
    deadline = time.time() + args.timeout
    while True:
        st = j.call(_RUN_STATE, _run_name(args.name), 3)
        if st["state"] != "running":
            print(st.pop("log_tail").rstrip())
            print(f"--- {args.name}: {st}")
            sys.exit(0 if st["exit_code"] == 0 else 1)
        if time.time() > deadline:
            print(f"--- {args.name}: still running after {args.timeout:.0f}s")
            sys.exit(2)
        time.sleep(args.poll)


def cmd_fetch(j: Jupyter, args) -> None:
    name = _run_name(args.name)
    st = j.call(_RUN_STATE, name, 0)
    if st["exit_code"] != 0 or len(st["bundles"]) != 1:
        sys.exit(f"run {name} has no single finished bundle: {st}")
    dest = Path(args.dest)
    tar_path = dest / st["bundles"][0]
    n = j.get(f"runs/{name}/models/{st['bundles'][0]}", tar_path)
    out = dest / name
    out.mkdir(parents=True, exist_ok=True)
    with tarfile.open(tar_path) as tar:
        tar.extractall(out, filter="data")
    for extra in ("edits.json", "run.log"):
        j.get(f"runs/{name}/{extra}", out / "analysis" / extra)
    print(f"{tar_path} ({n / 1e6:.1f} MB) extracted to {out}; "
          f"check it: python server/tools/verify_bundle.py {out}")


def cmd_stop(j: Jupyter, args) -> None:
    print(j.call(_STOP, _run_name(args.name)))


def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env-file", type=Path, default=None,
                    help="KEY=value file with the connection and run secrets "
                         "(default: $REMOTE_TRAIN_ENV when set)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status").set_defaults(fn=cmd_status)
    sub.add_parser("setup").set_defaults(fn=cmd_setup)
    sub.add_parser("secrets").set_defaults(fn=cmd_secrets)
    p = sub.add_parser("sh")
    p.add_argument("command")
    p.add_argument("--timeout", type=float, default=600)
    p.set_defaults(fn=cmd_sh)
    p = sub.add_parser("put")
    p.add_argument("local")
    p.add_argument("remote")
    p.set_defaults(fn=cmd_put)
    p = sub.add_parser("get")
    p.add_argument("remote")
    p.add_argument("local")
    p.set_defaults(fn=cmd_get)
    p = sub.add_parser("launch")
    p.add_argument("name")
    p.add_argument("--edits", help="EDITS.py: EDITS = [(cell_index, old, new), ...]")
    p.add_argument("--notebook", default=str(NOTEBOOK))
    p.add_argument("--kernel", default="python3")
    p.add_argument("--rerun", action="store_true", help="reuse an existing run directory")
    p.add_argument("--threads", type=int, default=16,
                   help="CPU threads per numeric pool in the run (default 16)")
    p.set_defaults(fn=cmd_launch)
    p = sub.add_parser("tail")
    p.add_argument("name")
    p.add_argument("-n", type=int, default=40)
    p.set_defaults(fn=cmd_tail)
    p = sub.add_parser("wait")
    p.add_argument("name")
    p.add_argument("--timeout", type=float, default=3 * 3600)
    p.add_argument("--poll", type=float, default=60)
    p.set_defaults(fn=cmd_wait)
    p = sub.add_parser("fetch")
    p.add_argument("name")
    p.add_argument("dest")
    p.set_defaults(fn=cmd_fetch)
    p = sub.add_parser("stop")
    p.add_argument("name")
    p.set_defaults(fn=cmd_stop)
    args = ap.parse_args(argv)

    env_file = args.env_file or (Path(os.environ["REMOTE_TRAIN_ENV"])
                                 if os.environ.get("REMOTE_TRAIN_ENV") else None)
    args.env = {**load_env_file(env_file), **{k: v for k, v in os.environ.items() if v}}
    global WORKDIR, _WORK_PRELUDE, _MKDIRS, _LAUNCH, _RUN_STATE, _STOP, _LIST_RUNS
    workdir = (args.env.get("REMOTE_TRAIN_WORKDIR") or WORKDIR).strip("/")
    if workdir != WORKDIR:
        if ".." in Path(workdir).parts:
            sys.exit("REMOTE_TRAIN_WORKDIR must not contain '..'")
        old, new = repr(WORKDIR), repr(workdir)
        _WORK_PRELUDE, _MKDIRS, _LAUNCH, _RUN_STATE, _STOP, _LIST_RUNS = (
            src.replace(f"_o.path.join(_ROOT, {old})", f"_o.path.join(_ROOT, {new})")
            for src in (_WORK_PRELUDE, _MKDIRS, _LAUNCH, _RUN_STATE, _STOP, _LIST_RUNS))
        WORKDIR = workdir
    j = Jupyter(*resolve_connection(args.env))
    try:
        args.fn(j, args)
    except RemoteError as exc:
        sys.exit(f"remote error: {exc}")
    finally:
        j.close()


if __name__ == "__main__":
    main()
