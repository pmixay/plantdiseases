"""CPU buffer policy and output parity without a trained model or RSS thresholds."""

import json
import threading
from concurrent.futures import ThreadPoolExecutor

import onnx
import onnxruntime as ort
import pytest
from onnx import TensorProto, helper
from PIL import Image

import classifier


def _graph(root, family, tta):
    # One quantization range across the batch. Different crops affect one another.
    graph = helper.make_graph(
        [
            helper.make_node("DynamicQuantizeLinear", ["x"], ["q", "scale", "zero"]),
            helper.make_node("DequantizeLinear", ["q", "scale", "zero"], ["values"]),
            helper.make_node("ReduceMean", ["values"], ["logits"], axes=[2, 3], keepdims=0),
        ],
        "synthetic",
        [helper.make_tensor_value_info("x", TensorProto.FLOAT, ["n", 3, 8, 8])],
        [helper.make_tensor_value_info("logits", TensorProto.FLOAT, ["n", 3])],
    )
    path = root / "classifier.onnx"
    onnx.save(helper.make_model(graph, opset_imports=[helper.make_opsetid("", 17)], ir_version=9), path)
    (root / "classes.json").write_text(json.dumps({
        "class_names": ["healthy", "leaf_spot", "not_a_plant"],
        "model_family": family,
        "training": {"img_size": 8},
        "inference": {"tta": tta},
    }))
    return path


@pytest.mark.parametrize("family", ["gamma", "frontier"])
@pytest.mark.parametrize("tta", ["none", "hflip"])
def test_cpu_memory_policy_and_identical_logits(tmp_path, monkeypatch, family, tta):
    path = _graph(tmp_path, family, tta)
    monkeypatch.setattr(classifier, "onnx_intra_op_threads", lambda: 1)
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = opts.inter_op_num_threads = 1
    baseline = ort.InferenceSession(str(path), sess_options=opts, providers=["CPUExecutionProvider"])
    run = ort.InferenceSession.run
    events: list[int | tuple[str, int]] = []

    def record(session, names, feed):
        events.append(len(feed["x"]))
        outputs = run(session, names, feed)
        assert outputs[0].tobytes() == run(baseline, names, feed)[0].tobytes()
        return outputs

    monkeypatch.setattr(ort.InferenceSession, "run", record)
    monkeypatch.setattr(classifier, "_malloc_trim", lambda pad: events.append(("trim", pad)))
    model = classifier.DiseaseClassifier(path)
    options = model._onnx_session.get_session_options()
    assert not options.enable_cpu_mem_arena
    assert options.enable_mem_pattern
    assert events == [2, ("trim", 0)]

    photos = [Image.new("RGB", (8, 8), (i, 80, 110)) for i in range(0, 250, 50)]
    for count in (1, 2, 5, 1):
        events.clear()
        if count == 1:
            model.classify(photos[0])
        else:
            assert len(model.classify_batch(photos[:count])) == count
        batch = count * (2 if tta == "hflip" else 1)
        trim = family == "frontier" or batch > 2
        assert events == ([batch, ("trim", 0)] if trim else [batch])

    monkeypatch.setattr(classifier, "_malloc_trim", None)
    assert len(model.classify_batch(photos)) == 5


@pytest.mark.parametrize("family", ["gamma", "frontier"])
def test_timeout_leaves_cleanup_to_worker_even_on_failure(tmp_path, monkeypatch, family):
    monkeypatch.setattr(classifier, "onnx_intra_op_threads", lambda: 1)
    model = classifier.DiseaseClassifier(_graph(tmp_path, family, "hflip"))
    started, finish = threading.Event(), threading.Event()
    events: list[tuple[str, int]] = []

    def fail(names, feed):
        events.append(("run", threading.get_ident()))
        started.set()
        assert finish.wait(5)
        raise RuntimeError("inference failed")

    monkeypatch.setattr(model._onnx_session, "run", fail)
    monkeypatch.setattr(classifier, "_trim_heap", lambda: events.append(("trim", threading.get_ident())))
    photo = Image.new("RGB", (8, 8))
    with ThreadPoolExecutor(max_workers=1) as pool:
        if family == "frontier":
            future = pool.submit(model.classify, photo)
        else:
            future = pool.submit(model.classify_batch, [photo, photo])
        try:
            assert started.wait(5)
            with pytest.raises(TimeoutError):
                future.result(timeout=0)
            assert not future.cancel()
            assert len(events) == 1
        finally:
            finish.set()
        with pytest.raises(RuntimeError, match="inference failed"):
            future.result(timeout=5)
    (run, worker), (cleanup, trimmer) = events
    assert (run, cleanup) == ("run", "trim")
    assert worker == trimmer != threading.get_ident()
