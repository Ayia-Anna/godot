"""GI Lab continuous trajectories. Measurements in display code values."""
import json
import re
import numpy as np

from checks import load_run, write_report
from guard import drift_curve, transition_error

SEQUENCES = dict(motion=420, remove=96, toggle=192, scale=192, flags=240, churn=128,
                 wall4=128, wall8=128, wall16=128, mirror=192, matte=192, boundary=128,
                 multi2=240, multi3=240, multi4=240)


def origins(lines):
    pattern = r"AY_RC_ORIGIN frame=\d+ mixed=(\d+) deferred=(\d+) mismatch=(\d+) max_um=(\d+)"
    rows = [tuple(map(int, m.groups())) for line in lines if (m := re.fullmatch(pattern, line))]
    if not rows:
        raise ValueError("Missing Hybrid origin counters (requires instrumented build)")
    mixed, deferred, mismatch, maximum = zip(*rows)
    return dict(samples=len(rows), mixed=sum(mixed), deferred=sum(deferred),
                mismatch=sum(mismatch), max_um=max(maximum))


def evaluate(folder, baseline=None, diag=False):
    lines, ref, result = load_run(folder, baseline, list(SEQUENCES))
    if [s for s in lines if s.startswith("SEQ ")] != [f"SEQ {k} {v}" for k,v in SEQUENCES.items()]:
        raise ValueError("Incomplete or reordered stress run")
    fail = result["failures"]
    rows = result["cases"]
    curves = {}
    for name, count in SEQUENCES.items():
        raw = np.fromfile(folder / (name+".rgb"), np.uint8)
        a = raw.reshape(count,9,12,16,12,3).mean((2,4), dtype=np.float32)
        curves[name] = a
        row = rows[name] = dict(min_luma=float(a.mean((1,2,3)).min()))
        if row["min_luma"] < 2:
            fail.append(name+" blackout")
        if baseline:
            with np.load(baseline/"curves.npz") as old:
                row["trajectory_error"] = transition_error(a,old[name])
            if row["trajectory_error"] > (12 if name in ("boundary","scale","toggle") else 6):
                fail.append(name+" local RGB trajectory changed")
        if name.startswith("multi"):
            # Exclude the stop transition from the travel and stationary pulse maxima.
            def pulse(series):
                d = np.diff(series, axis=0)
                return float(np.where(d[1:] * d[:-1] < 0, np.minimum(np.abs(d[1:]), np.abs(d[:-1])), 0).max())

            row.update(drift=drift_curve(a[-80:]), travel_pulse=pulse(a[:120]), stopped_pulse=pulse(a[120:]),
                       stop_jump=np.abs(np.diff(a[120:137], axis=0)).max())
            if row["drift"] > 4:
                fail.append(name+" unstable after stopping")
            if baseline:
                for key in ("drift", "travel_pulse", "stopped_pulse", "stop_jump"):
                    if row[key] > ref["cases"][name][key] + 0.5:
                        fail.append(name+" "+key)
        if name.startswith("wall"):
            delta = a[-16:].mean(0)-a[32:48].mean(0)
            red = delta[...,0]-delta[...,1]
            row.update(lit=red[1:6,3:7].max(), leak=red[1:6,10:13].max())
            if row["lit"] < 1 or row["leak"] > 1.5:
                fail.append(name+" weak receiver or wall leak")
        if name in ("toggle","scale","mirror","matte"):
            row["recovery"] = transition_error(a[-8:].mean(0),a[32:40].mean(0))
            if row["recovery"] > 8:
                fail.append(name+" residual after restore")
    np.savez_compressed(folder/"curves.npz",**curves)
    motion = curves["motion"]
    rows["motion"].update(drift=drift_curve(motion[-80:]), response=np.ptp(motion[:300],0).max())
    if rows["motion"]["drift"] > 4:
        fail.append("unstable after stopping")
    if rows["motion"]["response"] < 5:
        fail.append("motion unresponsive")
    # Compare to the empty chamber after removal, before changing RC.
    empty = curves["toggle"][32:40].mean(0)
    rows["remove"]["tail"] = transition_error(curves["remove"][-8:].mean(0),empty)
    if rows["remove"]["tail"] > 4:
        fail.append("residual after clear")
    flags = curves["flags"]
    for i in range(2):
        d = flags[128+i*48:144+i*48].mean(0)-flags[32+i*48:48+i*48].mean(0)
        key = ("cast_off_red","cast_on_red")[i]
        rows["flags"][key] = (d[...,0]-d[...,1]).max()
        if rows["flags"][key] < 2:
            fail.append("emission lost "+key)
    def green(name):
        a = curves[name][:,2:7,8:14]
        d = a[96:112].mean(0)-a[32:48].mean(0)
        return d[...,1]-d[...,0]
    rows["mirror"]["gloss_only"] = (green("mirror")-green("matte")).max()
    if rows["mirror"]["gloss_only"] < 2:
        fail.append("missing glossy-only response")
    mem = np.array(json.loads(next(s[7:] for s in lines if s.startswith("MEMORY "))))
    if mem.shape != (8,2) or not np.isfinite(mem).all():
        raise ValueError("Missing lifecycle measurements")
    rows["churn"].update(samples=mem.tolist(), growth=(mem[-1]-mem[1]).tolist())
    if np.any(mem[-1]-mem[1] > [32,8*1024**2]):
        fail.append("mesh churn object or memory growth")
    if diag:
        stats = result["rc_origin"] = origins(lines)
        if not stats["mixed"] or not stats["deferred"]:
            fail.append("Hybrid origin coverage incomplete")
        if stats["mismatch"]:
            fail.append("Hybrid ray origins diverged")
    return write_report(folder,result)

