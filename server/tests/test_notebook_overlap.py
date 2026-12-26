"""Run the §5/§6 scheduling and selection code on ordered stubs, no model runtime."""
import hashlib
import json
import os
import random
import shutil
import subprocess
import sys
import threading
import time
from contextlib import contextmanager, nullcontext
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import Mock

import numpy as np
import pytest

from tests.test_notebook_snapshot import _block
from tests.test_notebook_snapshot import cells as cells

# Execute the actual child loop with stub loaders and ORT, including the tail
# and separate TTA calls. A changed batch or session option fails the child.
STUBS = """
import sys, numpy as np
from types import SimpleNamespace as NS
def loader(ds, batch_sampler, collate_fn):
    assert batch_sampler == [[0, 1], [2]] and collate_fn is list
    return [(NS(numpy=lambda b=b: np.array([[i, -i] for i in b], np.float32)),
             NS(numpy=lambda b=b: np.array([ds.samples[i][1] for i in b]))) for b in batch_sampler]
class Session:
    def __init__(self, path, sess_options, providers):
        assert vars(sess_options) == {'graph_optimization_level': 99}
        assert providers == ['CPUExecutionProvider']
        self.q = 'int8' in path
        self.n = 0
    def get_inputs(self):
        return [NS(name='x')]
    def run(self, names, feed):
        a = feed['x']
        assert len(a) == (2 if self.n < 2 else 1)
        assert np.all(a[:, self.n % 2] >= 0)
        self.n += 1
        return [np.tile(np.array([[0, 1] if self.q else [1, 0]], np.float32), (len(a), 1))]
sys.modules['torch'] = NS(utils=NS(data=NS(DataLoader=loader)), set_num_threads=lambda n: None)
sys.modules['onnxruntime'] = NS(__version__='1', SessionOptions=NS, InferenceSession=Session,
                               GraphOptimizationLevel=NS(ORT_ENABLE_ALL=99))
"""


def loader(name):
    samples = [(name + str(i), 0) for i in range(3)]
    ds = NS(samples=samples, target_transform=None, root='.', transform='eval')
    return NS(dataset=ds, batch_sampler=[[0, 1], [2]], collate_fn=list)


@pytest.fixture
def ns(cells, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    Path('models').mkdir()
    Path('models/classifier.pth').write_bytes(b'best')
    logs, calls = [], []
    dl = loader('rw')
    for path, _ in dl.dataset.samples:
        Path(path).write_text(path)
    streams = [np.array([3]), np.array([5]), np.array([7])]
    torch = NS(get_rng_state=lambda: streams[0], set_rng_state=lambda x: streams.__setitem__(0, x),
               cuda=NS(get_rng_state_all=lambda: streams[1:],
                       set_rng_state_all=lambda xs: streams.__setitem__(slice(1, None), xs)),
               uint8='uint8', tensor=lambda a, **kw: np.array(a))
    env = dict(contextmanager=contextmanager, nullcontext=nullcontext, os=os, sys=sys, json=json, time=time, hashlib=hashlib, Path=Path, shutil=shutil, _sh=shutil,
               subprocess=subprocess, torch=torch, np=np, random=random.Random(9), streams=streams,
               _s6_pass=lambda *a, **kw: nullcontext(), _s6_memory=Mock(), _s6_end=Mock(),
               log_run=logs.append, logs=logs, calls=calls, _fallback=lambda phase, error: logs.append(
                   dict(phase=phase, reason=str(error))),
               machine_ram_gb=lambda available: 39 if available else None, machine_cpu_count=lambda: 12,
               machine_shm_gb=lambda: 6, val_realworld_dl=dl, val_realworld_ds=dl.dataset,
               model=NS(merged=False, to=lambda _: None), TRAIN_MODE='combined', RUN_ID='run',
               CLASS_NAMES=['a', 'b'], USE_LORA=True, CLASS_LOGIT_BIAS={}, IMG=2, EVAL_RESIZE_RATIO=1.05,
               USE_TTA_HFLIP=True, _kernel_md=NS(version=lambda _: '1'), _weight_sha256=lambda m: str(m.merged),
               SERVE_VOTE={'rule': 'equal_mean_probabilities'}, PREFER_FP32=False,
               _s6_loader=lambda d: d, _served_worker_count=lambda n: n, _ort_session=lambda path: 'cpu',
               _disease_f1=lambda y, p: float((y == p).mean()),
               _paired_bootstrap_f1=lambda *args: dict(significant=False, diff_point=0, diff_ci_low=-1, diff_ci_high=1))
    exec(_block(cells[2], 'SERVED_PASS_WORKERS = ', 'IMG_EXTS = '), env)
    assert env['KD_OVERLAP_DRIFT'] is env['S6_OVERLAP_CUDA_EVAL'] is False
    exec(_block(cells[6], 'def _snapshot_hash(', 'def _snapshot_link('), env)
    for begin, end in [('sha256_file', 'dedup_directory'), ('_s3_rng', '_s3_code'), ('_s3_samples', '_s3_recipe')]:
        exec(_block(cells[8], f'def {begin}(', f'def {end}('), env)
    exec(_block(cells[12], 'def _teacher_paths(', "if FAMILY_CONFIG.get('distill'):"), env)
    exec(_block(cells[14], 'def _vote_scale(', 'def _served_pass('), env)
    exec(_block(cells[14], 'def _served_gate_fires(', 'def _vote_temperature('), env)
    exec(_block(cells[14], 'def _cuda_passes(', "_overlaps['s6_overlap_cuda_eval'] ="), env)

    def predict(path, dl, batch_sink):
        calls.append(Path(path).name)
        quant = 'int8' in path
        for b in dl.batch_sampler:
            batch_sink.append((np.tile(np.array([[0, 1] if quant else [1, 0]], np.float32), (len(b), 1)),
                               np.zeros(len(b), np.int64)))
        return np.zeros(3, np.int64), np.full(3, int(quant))

    def export(model, root, *_):
        calls.append('export')
        model.merged = True
        env['random'].random()
        np.random.random()
        for state in streams:
            state[0] += 1
        raw, fp, _ = env['_teacher_paths'](root)
        Path(raw).touch()
        Path(fp).write_bytes(b'fp')
        return {}

    def quant(fp, dst, **kw):
        calls.append('quant')
        Path(dst).write_bytes(b'q')

    monkeypatch.setitem(sys.modules, 'onnxruntime.quantization', NS(quantize_dynamic=quant, QuantType=NS(QInt8=1)))
    env.update(_predict_onnx=predict, _export_teacher=export, quantize_dynamic=quant, QuantType=NS(QInt8=1))
    state = np.random.get_state()
    yield env
    np.random.set_state(state)


def gate(ns, cells):
    src = cells[14]
    exec(_block(src, 'raw_path, fp32_onnx, int8_onnx =', 'def _frontier_candidate('), ns)
    exec(_block(src, '# One construction', '# Optional research'), ns)
    exec(_block(src, "_overlaps['s6_overlap_cuda_eval'] =", '# Per-class recall bootstrap'), ns)
    logits = np.concatenate([z for z, _ in ns['_rw_batches']])
    score = float((logits.argmax(1) == ns['yt_rw']).mean())
    ns['final_metrics'] = dict(realworld=dict(disease_macro_f1=score, healthy_bias=1.,
                                             per_class_recall=dict(a=score, b=1., healthy=1.)))
    exec(_block(src, '# ── Ship gate — runs BEFORE', 'if failures:'), ns)
    return (ns['_ship_fp32'], ns['drift'], ns['failures'], ns['yt_rw'].tolist(), ns['yp_fp32'].tolist(), ns['yp_int8'].tolist(),
            [(x.tobytes(), y.tobytes()) for x, y in ns['_rw_batches']],
            {p.name: p.read_bytes() for p in Path('models').iterdir()})


def start(ns, code=STUBS):
    ns.update(KD_OVERLAP_DRIFT=True, _KD_WORKER=code + ns['_KD_WORKER'])
    ns['_overlaps']['kd_overlap_drift'] = ns['_overlap_status'](True)
    before = ns['_s3_rng']()
    job = ns['_kd_job'] = ns['_start_drift']()
    assert ns['_s3_rng']() == before and not ns['model'].merged
    return job


def test_sequential_and_kd_match(cells, ns):
    baseline = gate(ns, cells)
    assert ns['calls'] == ['export', 'quant', 'classifier.onnx', 'classifier_int8.onnx']
    assert ns['failures'] == []
    ns['model'].merged = False
    ns['calls'].clear()
    job = start(ns)
    job['train_start'] = time.monotonic()
    ns['_drift_usage'](job, 1)
    assert job['process'].wait(timeout=15) == 0
    job['train_end'] = time.monotonic()
    ns['_finish_drift'](job, True)
    assert gate(ns, cells) == baseline
    assert ns['calls'] == ['export', 'quant']
    assert ns['_overlaps']['kd_overlap_drift']['used']
    assert ns['_overlaps']['kd_overlap_drift']['overlap_s'] > 0
    assert any('kd' in r and 'drift' in r for r in ns['logs'])
    assert not job['root'].exists() and ns['_take_drift']() is None


@pytest.mark.parametrize('bad', ['graph', 'order', 'image', 'recipe', 'output', 'checkpoint'])
def test_corrupt_or_stale_recomputes(ns, cells, bad):
    job = start(ns)
    job['train_start'] = time.monotonic()
    assert job['process'].wait(timeout=15) == 0
    job['train_end'] = time.monotonic()
    ns['_finish_drift'](job, True)
    assert job['result']
    if bad == 'order':
        ns['val_realworld_dl'].batch_sampler.reverse()
    elif bad == 'recipe':
        ns['CLASS_LOGIT_BIAS']['b'] = .1
    else:
        path = {'image': Path('rw0'), 'graph': job['root'] / 'classifier_int8.onnx',
                'output': job['root'] / 'drift.npz', 'checkpoint': Path('models/classifier.pth')}[bad]
        path.write_bytes(b'bad')
    gate(ns, cells)
    assert ns['calls'][-4:] == ['export', 'quant', 'classifier.onnx', 'classifier_int8.onnx']
    assert not ns['_overlaps']['kd_overlap_drift']['used'] and not job['root'].exists()


@pytest.mark.parametrize('failure', ['refused', 'export', 'exit', 'unfinished', 'interrupt'])
def test_failure_reaped_and_falls_back(ns, cells, failure):
    if failure == 'refused':
        ns['machine_ram_gb'] = lambda available: 36.9
    if failure == 'export':
        export = ns['_export_teacher']

        def broken(*args):
            export(*args)
            raise RuntimeError('copy failed')

        ns['_export_teacher'] = broken
    job = start(ns, 'raise SystemExit(4)\n' if failure == 'exit' else 'import time; time.sleep(60)\n')
    if failure in ('refused', 'export'):
        assert job is None
        if failure == 'export':
            ns['_export_teacher'] = export
        else:
            assert ns['calls'] == []
    else:
        p = job['process']
        if failure == 'exit':
            assert p.wait(timeout=10) == 4
        ns['_finish_drift'](job, failure != 'interrupt')
        assert p.returncode and not job['root'].exists()
        with pytest.raises(ChildProcessError):
            os.waitpid(p.pid, os.WNOHANG)
    assert any(r['phase'] == 'kd_overlap_drift_fallback' for r in ns['logs'])
    gate(ns, cells)
    assert ns['calls'][-4:] == ['export', 'quant', 'classifier.onnx', 'classifier_int8.onnx']


@pytest.mark.parametrize('case', ['fp32', 'int8', 'cuda_error', 'parity_error'])
def test_frontier_ordered_replay_or_discard(cells, ns, case):
    class Session:
        closed = False

        def close(self):
            self.closed = True

    gpu = Session()
    gpu.process = NS(poll=lambda: None)
    seen, concurrent = threading.Event(), threading.Event()
    calls = []

    def serve(samples, det, cls, tx, temp, *, vote, workers):
        assert workers == 3
        calls.append(samples[0][0])
        if ns['S6_OVERLAP_CUDA_EVAL']:
            seen.set()
            assert concurrent.wait(timeout=3)
            if case == 'cuda_error':
                raise RuntimeError('worker died')
        for path, y in samples:
            raw = np.array([[.2, .8], [.9, .1]])
            weights = np.array([.25, .75])
            yield dict(y=y, raw=raw, path=path, weights=weights, det_conf=.25, emb=np.eye(2),
                       vote=np.average(ns['_vote_scale'](raw, temp), axis=0, weights=weights))

    def bulk(ds, *, batch_sampler, collate_fn, num_workers, generator):
        assert num_workers == 0 and batch_sampler == [[0, 1], [2]] and collate_fn is list
        return [(NS(numpy=lambda b=b: np.array(b)), NS(numpy=lambda b=b: np.zeros(len(b))))
                for b in batch_sampler]

    cal = loader('cal')
    ns.update(TRAIN_MODE='frontier', S6_EVAL_PROVIDER='cuda_fp32', SERVED_PASS_WORKERS=3,
              _S6CudaSession=Session, _s6_select=Mock(return_value=(gpu, dict(effective='cuda_fp32'))),
              _s6_served_sessions=lambda gpu, ev: ('detector', gpu), _served_cls=gpu,
              make_eval_loader=lambda *a, **kw: (cal.dataset, cal), CONFORMAL_CAL='cal',
              TRAIN_CLASS_TO_IDX={}, temp_cal_dl=loader('temp'), yaml_path=Path('other/file'),
              DETECTOR_DATA_ROOT=Path('detector'), _served_pass=serve, SEED=9, DataLoader=bulk,
              _collect_embeddings=lambda gpu, batches: np.concatenate([x.numpy() for x, _ in batches]),
              _ort_logits=lambda gpu, x: x, val_indomain_dl=loader('id'), val_studio_dl=loader('studio'),
              holdout_dl=loader('holdout'), _cuda_outputs={})
    ns['torch'].Generator = Mock()
    if case == 'int8':
        ns['_disease_f1'] = lambda *a: .8
    if case == 'parity_error':
        ns['_s6_select'].return_value = ('cpu', dict(effective='cpu', reason='parity failed'))

    def votes():
        cache = {}
        temp = ns['_vote_cal_rows'](ns['temp_cal_dl'], None, 1., cache=cache)
        conf = ns['_vote_cal_rows'](cal, None, 1.7, conformal=True)
        rows = [*temp, *conf]
        fires = ns['_served_gate_fires']([r['det_conf'] for r in rows], None, [.4] * len(rows),
                                         [r['vote'][1] for r in rows], emb_thr=None, ml_floor=.5,
                                         head_mass_floor=.3, det_floor=.4)
        return [(r['path'], r['vote'].tobytes(), r['emb'].tobytes(), fire)
                for r, fire in zip(rows, fires, strict=True)]

    baseline = gate(ns, cells)
    ns['_s6_select'].assert_not_called()
    assert bool(ns['failures']) == (case == 'int8')
    original = votes()
    assert {row[-1] for row in original} == {True, False}
    assert calls == ['temp0', 'cal0']
    calls.clear()
    predict = ns['_predict_onnx']

    def drift(*a, **kw):
        if case != 'parity_error':
            assert seen.wait(timeout=3)
            concurrent.set()
        return predict(*a, **kw)

    ns.update(S6_OVERLAP_CUDA_EVAL=True, _predict_onnx=drift)
    assert gate(ns, cells) == baseline
    status = ns['_overlaps']['s6_overlap_cuda_eval']
    if case == 'fp32':
        assert status['used'] and status['overlap_s'] > 0 and not gpu.closed
        ns['_accepted'][1]['served_backend'] = {'effective': 'default'}
        exec(_block(cells[14], '# ── Temperature scaling on the shipped', '_gate_cache = None'), ns)
        assert ns['eval_sess'] is ns['_served_cls'] is gpu
        outputs = ns['_cuda_outputs']
        assert calls == ['temp0', 'cal0', 'rw0']
        assert votes() == original and len(calls) == 3
        assert outputs['bank'].tolist() == outputs['threshold'].tolist() == [0, 1, 2]
        for key in ['indomain', 'holdout', 'studio']:
            assert [x.tolist() for x, _ in outputs[key]] == [[0, 1], [2]]
        audit = list(ns['_fitted_votes'](outputs['audit'], 1.7))
        assert [row['path'] for row in audit] == ['rw0', 'rw1', 'rw2']
        assert audit[0]['vote'].tobytes() == original[-1][1]
    else:
        assert not status['used'] and status['reason'] and ns['_accepted'] is None
        assert gpu.closed == (case != 'parity_error')
        ns['S6_OVERLAP_CUDA_EVAL'] = False
        assert votes() == original and calls[-2:] == ['temp0', 'cal0']
