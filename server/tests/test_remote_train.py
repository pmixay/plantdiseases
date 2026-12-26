"""Tests for ``tools/remote_train.py``: the parts that decide what reaches the box.

No network: the connection settings, the notebook edits and the code archive are
checked directly. The transfer and the kernel protocol need a live Jupyter server.
"""

from __future__ import annotations

import io
import json
import ssl
import sys
import tarfile
from pathlib import Path

import pytest

_SERVER = Path(__file__).resolve().parent.parent
if str(_SERVER) not in sys.path:
    sys.path.insert(0, str(_SERVER))

from tools import remote_train as rt  # noqa: E402


def test_connection_reads_the_token_from_a_pasted_link():
    assert rt.resolve_connection(
        {"JUPYTER_URL": "https://10.0.0.5:40819/lab?token=abc123"}) == (
            "https://10.0.0.5:40819", "abc123", None, None)


def test_explicit_token_wins_and_a_base_path_is_kept():
    base, token, _ca, _pin = rt.resolve_connection(
        {"JUPYTER_URL": "https://box.example/jupyter/?token=old", "JUPYTER_TOKEN": "new"})
    assert (base, token) == ("https://box.example/jupyter", "new")


@pytest.mark.parametrize("env, message", [
    ({}, "JUPYTER_URL is not set"),
    ({"JUPYTER_URL": "https://10.0.0.5:1/"}, "no Jupyter token"),
    ({"JUPYTER_URL": "http://10.0.0.5:1/?token=t"}, "plain-http"),
    ({"JUPYTER_URL": "https://10.0.0.5:1/?token=t", "JUPYTER_CA_BUNDLE": "/nope.pem"},
     "not a file"),
    ({"JUPYTER_URL": "https://10.0.0.5:1/?token=t", "JUPYTER_PINNED_CERT": "/nope.pem"},
     "not a file"),
])
def test_unusable_connection_settings_stop_with_the_reason(env, message):
    with pytest.raises(SystemExit, match=message):
        rt.resolve_connection(env)


def test_there_is_no_switch_that_turns_tls_verification_off():
    source = Path(rt.__file__).read_text(encoding="utf-8")
    assert "verify=False" not in source and "CERT_NONE" not in source
    assert "verify = False" not in source


def test_env_file_skips_comments_and_strips_quotes(tmp_path):
    f = tmp_path / "box.env"
    f.write_text("# box\nJUPYTER_URL='https://h:1/'\n\nKAGGLE_API_TOKEN=\"k=v\"\nbroken\n")
    assert rt.load_env_file(f) == {"JUPYTER_URL": "https://h:1/", "KAGGLE_API_TOKEN": "k=v"}
    assert rt.load_env_file(None) == {}


def test_a_der_ca_file_is_converted_and_a_pem_one_is_used_as_is(tmp_path):
    pem_text = ("-----BEGIN CERTIFICATE-----\nAAECAwQFBgcICQ==\n-----END CERTIFICATE-----\n")
    pem = tmp_path / "ca.pem"
    pem.write_text(pem_text)
    assert rt.ca_bundle_as_pem(str(pem)) == str(pem)
    der = tmp_path / "jvastai_root.cer"
    der.write_bytes(ssl.PEM_cert_to_DER_cert(pem_text))
    out = rt.ca_bundle_as_pem(str(der))
    assert out.endswith("jvastai_root.pem")
    assert ssl.PEM_cert_to_DER_cert(Path(out).read_text()) == der.read_bytes()


def _nb():
    return {"cells": [
        {"cell_type": "markdown", "source": ["# title\n"]},
        {"cell_type": "code", "source": ["SEED = 0\n", "TRAIN_MODE = 'combined'\n", "x = 1"]},
    ]}


def test_edits_apply_exactly_and_leave_the_input_alone():
    nb = _nb()
    out = rt.apply_edits(nb, [(1, "TRAIN_MODE = 'combined'", "TRAIN_MODE = 'gamma'")])
    assert out["cells"][1]["source"] == ["SEED = 0\n", "TRAIN_MODE = 'gamma'\n", "x = 1"]
    assert nb == _nb()


@pytest.mark.parametrize("edit", [
    (1, "TRAIN_MODE = 'frontier'", "x"),      # no match
    (1, "= ", "== "),                           # three matches
    (0, "# title", "# other"),                  # not a code cell
])
def test_an_edit_that_does_not_match_once_fails_the_whole_set(edit):
    with pytest.raises(ValueError):
        rt.apply_edits(_nb(), [(1, "SEED = 0", "SEED = 1"), edit])


def test_the_real_notebook_takes_the_documented_ablation_edit(tmp_path):
    edits = tmp_path / "edits.py"
    edits.write_text(
        "EDITS = [(10, \"TRAIN_AUGMENTATION = 'on'\", \"TRAIN_AUGMENTATION = 'off'\")]\n")
    text, applied = rt.build_run_notebook(rt.NOTEBOOK, edits)
    nb = json.loads(text)
    assert "TRAIN_AUGMENTATION = 'off'\n" in nb["cells"][10]["source"]
    assert applied == [[10, "TRAIN_AUGMENTATION = 'on'", "TRAIN_AUGMENTATION = 'off'"]]
    untouched, none = rt.build_run_notebook(rt.NOTEBOOK, None)
    assert none == [] and untouched == rt.NOTEBOOK.read_text(encoding="utf-8")


def test_code_archive_holds_committed_python_only():
    with tarfile.open(fileobj=io.BytesIO(rt.server_code_tar())) as tar:
        names = tar.getnames()
    assert "server/pipeline.py" in names and "server/tools/paired_eval.py" in names
    assert all(n.endswith(".py") for n in names)
    assert not [n for n in names if "/tests/" in n or "config.json" in n or "/models/" in n]


@pytest.mark.parametrize("name", ["../x", "a/b", "", ".hidden", "a b", "x" * 65])
def test_run_names_cannot_leave_the_runs_directory(name):
    with pytest.raises(SystemExit):
        rt._run_name(name)


def test_run_script_sources_secrets_from_the_home_file_not_the_command_line():
    script = rt.RUN_SH.format(secrets=rt.SECRETS_FILE, python="/usr/bin/python3",
                              kernel="python3", threads=16)
    assert "OMP_NUM_THREADS=16" in script
    assert f'. "$HOME/{rt.SECRETS_FILE}"' in script
    assert "KAGGLE_API_TOKEN" not in script and "token" not in script.lower()


@pytest.mark.parametrize(
    "spec", sorted((_SERVER / "tools" / "remote_runs").glob("*.py")), ids=lambda p: p.name)
def test_every_committed_run_spec_still_matches_the_notebook(spec):
    text, applied = rt.build_run_notebook(rt.NOTEBOOK, spec)
    assert applied, "a spec without edits is the default run and needs no file"
    assert text != rt.NOTEBOOK.read_text(encoding="utf-8")
    import ast
    for cell in json.loads(text)["cells"]:
        if cell["cell_type"] == "code":
            ast.parse("".join(cell["source"]))


def test_vote_equal_composes_with_corpus_read(tmp_path):
    from tools.remote_runs import corpus_read, vote_equal

    combined = tmp_path / "read_vote.py"
    combined.write_text(f"EDITS = {corpus_read.EDITS + vote_equal.EDITS!r}\n")
    text, edits = rt.build_run_notebook(rt.NOTEBOOK, combined)
    assert [cell for cell, _, _ in edits] == [2] * 4
    setup = "".join(json.loads(text)["cells"][2]["source"])
    assert "TRAIN_MODE = 'gamma'\nTRAIN_MODES = {" in setup
    assert "SERVE_VOTE = None\n" in setup
    assert "CORPUS_SNAPSHOT_MODE = 'read'" in setup
    assert "CORPUS_SNAPSHOT_DIR = '/plantvision/corpus/s0'" in setup


def test_a_pinned_certificate_is_identified_by_its_der_digest(tmp_path):
    import hashlib
    pem_text = "-----BEGIN CERTIFICATE-----\nAAECAwQFBgcICQ==\n-----END CERTIFICATE-----\n"
    pem = tmp_path / "box.pem"
    pem.write_text(pem_text)
    assert rt.cert_sha256(str(pem)) == hashlib.sha256(bytes(range(10))).hexdigest()
    env = {"JUPYTER_URL": "https://10.0.0.5:1/?token=t", "JUPYTER_PINNED_CERT": str(pem)}
    assert rt.resolve_connection(env)[3] == str(pem)
    with pytest.raises(SystemExit, match="not both"):
        rt.resolve_connection({**env, "JUPYTER_CA_BUNDLE": str(pem)})
