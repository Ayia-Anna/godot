"""Fault injection for the offline GI Lab detectors. No GPU or external projects."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from contextlib import redirect_stdout, redirect_stderr
from io import StringIO

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent / "lab"))
from checks import PERF, linescore, performance, temporal, wall_metrics


class RegressionTests(unittest.TestCase):
    def test_stress_end_to_end(self):
        # Exercise the same sequence reduction, thresholds and report as run.py.
        from stress import SEQUENCES, evaluate
        def stream(file, dtype):
            name = file.stem
            a = np.full((SEQUENCES[name],108,192,3),90,dtype)
            if name.startswith("wall"):
                a[64:,36:48,48:60,0] += 8
            if name == "flags":
                a[96:192,36:48,48:60,0] += 10
            if name == "motion":
                a[:300:2,36:48,48:60,0] += 15
            if name == "mirror":
                a[48:112,36:48,108:120,1] += 24
            if file.parent.name == "candidate":
                if name == "remove":
                    a[12:20,36:48,48:60,0] += 24
                if name == "mirror":
                    a[48:112,36:48,108:120,1] = 90
                if name == "motion":
                    a[-80:,:12,:12,2] += np.arange(80,dtype=dtype)[:,None,None]//8
                if name == "wall8":
                    a[64:,36:48,132:144,0] += 5
            return a

        with TemporaryDirectory() as path, patch("stress.np.fromfile",stream), redirect_stdout(StringIO()):
            old = Path(path)
            new = old/"candidate"
            new.mkdir()
            records = ["Engine","DEVICE Mock","MEMORY "+json.dumps([[120,2048]]*8)]
            records.extend(f"SEQ {k} {n}" for k,n in SEQUENCES.items())
            for folder in (old,new):
                mismatch = int(folder==new)
                origin = f"AY_RC_ORIGIN frame=1 mixed=2 deferred=1 mismatch={mismatch} max_um={200*mismatch}"
                (folder/"engine.log").write_text("\n".join(records+[origin]))
            self.assertEqual(evaluate(old,diag=True),[])
            errors = evaluate(new,old,True)
            for cause in ("remove local RGB trajectory changed","missing glossy-only response",
                          "unstable after stopping","wall8 weak receiver or wall leak",
                          "Hybrid ray origins diverged"):
                self.assertIn(cause,errors)

    def test_ci_rejects_missing_and_alias_references(self):
        import run
        with TemporaryDirectory() as path, redirect_stderr(StringIO()):
            for args in ([],["--baseline",path],["--baseline",path,"--anchor",path]):
                with patch.object(sys,"argv",["run.py",sys.executable,path,"--ci",*args]):
                    with self.assertRaises(SystemExit) as e:
                        run.main()
                    self.assertEqual(e.exception.code,2)

    def test_wall_world_space(self):
        a = np.tile(np.arange(495) % 46, (83, 1))
        self.assertEqual(wall_metrics(a)["worst6"], 0)
        a[14:, ::3] += 60
        r = wall_metrics(a)
        self.assertEqual(r["worst_index"], 3)
        self.assertEqual(r["worst6"], 20)
        self.assertEqual(r["tint6"], 60)
        with self.assertRaises(ValueError):
            wall_metrics(a[:-1])

    def test_dark_line(self):
        a = np.full((128,256), 110.)
        self.assertEqual(linescore(a),0)
        a[:,13] = 10
        self.assertEqual(linescore(a),100)
        self.assertEqual(linescore(a.T),0)

    def test_mirror_disappears_on_return(self):
        a = np.full((56,270,480,3),110,np.uint8)
        a[49,90:175,360:420] = 0
        r = temporal(a,"gallery-mirror-live")
        self.assertEqual(r["panel_black"],1)
        self.assertEqual(r["settle64"],0)
        self.assertGreater(r["first"],0)

    def test_slow_breathing(self):
        a = np.full((192,96,160,3),105,np.uint8)
        a[:,10:50,10:50] = (105+10*np.sin(np.arange(192)*np.pi/48))[:,None,None,None]
        r = temporal(a,"room-wide-taa")
        self.assertGreater(r["breathe"],15)
        self.assertLess(r["jitter"],.3)

    def test_perf_spike_or_missing_round(self):
        with TemporaryDirectory() as tmp:
            d = Path(tmp)
            records = ["Engine","DEVICE Mock (960, 540)"]
            for k in PERF:
                for i in range(3):
                    records.append("PERF "+json.dumps([k,i,2**28,[[2,1,50,2000]]*120]))
            log = d/"engine.log"
            log.write_text("\n".join(records))
            self.assertFalse(performance(d))
            candidate = d/"new"
            candidate.mkdir()
            (candidate/"engine.log").write_text(log.read_text().replace('[2, 1, 50,','[3, 1, 50,'))
            self.assertIn(PERF[0]+" gpu_ms50",performance(candidate,d))
            log.write_text("\n".join(records[:-1]))
            with self.assertRaises(ValueError):
                performance(d)


if __name__ == "__main__":
    unittest.main()
