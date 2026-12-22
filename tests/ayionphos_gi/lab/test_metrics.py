import math
from pathlib import Path
import tempfile
import unittest

import numpy as np

from metrics import frames, spikes, warp


class TestFlicker(unittest.TestCase):
    def test_sparse_flash(self):
        a = np.full((49, 100, 100), 30, dtype=np.float32)
        a[19, 50, 50] += 34
        m = np.ones(a.shape[1:], bool)
        r, peak = spikes(a, m)
        self.assertEqual(r["worst"], 19)
        self.assertEqual(r["burst_ppm"], 100)
        self.assertEqual(r["pop999"], 0)
        self.assertEqual(peak[50, 50], 34)
        m[50, 50] = False
        self.assertEqual(spikes(a, m)[0]["burst_ppm"], 0)

    def test_step_and_quantization(self):
        a = np.array([0, 8, 16, 54, 52, 55, 54], np.float32)[:, None, None]
        r, _ = spikes(a, np.ones((1, 1), bool))
        self.assertGreater(r["jump999"], 30)
        self.assertEqual(r["burst_ppm"], 0)

    def test_projection(self):
        f = 270 / math.tan(math.radians(35))
        for kind in ("yaw", "slide"):
            h = np.array([*warp(960, 540, 12, kind), 1]).reshape(3, 3)
            q = h @ [480, 270, 1]
            shift = f * math.tan(.03) if kind == "yaw" else -f * .018 * math.sin(.755) / .27
            np.testing.assert_allclose(q[:2]/q[2], [480 + shift, 270])
            inv = np.array([*warp(960, 540, -12, kind), 1]).reshape(3, 3)
            eye = inv @ h
            np.testing.assert_allclose(eye / eye[2, 2], np.eye(3), atol=1e-10)

    def test_truncated(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "still.rgb"
            np.array([960, 540], "<u4").tofile(p)
            with self.assertRaises(ValueError):
                frames(p)


if __name__ == "__main__":
    unittest.main()
