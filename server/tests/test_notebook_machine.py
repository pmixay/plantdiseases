"""The notebook runs on a rented GPU container, not on a hosted notebook service.

§1 reads what the container really has (usable cores, the cgroup memory limit,
``/dev/shm``, free disk), sizes the DataLoader worker pools from it and stops
early when shared memory or the disk cannot carry a run. Credentials come from
the kernel's environment, with a hidden prompt as the fallback; nothing writes
a token to disk.

The blocks are executed here for real, against canned ``/proc`` and cgroup
files: no GPU, no torch and no container are needed.
"""

from __future__ import annotations

import builtins
import json
import types
from pathlib import Path

import pytest

NB_PATH = Path(__file__).resolve().parents[1] / "train_notebook.ipynb"
GIB = 2**30


def _cells(kind: str | None = None) -> list[str]:
    nb = json.loads(NB_PATH.read_text(encoding="utf-8"))
    return ["".join(c.get("source", [])) for c in nb["cells"]
            if kind is None or c["cell_type"] == kind]


def _setup_cell() -> str:
    matches = [c for c in _cells("code") if c.startswith("# §1 ")]
    assert matches, "no code cell opens with '# §1 '"
    return matches[0]


def _between(src: str, start: str, end: str) -> str:
    a = src.index(start)
    return src[a:src.index(end, a)]


# ── Machine preflight: definitions ───────────────────────────────


def _machine_ns(files: dict[str, str], *, affinity: int = 64, host_cpus: int = 64,
                shm_free_gb: float | None = 16.0, disk_free_gb: float = 80.0,
                vram_gb: float = 24.0, family: dict | None = None) -> dict:
    """Execute the preflight's definitions with a canned machine behind them."""
    fake_os = types.SimpleNamespace(
        sched_getaffinity=lambda _pid: set(range(affinity)),
        cpu_count=lambda: host_cpus,
    )

    def disk_usage(path):
        if str(path) == "/dev/shm":
            if shm_free_gb is None:
                raise FileNotFoundError(path)
            return types.SimpleNamespace(free=int(shm_free_gb * GIB))
        return types.SimpleNamespace(free=int(disk_free_gb * GIB))

    fake_torch = types.SimpleNamespace(cuda=types.SimpleNamespace(
        get_device_properties=lambda _i: types.SimpleNamespace(total_memory=int(vram_gb * GIB))))
    ns = {"os": fake_os, "shutil": types.SimpleNamespace(disk_usage=disk_usage),
          "Path": Path, "torch": fake_torch,
          "FAMILY_CONFIG": family or {"img_size": 224, "distill": True}}
    block = _between(_setup_cell(), "# ── Machine preflight", "MACHINE = probe_machine(DATA_WORKERS)")
    exec(compile(block, "train_notebook §1 machine preflight", "exec"), ns)  # noqa: S102
    ns["_read_text"] = lambda path: files.get(str(path))
    return ns


@pytest.mark.parametrize(("img", "distill", "per_worker"), [
    (224, False, 0.32), (224, True, 0.32),   # the floor: 224 px runs keep their worker count
    (336, False, 0.35), (336, True, 0.50),   # training batch; student + teacher pair
])
def test_shared_memory_per_worker_follows_the_input_size(img, distill, per_worker):
    ns = _machine_ns({}, family={"img_size": img, "distill": distill})
    assert ns["SHM_GB_PER_WORKER"] == per_worker


def _meminfo(total_gb: float, available_gb: float) -> str:
    return (f"MemTotal:       {int(total_gb * GIB / 1024)} kB\n"
            f"MemFree:        1 kB\n"
            f"MemAvailable:   {int(available_gb * GIB / 1024)} kB\n")


def test_cpu_count_is_the_containers_share_not_the_hosts():
    # 64 host cores visible, a quota of 16: os.cpu_count() would size for 64.
    ns = _machine_ns({"/sys/fs/cgroup/cpu.max": "1600000 100000\n"})
    assert ns["machine_cpu_count"]() == 16
    # No quota ('max'): the affinity mask is the answer.
    ns = _machine_ns({"/sys/fs/cgroup/cpu.max": "max 100000\n"}, affinity=24)
    assert ns["machine_cpu_count"]() == 24
    # cgroup v1 files.
    ns = _machine_ns({"/sys/fs/cgroup/cpu/cpu.cfs_quota_us": "800000\n",
                      "/sys/fs/cgroup/cpu/cpu.cfs_period_us": "100000\n"})
    assert ns["machine_cpu_count"]() == 8
    ns = _machine_ns({"/sys/fs/cgroup/cpu/cpu.cfs_quota_us": "-1\n",
                      "/sys/fs/cgroup/cpu/cpu.cfs_period_us": "100000\n"}, affinity=12)
    assert ns["machine_cpu_count"]() == 12
    # Nothing readable at all: still a usable number.
    assert _machine_ns({}, affinity=6)["machine_cpu_count"]() == 6


def test_ram_is_the_cgroup_limit_when_one_is_set():
    host = _meminfo(total_gb=256, available_gb=200)
    # cgroup v2 limit of 32 GiB on a 256 GiB host.
    ns = _machine_ns({"/proc/meminfo": host,
                      "/sys/fs/cgroup/memory.max": f"{32 * GIB}\n",
                      "/sys/fs/cgroup/memory.current": f"{5 * GIB}\n"})
    assert ns["machine_ram_gb"]() == pytest.approx(32)
    assert ns["machine_ram_gb"](available=True) == pytest.approx(27)
    # A visible limit and unreadable usage cannot justify a shared RGB cache.
    ns = _machine_ns({"/proc/meminfo": host,
                      "/sys/fs/cgroup/memory.max": f"{12 * GIB}\n"})
    assert ns["machine_ram_gb"]() == 12
    assert ns["machine_ram_gb"](available=True) is None
    # No limit: the host's own figures.
    ns = _machine_ns({"/proc/meminfo": host, "/sys/fs/cgroup/memory.max": "max\n"})
    assert ns["machine_ram_gb"]() == pytest.approx(256, rel=1e-3)
    assert ns["machine_ram_gb"](available=True) == pytest.approx(200, rel=1e-3)
    # cgroup v1 spells "no limit" as a number larger than the machine.
    ns = _machine_ns({"/proc/meminfo": host,
                      "/sys/fs/cgroup/memory/memory.limit_in_bytes": "9223372036854771712\n"})
    assert ns["machine_ram_gb"]() == pytest.approx(256, rel=1e-3)
    # cgroup v1 with a real limit.
    ns = _machine_ns({"/proc/meminfo": host,
                      "/sys/fs/cgroup/memory/memory.limit_in_bytes": f"{48 * GIB}\n",
                      "/sys/fs/cgroup/memory/memory.usage_in_bytes": f"{8 * GIB}\n"})
    assert ns["machine_ram_gb"]() == pytest.approx(48)
    assert ns["machine_ram_gb"](available=True) == pytest.approx(40)
    # Nothing readable: unknown, not a guess.
    assert _machine_ns({})["machine_ram_gb"]() is None


@pytest.mark.parametrize(
    ("cpu", "ram_gb", "shm_gb", "main", "ceiling", "limited_by"),
    [
        # The target: 4090/5090 box, 32 GB RAM, roomy /dev/shm. 12 workers, as sized before.
        (32, 32, 16, 12, 16, []),
        # 12 vCPUs is what the recipe was first run on: 6 workers there.
        (12, 83, 40, 6, 12, []),
        # Few cores: half of them, and no limit is blamed.
        (8, 32, 16, 4, 8, []),
        # 16 GB RAM caps the pools below what the cores would allow.
        (32, 16, 16, 8, 8, ["RAM"]),
        # 2 GB of shared memory carries 5 workers.
        (32, 32, 2, 5, 5, ["/dev/shm"]),
        # Unknown RAM and /dev/shm (not Linux): cores alone decide.
        (16, None, None, 8, 16, []),
    ],
)
def test_worker_plan(cpu, ram_gb, shm_gb, main, ceiling, limited_by):
    ns = _machine_ns({})
    assert ns["plan_data_workers"](cpu, ram_gb, shm_gb) == (main, ceiling, limited_by)


def test_worker_plan_on_dockers_default_shared_memory_leaves_no_workers():
    """64 MB of /dev/shm holds no batch at all: the plan says so, and the
    preflight turns that into an error instead of a Bus error in §3."""
    main, ceiling, limited_by = _machine_ns({})["plan_data_workers"](32, 32, 0.0625)
    assert (main, ceiling) == (0, 0)
    assert limited_by == ["/dev/shm"]


def test_requested_workers_override_the_sizing():
    plan = _machine_ns({})["plan_data_workers"]
    assert plan(64, 32, 16, requested=6) == (6, 6, [])
    # Above what /dev/shm carries: honoured, and said out loud.
    main, ceiling, limited_by = plan(64, 32, 1, requested=12)
    assert (main, ceiling) == (12, 12)
    assert limited_by and limited_by[0].startswith("/dev/shm")
    assert plan(64, 32, 16, requested=0)[0] == 1, "0 workers is not a supported plan"


def test_probe_machine_reports_the_container():
    ns = _machine_ns({"/proc/meminfo": _meminfo(256, 200),
                      "/sys/fs/cgroup/memory.max": f"{32 * GIB}\n",
                      "/sys/fs/cgroup/cpu.max": "1600000 100000\n"},
                     shm_free_gb=16, disk_free_gb=90, vram_gb=24)
    machine = ns["probe_machine"](None)
    assert machine["cpu"] == 16 and machine["host_cpu"] == 64
    assert machine["ram_gb"] == pytest.approx(32)
    assert machine["shm_gb"] == pytest.approx(16)
    assert machine["disk_free_gb"] == pytest.approx(90)
    assert machine["vram_gb"] == pytest.approx(24)
    assert (machine["data_workers"], machine["worker_ceiling"]) == (8, 16)
    json.dumps(machine)   # it is written to run_log.jsonl as it is


# ── Machine preflight: the checks that stop a run ─────────────────


def _run_checks(machine: dict, capsys) -> str:
    ns = _machine_ns({})
    ns["probe_machine"] = lambda _requested: machine
    ns["print"] = builtins.print
    block = _between(_setup_cell(), "MACHINE = probe_machine(DATA_WORKERS)",
                     "# Combined mode's Aqua converter")
    exec(compile(block, "train_notebook §1 machine checks", "exec"), ns)  # noqa: S102
    return capsys.readouterr().out


def _machine(**over) -> dict:
    base = {"cpu": 32, "host_cpu": 64, "ram_gb": 32.0, "shm_gb": 16.0,
            "disk_free_gb": 90.0, "vram_gb": 24.0, "data_workers": 12,
            "worker_ceiling": 16, "workers_limited_by": [], "workers_requested": None}
    return {**base, **over}


def test_a_target_machine_passes_without_warnings(capsys):
    out = _run_checks(_machine(), capsys)
    assert "WARN" not in out
    assert "data workers: 12 per train/eval loader, at most 8" in out
    assert "32 usable cores (host reports 64)" in out


def test_small_shared_memory_stops_the_run_with_the_fix(capsys):
    with pytest.raises(RuntimeError, match="--shm-size") as err:
        _run_checks(_machine(shm_gb=0.0625, data_workers=0, worker_ceiling=0,
                             workers_limited_by=["/dev/shm"]), capsys)
    assert "Bus error" in str(err.value)


def test_a_full_disk_stops_the_run_before_any_download(capsys):
    with pytest.raises(RuntimeError, match="free in"):
        _run_checks(_machine(disk_free_gb=6.0), capsys)


def test_thin_resources_warn_but_run(capsys):
    out = _run_checks(_machine(disk_free_gb=25.0, ram_gb=16.0, vram_gb=12.0,
                               data_workers=8, worker_ceiling=8,
                               workers_limited_by=["RAM"]), capsys)
    assert out.count("WARN") == 3
    assert "limited by RAM" in out


def test_loaders_read_their_worker_counts_from_the_preflight():
    """No loader sizes itself from os.cpu_count(): in a container that is the
    host's core count, and RAM and /dev/shm never entered into it."""
    src = "\n".join(_cells("code"))
    assert "EVAL_WORKERS = MACHINE['data_workers']" in src
    assert "WORKER_CEILING = MACHINE['worker_ceiling']" in src
    assert "workers=max(1, min(8, WORKER_CEILING))" in src          # detector
    assert "_kd_workers = max(1, min(8, WORKER_CEILING))" in src     # distillation
    assert "num_workers=min(4, (os.cpu_count() or 2))" not in src
    assert "log_run({'phase': 'machine_preflight', **MACHINE})" in src
    # Batch sizes are the recipe, not a machine setting.
    assert "IMG, BATCH = FAMILY_CONFIG['img_size'], 128" in src
    assert "batch=128, imgsz=640" in src


# ── OpenCV on an image without libGL ──────────────────────────────


def test_cv2_import_failure_switches_to_the_headless_build():
    calls: list[list[str]] = []
    state = {"installed": False}
    real_import = builtins.__import__
    fake_cv2 = types.ModuleType("cv2")

    def fake_import(name, *args, **kwargs):
        if name == "cv2":
            if not state["installed"]:
                raise ImportError("libGL.so.1: cannot open shared object file")
            return fake_cv2
        return real_import(name, *args, **kwargs)

    def run(cmd, check=False):
        calls.append(list(cmd))

    def check_call(cmd):
        calls.append(list(cmd))
        state["installed"] = True

    fake_sys = types.SimpleNamespace(executable="python", modules={"cv2": object(), "cv2.gapi": object()})
    ns = {"__builtins__": {**vars(builtins), "__import__": fake_import},
          "subprocess": types.SimpleNamespace(run=run, check_call=check_call),
          "sys": fake_sys}
    block = _between(_setup_cell(), "try:\n    import cv2 as _cv2_probe", "import numpy as np, requests, torch")
    exec(compile(block, "train_notebook §1 cv2 guard", "exec"), ns)  # noqa: S102

    assert ns["_cv2_probe"] is fake_cv2
    assert [c[3] for c in calls] == ["uninstall", "install"]
    assert "opencv-python-headless" in calls[1] and "--no-deps" in calls[1], (
        "the swap must not move numpy under torch")
    assert not [m for m in fake_sys.modules if m.startswith("cv2")], "stale cv2 modules must be dropped"


# ── Credentials ──────────────────────────────────────────────────


@pytest.fixture
def creds(tmp_path, monkeypatch):
    environ: dict[str, str] = {}
    fake_os = types.SimpleNamespace(environ=environ)
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setattr(Path, "home", classmethod(lambda cls: home))
    ns = {"os": fake_os, "Path": Path}
    block = _between(_setup_cell(), "# ── Credentials for §2", "# ── Aqua export toolchain")
    exec(compile(block, "train_notebook §1 credentials", "exec"), ns)  # noqa: S102
    return ns, environ, home


def test_kaggle_credentials_are_found_in_every_supported_place(creds):
    ns, environ, home = creds
    present = ns["kaggle_credentials_present"]
    assert not present()
    environ["KAGGLE_API_TOKEN"] = "t"
    assert present()
    environ.clear()
    environ["KAGGLE_USERNAME"] = "u"
    assert not present(), "a username without a key is not a credential"
    environ["KAGGLE_KEY"] = "k"
    assert present()
    environ.clear()
    (home / ".kaggle").mkdir()
    (home / ".kaggle" / "access_token").write_text("t")
    assert present()
    (home / ".kaggle" / "access_token").unlink()
    (home / ".kaggle" / "kaggle.json").write_text("{}")
    assert present()


def test_prompted_token_stays_in_the_kernel_environment(creds, monkeypatch):
    import getpass

    ns, environ, home = creds
    asked: list[str] = []

    def hidden(prompt):
        asked.append(prompt)
        return "  secret-value \n"

    monkeypatch.setattr(getpass, "getpass", hidden)
    assert ns["prompt_for_token"]("KAGGLE_API_TOKEN", "required") is True
    assert environ == {"KAGGLE_API_TOKEN": "secret-value"}
    assert "KAGGLE_API_TOKEN" in asked[0] and "secret-value" not in asked[0]
    assert not list(home.rglob("*")), "a prompted token must never be written to disk"


def test_prompt_is_skipped_quietly_without_a_terminal_or_an_answer(creds, monkeypatch):
    import getpass

    ns, environ, _home = creds
    monkeypatch.setattr(getpass, "getpass", lambda _prompt: "   ")
    assert ns["prompt_for_token"]("HF_TOKEN", "optional") is False

    def no_stdin(_prompt):
        raise RuntimeError("raw_input was called, but this frontend does not support input requests.")

    monkeypatch.setattr(getpass, "getpass", no_stdin)
    assert ns["prompt_for_token"]("KAGGLE_API_TOKEN", "required") is False
    assert environ == {}


def test_notebook_has_no_hosted_notebook_code():
    """Nothing imports a hosted-notebook SDK, uploads a credentials file through
    one or assumes its filesystem."""
    raw = NB_PATH.read_text(encoding="utf-8")
    for needle in ("google.colab", "Colab", "userdata", "files.upload", "'/content'",
                   "kaggle_install_api_config", "KAGGLE_UPLOAD_CREDS"):
        assert needle not in raw, f"{needle!r} is back in the notebook"
    code = "\n".join(_cells("code"))
    assert "PROMPT_FOR_MISSING_TOKENS = True" in code
    assert "AQUA_EXPORT_ENV = Path.cwd() / '.aqua_export_env'" in code
