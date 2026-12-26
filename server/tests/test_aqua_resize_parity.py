"""The on-device Aqua view is resized the way the notebook resized it.

The Aqua student is trained and evaluated on ``T.Resize(int(size * ratio))``
applied to PIL images, i.e. Pillow's 8-bit ``BILINEAR`` resample. The app ports
that resample (``android/.../util/PilResize.kt``) instead of using
``Bitmap.createScaledBitmap``, whose four-tap sampling aliases the 4x to 9x
shrink from a phone decode to the model view. Both suites assert the same
SHA-256 of the RGB output on one synthetic fixture
(``android/app/src/test/java/com/plantdiseases/app/util/PilResizeTest.kt``), so
a Pillow change that moves these bytes fails here first.

Fixture: W x H RGB, pixel (x, y) = ((7x + 3y) % 256, (x*x + y) % 256, (x*y) % 256),
the same formula as ``test_blur_parity.py``.
"""

import hashlib

import numpy as np
import pytest
from PIL import Image

CASES = {
    # (W, H, outW, outH): sha256 of the RGB bytes, row order
    (96, 64, 29, 19): "6b02581ea650f13e2739e053093ffb27f85f30e9052d12e9905f486a9234cd54",
    # height shrinks more than twice the width: Pillow runs the vertical pass first
    (64, 96, 40, 21): "270f5859fc676468a108507b0c4d14d6e06e37a3784ea83a3e6b5e58994aa5bc",
    (96, 64, 96, 23): "f5fec8f764ddcb114ae9b5485adc414577f86bf6c2c75b5fb81720c2a7ea2d9c",
    (96, 64, 131, 87): "82b27f1bef798eb2c4782fbe46d6bff4b2c1d9eae9187d61a634a97f6182be93",
}


def _fixture(width: int, height: int) -> Image.Image:
    y, x = np.mgrid[0:height, 0:width]
    arr = np.stack(
        [(x * 7 + y * 3) % 256, (x * x + y) % 256, (x * y) % 256], axis=-1
    ).astype(np.uint8)
    return Image.fromarray(arr, "RGB")


@pytest.mark.parametrize(("size", "digest"), list(CASES.items()))
def test_pillow_bilinear_bytes_match_the_app_port(size, digest):
    width, height, out_w, out_h = size
    out = _fixture(width, height).resize((out_w, out_h), Image.Resampling.BILINEAR)
    assert hashlib.sha256(out.tobytes()).hexdigest() == digest


def test_a_fine_texture_shrinks_to_its_average():
    """What the app's old createScaledBitmap step did not do: a one-pixel
    checkerboard has no detail at a tenth of the size, so it must turn grey."""
    y, x = np.mgrid[0:100, 0:100]
    board = np.where((x + y) % 2 == 1, 255, 0).astype(np.uint8)
    img = Image.fromarray(np.stack([board] * 3, axis=-1), "RGB")
    out = np.asarray(img.resize((10, 10), Image.Resampling.BILINEAR))
    assert set(np.unique(out).tolist()) == {127, 128}
