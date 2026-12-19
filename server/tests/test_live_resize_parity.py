"""Pin server letterboxing to the exact Android NHWC tensor in DetectorInputTest.kt."""

import hashlib

import numpy as np
import pytest
from PIL import Image

from detector import letterbox


@pytest.mark.parametrize(("width", "height", "size", "digest"), [
    (321, 503, 320, "a74f78011e33c3122a140bdfc48fa4ef3e698f07bd5b20f0b672563c97bfc011"),
    (751, 577, 640, "991a8d9b40bd7e4d5893ad11472ad872b45c6259d708f7094070ed3cde371e46"),
])
def test_live_detector_tensor_parity(width, height, size, digest):
    y, x = np.indices((height, width))
    rgb = np.stack([(x * 17 + y * 3) % 256, (x * x + y * 5) % 256, (x * y + 7) % 256], axis=2)
    image = Image.fromarray(rgb.astype(np.uint8))
    nchw, _, _ = letterbox(image, size)
    nhwc = nchw.transpose(0, 2, 3, 1).astype("<f4")
    assert hashlib.sha256(nhwc.tobytes()).hexdigest() == digest
