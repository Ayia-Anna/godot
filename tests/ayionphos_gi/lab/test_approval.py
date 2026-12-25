import json
from pathlib import Path
import tempfile
import unittest

import numpy as np
from PIL import Image

import baselines
import spots


class ApprovalTests(unittest.TestCase):
    def test_frozen_pair(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            src = base / "raw"
            group = src / "stress"
            group.mkdir(parents=True)
            engine = base / "engine.exe"
            engine.write_bytes(b"fixture")
            for name in ("summary.json", "index.html", "review.html", "stress/engine.log", "stress/index.html", "stress/curves.npz"):
                (src / name).write_text("test")
            (group / "report.json").write_text('{"failures":[]}')
            (group / "test.png").write_bytes(b"frame")
            manifest = dict(engine=str(engine), binary_sha256=baselines.digest(engine),
                            diag=False, files={}, size="960x540", test_dynamic_bounce="0")
            verdict = dict(suite="all", state="CAPTURED", complete=True, groups={"stress": []})
            groups = ["stress"]

            def seal(name, role, capture):
                (src / "manifest.json").write_text(json.dumps(dict(manifest, capture_id=capture)))
                (src / "verdict.json").write_text(json.dumps(verdict))
                baselines.freeze(src, base / name, role, "test", "synthetic fixture", groups)
                return base / name

            previous = seal("p", "previous", "one")
            anchor = seal("a", "anchor", "two")
            copied = seal("copy", "anchor", "one")
            baselines.check_pair(previous, anchor, groups)
            with self.assertRaises(ValueError):
                baselines.check_pair(previous, copied, groups)
            with self.assertRaises(ValueError):
                baselines.check_pair(anchor, previous, groups)
            with self.assertRaises(FileExistsError):
                seal("p", "previous", "three")
            verdict["groups"]["stress"] = ["leak"]
            with self.assertRaises(ValueError):
                seal("bad", "previous", "three")
            image = anchor / "stress/curves.npz"
            image.chmod(0o644)
            image.write_bytes(b"tampered")
            with self.assertRaises(ValueError):
                baselines.check_pair(previous, anchor, groups)


class SpotTests(unittest.TestCase):
    def test_injected_defects(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            names = ("bottle-original chart-original bottle-muted chart-paper "
                     "cabinet-original cabinet-zero bed-original bed-zero").split()
            lines = ["engine", "DEVICE test"] + [f"SHOT {s}" for s in names]
            lines += [f"BAKE {s} .08 {i}" for i, s in enumerate(["original", "muted", "paper", "whitebox"])]
            lines += [f"GEOMETRY {s} 2 0.01" for s in ("paper", "bed", "cabinet")]
            (folder / "engine.log").write_text("\n".join(lines))
            for name, value in zip(names, (150, 100, 50, 45, 105, 100, 75, 55)):
                Image.fromarray(np.full((270, 480, 3), value, np.uint8)).save(folder / (name + ".png"))
            self.assertEqual(spots.evaluate(folder, None), [])
            for name, value, key in [("bottle-original", 50, "left"), ("chart-original", 150, "paper"),
                                     ("cabinet-original", 174, "glass"), ("bed-original", 135, "floor"),
                                     ("bed-original", 20, "floor")]:
                path = folder / (name + ".png")
                original = path.read_bytes()
                Image.new("RGB", (480, 270), (value,) * 3).save(path)
                self.assertIn(key + " abnormal bounce", spots.evaluate(folder, None))
                path.write_bytes(original)
