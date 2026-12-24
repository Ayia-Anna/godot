import argparse
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

import boiler
import run
from guard import hotspots, injected_checks, largest_blob, window_peak, repeat_failures
from stress import origins


class GuardTests(unittest.TestCase):
    def test_boiler_cache_controls(self):
        shots = "base roll reverse repeat black nogloss nogloss_roll norc norc_roll repeat_end"
        states = "saved original black_bake dielectric metal"
        lines = (["SHOT " + k for k in shots.split()] + ["METAL " + k for k in states.split()]
                 + ["CONTROL dielectric_norc", "IDENTICAL_METAL false"])

        def check(**changes):
            values = dict(norc=17, dielectric=74, dielectric_norc=17)
            values.update(changes)

            def sample(folder, name, angle):
                return np.full((175, 36), values.get(name, 19), dtype=float)

            report = dict(cases={}, failures=[])
            with patch.object(boiler, "load_run", return_value=(lines, {}, report)), \
                    patch.object(boiler, "patch", sample), patch.object(boiler, "write_report"):
                boiler.evaluate(None, None)
            return report["failures"]

        self.assertEqual(check(), [])  # A dark metal wall can have a small RC gain.
        self.assertEqual(check(dielectric_norc=74), ["lost cached illumination on dielectric"])
        self.assertEqual(check(metal=74), ["metal reflects like a diffuse surface"])
        self.assertEqual(check(saved=56), ["saved wall differs from fresh bake"])
        self.assertIn("missing diffuse control", check(dielectric=19))
        lines.remove("CONTROL dielectric_norc")
        with self.assertRaisesRegex(ValueError, "Incomplete dielectric"):
            check()

    def test_faults(self):
        sample = np.random.default_rng(7).integers(32,200,(108,192,3),dtype=np.uint8)
        checks = injected_checks(sample)
        self.assertTrue(all(checks.values()), checks)

    def test_shifted_and_masked(self):
        a = np.zeros((130,36,76),np.uint8)
        for i in range(8):
            a[1+16*i,4:8,4*i:4*i+4] = 20
        mask = np.ones_like(a[0],bool)
        self.assertFalse(repeat_failures(hotspots(a,mask)))
        mask[:12] = False
        self.assertEqual(hotspots(a,mask)["repeat_max"],0)

    def test_window_and_row_wrap(self):
        y,x = np.array([0,1,2,3]),np.array([63,0,1,2])
        self.assertEqual(largest_blob(y,x,64),3)
        self.assertEqual(window_peak(y,x,64),4)
        self.assertEqual(window_peak(y,x,32),3)

    def test_missing_instrumentation(self):
        with self.assertRaises(ValueError):
            origins([])
        row = origins(["AY_RC_ORIGIN frame=0 mixed=2 deferred=1 mismatch=1 max_um=211"])
        self.assertEqual(row["mismatch"],1)

    def test_summary(self):
        with tempfile.TemporaryDirectory() as temp:
            a = argparse.Namespace(out=Path(temp),baseline=None,anchor=None,suite="all",diag=False)
            results = {g:[] for g in run.GROUPS}
            self.assertEqual(run.summary(a,results,True),"CAPTURED")
            a.baseline = Path("previous")
            self.assertEqual(run.summary(a,results,True),"SINGLE_REFERENCE")
            a.anchor = Path("long")
            self.assertEqual(run.summary(a,{},True),"FAILED")
            self.assertEqual(run.summary(a,results,True),"PASS")
            self.assertEqual(run.summary(a,{**results,"room":["anchor: noise"]},True),"FAILED")
            a.suite = "room"
            self.assertEqual(run.summary(a,{"room":[]},True),"PASS")
            self.assertFalse(json.loads((a.out/"verdict.json").read_text())["release"])

    def test_both_references_see_identical_bytes(self):
        with tempfile.TemporaryDirectory() as temp:
            a = argparse.Namespace(out=Path(temp),baseline=Path("old"),anchor=Path("long"),diag=False,keep=False)
            seen = []
            def capture(args,group,dest):
                dest.mkdir()
                (dest/"source.rgb").write_bytes(b"sample")
            def measure(group,dest,ref,diag):
                seen.append((ref,(dest/"source.rgb").read_bytes()))
                return ["drift"] if ref.parent == a.anchor else []
            with patch.object(run,"capture_group",capture),patch.object(run,"measure",measure):
                self.assertEqual(run.execute(a,"room"),["anchor: drift"])
            self.assertEqual(seen,[(Path("long/room"),b"sample"),(Path("old/room"),b"sample")])

