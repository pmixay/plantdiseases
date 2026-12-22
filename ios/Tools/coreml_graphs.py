"""Private Colab worker only. Replay the two released ONNX backbones at batch one."""

import shutil
from pathlib import Path

import coremltools as ct
import numpy as np
import onnx
import onnxruntime as ort
import torch
import torch.nn.functional as F
from onnx import helper, numpy_helper


def export_checkpoint(checkpoint, work):
    from ultralytics import YOLO

    local = work / "selected.pt"
    shutil.copyfile(checkpoint, local)
    return Path(YOLO(str(local)).export(format="onnx", imgsz=640, opset=13, dynamic=False,
                                        simplify=False, nms=False, device="cpu"))


def heads(graph):
    """Select the terminal regression and classification 1x1 convolutions, before DFL."""
    shapes = {v.name: tuple(d.dim_value for d in v.type.tensor_type.shape.dim)
              for v in graph.value_info}
    consumers = {}
    for node in graph.node:
        for x in node.input:
            consumers.setdefault(x, set()).add(node.op_type)
    weights = {v.name: tuple(v.dims) for v in graph.initializer}
    names = []
    for side in (80, 40, 20):
        for channels in (64, 1):
            matches = [n.output[0] for n in graph.node if n.op_type == "Conv"
                       and weights.get(n.input[1], ())[-2:] == (1, 1)
                       and shapes.get(n.output[0]) == (1, channels, side, side)
                       and consumers.get(n.output[0], set()) <= {"Concat", "Reshape", "Sigmoid", "Transpose"}]
            if len(matches) != 1:
                raise ValueError(f"Ambiguous YOLO head {channels}x{side}x{side}: {matches}")
            names.extend(matches)
    return names


def tensor(proto):
    return torch.from_numpy(numpy_helper.to_array(proto).copy())


def run_op(op, args, a):
    """Only the fixed operators upstream of the selected outputs. ORT checks the entire trace."""
    x = args[0] if args else None
    if op == "Constant":
        if "value" in a:
            return tensor(a["value"])
        for attr in ("value_ints", "value_int", "value_floats", "value_float"):
            if attr in a:
                return torch.tensor(a[attr])
    if op == "Gather" and x.ndim == 1 and a.get("axis", 0) == 0:
        return x[args[1].tolist()]
    if op == "Unsqueeze":
        for axis in sorted(args[1].tolist()):
            x = x.unsqueeze(axis)
        return x
    if op == "Squeeze":
        for axis in sorted(args[1].tolist(), reverse=True):
            x = x.squeeze(axis)
        return x
    if op == "Slice":
        starts, ends = args[1].tolist(), args[2].tolist()
        axes = args[3].tolist() if len(args) > 3 else list(range(len(starts)))
        steps = args[4].tolist() if len(args) > 4 else [1] * len(starts)
        indices = [slice(None)] * x.ndim
        for axis, start, end, step in zip(axes, starts, ends, steps, strict=True):
            indices[axis] = slice(start, end, step)
        return x[tuple(indices)]
    if op == "Identity":
        return x
    if op == "Conv":
        pads = a.get("pads", [0] * 4)
        if pads[:2] != pads[2:] or a.get("auto_pad", b"NOTSET") != b"NOTSET":
            raise ValueError("unsupported padding")
        return F.conv2d(*args, stride=a.get("strides", 1), padding=pads[:2],
                        dilation=a.get("dilations", 1), groups=a.get("group", 1))
    if op == "BatchNormalization":
        return F.batch_norm(x, args[3], args[4], args[1], args[2], eps=a.get("epsilon", 1e-5))
    if op == "Sigmoid":
        return x.sigmoid()
    if op == "HardSigmoid":
        return (a.get("alpha", 0.2) * x + a.get("beta", 0.5)).clamp(0, 1)
    if op == "HardSwish":
        return F.hardswish(x)
    if op == "Relu":
        return F.relu(x)
    if op == "Add":
        return x + args[1]
    if op == "Mul":
        return x * args[1]
    if op == "Concat":
        return torch.cat(args, dim=a["axis"])
    if op == "Split":
        return torch.split(x, args[1].tolist(), dim=a["axis"])
    if op == "MaxPool":
        return F.max_pool2d(x, a["kernel_shape"], a["strides"], a["pads"][:2])
    if op == "Resize" and a.get("mode") == b"nearest" and args[2].tolist() == [1, 1, 2, 2]:
        return F.interpolate(x, scale_factor=2.0, mode="nearest")
    if op == "GlobalAveragePool":
        return F.adaptive_avg_pool2d(x, 1)
    if op == "ReduceMean":
        return x.mean(dim=tuple(args[1].tolist()), keepdim=bool(a.get("keepdims", 1)))
    if op == "Flatten" and a.get("axis", 1) == 1:
        return x.flatten(1)
    if op == "Reshape":
        return x.reshape([int(x.shape[i]) if v == 0 else v for i, v in enumerate(args[1].tolist())])
    if op == "Transpose" and x.ndim == 2:
        return x.permute(a["perm"])
    if op == "MatMul":
        return x @ args[1]
    if op == "Gemm" and not a.get("transA", 0):
        weight = args[1] if a.get("transB", 0) else args[1].T
        bias = args[2] * a.get("beta", 1.0) if len(args) > 2 else None
        return F.linear(x, weight * a.get("alpha", 1.0), bias)
    raise ValueError(f"Unexpected ONNX operation: {op}")


class Graph(torch.nn.Module):
    def __init__(self, graph, detector, mean, std):
        super().__init__()
        self.input_name = graph.input[0].name
        self.names = heads(graph) if detector else [graph.output[0].name]
        needed = set(self.names)
        steps = []
        for n in reversed(graph.node):
            if not needed.intersection(n.output):
                continue
            needed.update(n.input)
            attrs = {a.name: helper.get_attribute_value(a) for a in n.attribute}
            steps.append((n.op_type, list(n.input), attrs, list(n.output)))
        # Fix batch one before tracing. Fold shape arithmetic (including shape
        # Gather) here. Never trace indexing or a data-dependent reshape.
        self.params = {v.name: tensor(v) for v in graph.initializer if v.name in needed}
        self.steps = []
        shapes = {v.name: [d.dim_value for d in v.type.tensor_type.shape.dim]
                  for v in [*graph.input, *graph.value_info]}
        for op, inputs, attrs, outputs in reversed(steps):
            if op == "Shape":
                dims = shapes[inputs[0]]
                if not dims or min(dims) <= 0:
                    raise ValueError("unresolved shape")
                result = torch.tensor(dims[attrs.get("start", 0):attrs.get("end")])
            elif op == "Div" and all(i in self.params for i in inputs):
                # Some static channel splits are expressed as Shape/Gather/Div/Slice.
                numerator, denominator = (self.params[i] for i in inputs)
                if numerator.is_floating_point() or denominator.is_floating_point():
                    raise ValueError("unexpected floating-point shape")
                result = torch.div(numerator, denominator, rounding_mode="trunc")
            elif all(i in self.params for i in inputs):
                result = run_op(op, [self.params[i] for i in inputs], attrs)
            else:
                fixed = {"Reshape", "Slice", "Unsqueeze", "Squeeze", "Split", "Resize", "ReduceMean"}
                if op == "Gather" or (op in fixed and any(i and i not in self.params for i in inputs[1:])):
                    raise ValueError(f"data-dependent {op}")
                self.steps.append((op, inputs, attrs, outputs))
                continue
            self.params.update(zip(outputs, result if isinstance(result, tuple) else (result,), strict=True))
        self.register_buffer("mean", torch.from_numpy(mean))
        self.register_buffer("std", torch.from_numpy(std))
        self.register_buffer("bins", torch.arange(16, dtype=torch.float32).view(1, 16, 1, 1))

    def forward(self, image):
        values = {**self.params, "": None, self.input_name: (image - self.mean) / self.std}
        for op, inputs, attrs, outputs in self.steps:
            result = run_op(op, [values[i] for i in inputs], attrs)
            values.update(zip(outputs, result if isinstance(result, tuple) else (result,), strict=True))
        if len(self.names) == 1:
            return values[self.names[0]]
        maps = []
        for box, score in zip(self.names[::2], self.names[1::2], strict=True):
            distances = [F.conv2d(chunk.softmax(1), self.bins)
                         for chunk in values[box].split(16, dim=1)]
            maps.append(torch.cat([*distances, values[score].sigmoid()], dim=1))
        return tuple(maps)


def rows(outputs):
    """Inverse of the fixed head rewrite. Compare all cells with the original ONNX output."""
    out = []
    for prediction, stride in zip(outputs, (8, 16, 32), strict=True):
        left, top, right, bottom, score = prediction.detach().numpy()[0]
        y, x = np.indices(score.shape, dtype=np.float32) + 0.5
        out.append(np.stack([(x + (right-left)/2)*stride, (y + (bottom-top)/2)*stride,
                             (left+right)*stride, (top+bottom)*stride, score], axis=-1).reshape(-1, 5))
    return np.concatenate(out)


def check(actual, expected, threshold):
    if (actual.shape != expected.shape or not np.isfinite(expected).all()
            or not np.allclose(actual, expected, atol=0.01, rtol=0.01)):
        raise ValueError("ORT parity failed")
    if threshold is not None:
        for scores in (actual[:, 4], expected[:, 4]):
            if not ((scores >= 0) & (scores <= 1)).all():
                raise ValueError("invalid score")
        if np.any((actual[:, 4] >= threshold) != (expected[:, 4] >= threshold)):
            raise ValueError("score threshold crossing")
    return float(np.max(np.abs(actual - expected)))


def pattern(side):
    y, x = np.indices((side, side))
    rgb = np.stack([17*x + 3*y, x*x + 5*y, x*y + 7], axis=0) % 256
    return rgb[None].astype(np.float32) / 255


@torch.no_grad()
def convert(name, source, classes, work):
    detector = name == "detector"
    side = 640 if detector else 224
    if (classes["training"]["img_size"] != side or classes["inference"]["layout"] != "NHWC"
            or (not detector and (classes["inference"]["output_semantics"] != "logits"
                                  or classes["inference"]["tta"] != "none"))):
        raise ValueError("sidecar size")
    model = onnx.load(source, load_external_data=False)
    onnx.checker.check_model(model)
    if (len(model.graph.input) != 1 or len(model.graph.output) != 1
            or any(node.op_type == "NonMaxSuppression" for node in model.graph.node)
            or any(t.external_data for t in model.graph.initializer)
            or [i.version for i in model.opset_import if i.domain in ("", "ai.onnx")] != [13 if detector else 18]):
        raise ValueError("unsupported release graph")
    session = ort.InferenceSession(str(source), providers=["CPUExecutionProvider"])
    image = session.get_inputs()[0]
    if image.shape[1:] != [3, side, side] or (detector and (image.name != "images" or image.shape[0] != 1)):
        raise ValueError("unexpected source image")
    expected_shape = (1, 5, 8400) if detector else (1, len(classes["class_names"]))
    mean, std = [np.array(classes["inference"][k], dtype=np.float32).reshape(1, 3, 1, 1)
                 for k in ("normalize_mean", "normalize_std")]
    if not np.isfinite(mean).all() or not np.isfinite(std).all() or np.any(std <= 0):
        raise ValueError("invalid normalization")
    threshold = np.float32(classes.get("detector", {}).get("score_threshold", 0.35)) if detector else None
    model.graph.input[0].type.tensor_type.shape.dim[0].dim_value = 1
    graph = Graph(onnx.shape_inference.infer_shapes(model, data_prop=True).graph, detector, mean, std)
    example = pattern(side)
    trace = torch.jit.trace(graph.eval(), torch.from_numpy(example)).eval()
    rng = np.random.default_rng(side)
    for i in range(4):
        pixels = example if i == 0 else rng.random(example.shape, dtype=np.float32)
        normalized = (pixels - mean) / std
        expected, = session.run(None, {image.name: normalized})
        if expected.shape != expected_shape:
            raise ValueError(f"unexpected ORT output {expected.shape}")
        if detector:
            expected = expected[0].T
        actual = trace(torch.from_numpy(pixels))
        delta = check(rows(actual) if detector else actual.numpy(), expected, threshold)
        print(name, i, "max_abs trace vs ONNX", delta, "crossings 0")
        if i == 0:
            (work / f"{name}.f32").write_bytes(expected.astype("<f4").tobytes(order="C"))
    names = ["p8", "p16", "p32"] if detector else ["logits"]
    program = ct.convert(
        trace, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS18,
        compute_precision=ct.precision.FLOAT16, skip_model_load=True,
        inputs=[ct.ImageType(name="image", shape=example.shape, scale=1/255, color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name=key, dtype=np.float16) for key in names],
    )
    # Linux can inspect the serialized interface even though it cannot predict.
    spec = program.get_spec()
    feature, = spec.description.input
    contract = feature.type.imageType
    if (spec.WhichOneof("Type") != "mlProgram" or feature.name != "image"
            or (contract.width, contract.height) != (side, side)
            or contract.colorSpace != ct.proto.FeatureTypes_pb2.ImageFeatureType.RGB):
        raise ValueError("unexpected Core ML image interface")
    shapes = ([(1, 5, n, n) for n in (80, 40, 20)] if detector else [expected_shape])
    for output, key, shape in zip(spec.description.output, names, shapes, strict=True):
        array = output.type.multiArrayType
        if (output.name != key or tuple(array.shape) != shape
                or array.dataType != ct.proto.FeatureTypes_pb2.ArrayFeatureType.FLOAT16):
            raise ValueError(f"unexpected Core ML output for {key}")
    program.save(str(work / f"{name}.mlpackage"))
    return spec.mlProgram
