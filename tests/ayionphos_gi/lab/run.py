from pathlib import Path
import argparse
import html
import json
import subprocess
import sys

import numpy as np
from PIL import Image

from metrics import frames, motion_metrics

ROOT = Path(__file__).resolve().parent
LAB = "sweep-hybrid sweep-off sweep-live sweep-baked diffuse-nogloss diffuse-off yaw-hybrid yaw-nogloss still-hybrid cut-hybrid near-hybrid relight-hybrid door-hybrid block-hybrid emit-hybrid move-hybrid remove-hybrid wall-baked wallbase-baked yawdiff-nogloss yawdiff-off yawlight-hybrid".split()
ROOM = "yaw-hybrid slide-hybrid yaw-nogloss yaw-off yaw-norc still-hybrid yaw-live yaw-baked".split()


def render(engine, group, folder, size, cases):
    folder.mkdir(parents=True, exist_ok=False)
    cmd = [str(engine.resolve()), "--path", str(ROOT), "--resolution", size,
           "--rendering-driver", "vulkan", "--disable-vsync", "--fixed-fps", "60",
           "--script", str(ROOT / "capture.gd"), "--", str(folder.resolve()), group, *cases]
    with (folder / "engine.log").open("wb") as log:
        subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, timeout=900, check=True)


def mean_image(folder, name, start=72):
    return frames(folder / (name + ".rgb"))[start:start+8].mean(0, dtype=np.float32)


def evaluate_scene(d):
    def image(name, start=72):
        return mean_image(d, name, start)

    def mae(a, b):
        return abs(a-b).mean()

    base = image("sweep-hybrid")
    emit = image("emit-hybrid")
    wall = image("wall-baked") - image("wallbase-baked")
    h, w = base.shape[:2]
    bay = wall[int(.28*h):int(.50*h), int(.516*w):int(.617*w)]
    lit = image("relight-hybrid")
    door = image("door-hybrid")
    # The moving door clears the center strip. Measure only the vacated area.
    roi = np.s_[int(.40*h):int(.80*h), int(.47*w):int(.53*w)]
    r = .066 * h
    x = .5*w - 2.5*1.03*h / (2*np.tan(np.deg2rad(35))*3.267)
    mirror = np.s_[int(.603*h-r):int(.603*h+r),int(x-r):int(x+r)]
    return {
        "mirror_change": mae(image("yaw-hybrid")[mirror], image("yaw-nogloss")[mirror]),
        "yawlight_recovery": mae(base, image("yawlight-hybrid")),
        "diffuse_change": mae(image("diffuse-nogloss"), image("diffuse-off")),
        "gi_change": mae(base, image("sweep-off")),
        "gloss_change": mae(image("yaw-hybrid"), image("yaw-nogloss")),
        "emission_red": (emit - image("block-hybrid")).mean(axis=(0,1))[0],
        "block_delta": mae(base, image("block-hybrid")),
        "move_effect": mae(emit, image("move-hybrid")),
        "clear_residual": mae(base, image("remove-hybrid")),
        "wall_red": abs((bay[:,:,0]-bay[:,:,1]).mean()),
        "cut_recovery": mae(base, image("cut-hybrid")),
        "approach_recovery": mae(base, image("near-hybrid")),
        "door_motion": mae(door, image("door-hybrid",0)),
        "door_residual": mae(door[roi], base[roi]),
        "light_step": mae(lit, image("relight-hybrid",24)),
        "light_recovery": mae(lit, base),
    }


def analyze(folder, room=False, baseline=None, keep=False):
    cases = ROOM if room else LAB
    lines = (folder / "engine.log").read_text(encoding="utf-8", errors="replace").splitlines()
    if any("ERROR:" in line for line in lines):
        raise ValueError(f"Renderer or script error in {folder}/engine.log")
    results = [json.loads(s[11:]) for s in lines if s.startswith("LAB_RESULT ")]
    if [k for k, t in results] != cases:
        raise ValueError("Incomplete or unexpected capture sequence")
    device = next(s[11:] for s in lines if s.startswith("LAB_DEVICE "))
    ref = json.loads((baseline / "report.json").read_text(encoding="utf8")) if baseline else {}
    if ref and (ref["device"] != device or list(ref["cases"]) != cases):
        raise ValueError("Baseline GPU, resolution or case list differs")
    errors = []
    report = dict(device=device, engine=lines[0], reference=str(baseline or ""), cases={}, failures=errors)
    for name, times in results:
        path = folder / (name + ".rgb")
        data = frames(path)
        start = np.array(data[0], dtype=np.float32)
        if start.std() < 4 or start.mean() < 3 or start.mean() > 252:
            errors.append(name + " blank or clipped")
        if len(times) != 48 or min(times) <= 0:
            errors.append(name + " GPU timestamps unavailable")
        row = dict(gpu_ms=np.median(times), luma=start.mean())
        report["cases"][name] = row
        if name.split("-")[0] in ("still", "yaw", "slide", "sweep", "diffuse", "yawdiff"):
            row.update(motion_metrics(path, room, baseline))
        if not room and name in ("yaw-hybrid", "yawdiff-nogloss", "still-hybrid", "diffuse-nogloss"):
            if row["sigma"] > .65 or row["burst_ppm"] > 6000 or row["pop999"] > 6 or row["mae"] > .65:
                errors.append(name + " excessive temporal noise")
        if room and name in ("yaw-hybrid", "slide-hybrid", "yaw-live", "yaw-baked", "yaw-norc"):
            if row["peak"] > 32 or row["pop999"] > 6 or row["burst_ppm"] > 6000 or row["mae"] > .65:
                errors.append(name + " excessive local flicker")
        if room and name == "still-hybrid" and (row["mae"] > .25 or row["sigma"] > .65):
            errors.append(name + " stationary noise")
        # Compare settled color and temporal behavior separately. Preserve the small
        # reference images even when the large RGB streams are discarded.
        for i in (0, 24, 48, 72):
            file = f"{name}-{i}.png"
            img = mean_image(folder, name, i)
            Image.fromarray(np.rint(img).astype(np.uint8)).save(folder / file)
            if ref:
                with Image.open(baseline / file) as prev:
                    diff = abs(img - np.asarray(prev))
                worst = max(t.mean() for r in np.array_split(diff, 6) for t in np.array_split(r, 8, axis=1))
                if diff.mean() > 4 or worst > 16:
                    errors.append(f"{name} frame {i} color or local tile drift")
                    Image.fromarray(np.clip(diff*4,0,255).astype(np.uint8)).save(folder / ("delta-"+file))
        if ref:
            old = ref["cases"][name]
            for key, slack in {"sigma":.12, "mae":.12, "pop999":2, "jump999":3,
                               "return_mae":.3, "burst_ppm":1600, "settle":.35,
                               "peak":8, "edges999":6, **{k:3 for k in row if k.startswith("ball_")}}.items():
                if key in row and row[key] > old[key]*1.25 + slack:
                    errors.append(f"{name} {key} regressed")
        del data
    if not room:
        s = evaluate_scene(folder)
        report["scene"] = s
        for key, limit in {"mirror_change":.2, "diffuse_change":2, "gi_change":2, "gloss_change":.15,
                           "emission_red":.4, "move_effect":.15, "door_motion":1, "light_step":15}.items():
            if s[key] < limit:
                errors.append(key + " missing response")
        for key, limit in {"yawlight_recovery":6, "clear_residual":1.2, "cut_recovery":1, "approach_recovery":1.5,
                           "wall_red":5, "door_residual":12, "light_recovery":6}.items():
            if s[key] > limit or (ref and s[key] > ref["scene"][key] * 1.35 + .6):
                errors.append(key + " excessive residual")
    save(folder, report)
    if not keep and not errors:
        for k in cases:
            (folder / (k + ".rgb")).unlink()
    return errors


def save(folder, report):
    text = json.dumps(report, indent=2, default=float, allow_nan=False)
    (folder / "report.json").write_text(text, encoding="utf8")
    template = (ROOT / "report.html").read_text(encoding="utf8")
    (folder / "index.html").write_text(template.replace("__DATA__", text.replace("<", "\\u003c")), encoding="utf8")
    print(folder, "FAIL" if report["failures"] else "PASS", report["failures"], flush=True)



GROUPS = ["lab", "room", "wide", "history", "lifecycle", "dynamic", "perf"]


def execute(args, group):
    import checks
    dest = args.out / group
    ref = args.baseline / group if args.baseline else None
    if group in ("lab", "room"):
        render(args.engine, group, dest, args.size, ROOM if group == "room" else LAB)
        return analyze(dest, group=="room", ref, args.keep)
    if group == "wide":
        cmd = [sys.executable, str(ROOT / "wide/run.py"), str(args.engine), str(dest),
               "--size", args.size, "--suite", "visuals"]
        if ref:
            cmd.extend(["--baseline",str(ref)])
        if args.keep:
            cmd.append("--keep-raw")
        status = subprocess.run(cmd, timeout=1100)
        errors = json.loads((dest/"report.json").read_text())["failures"]
        if not errors:
            status.check_returncode()
        return errors
    dest.mkdir()
    cases = {"history":checks.HISTORY, "lifecycle":checks.STATES, "dynamic":checks.DYNAMIC, "perf":checks.PERF}[group]
    extra = ["--ay-gi-profile", "--ay-ray-stats"] if args.diag else []
    cmd = [str(args.engine.resolve()), "--path", str(ROOT), "--resolution", args.size,
           "--rendering-driver","vulkan","--disable-vsync","--fixed-fps","60",
           "--script",str(ROOT/(group+".gd")),"--",str(dest.resolve()),*cases,*extra]
    with (dest/"engine.log").open("wb") as log:
        subprocess.run(cmd,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=1800)
    if group=="history":
        return checks.history(dest,ref,args.keep)
    if group=="lifecycle":
        return checks.lifecycle(dest,ref)
    if group=="dynamic":
        return checks.dynamic(dest,ref)
    return checks.performance(dest,ref)


def summary(folder, results):
    links = []
    for group, errors in results.items():
        target = "index.html" if (folder/group/"index.html").exists() else "engine.log"
        status = html.escape(" / ".join(errors) or "PASS")
        links.append(f'<li><a href="{group}/{target}">{group}</a> · {status}</li>')
    (folder/"summary.json").write_text(json.dumps(results,indent=2),encoding="utf8")
    (folder/"index.html").write_text('<meta charset="utf-8"><style>body{margin:5%;font:18px/2 system-ui}</style>'
        '<h1>Ayionphos GI Lab</h1><ul>'+"".join(links)+"</ul>", encoding="utf8")


def main():
    import hashlib
    import re
    import traceback
    p=argparse.ArgumentParser(description="Run only the self-contained GI Lab project.")
    p.add_argument("engine",type=Path)
    p.add_argument("out",type=Path)
    p.add_argument("--suite",choices=["all","visual",*GROUPS], default="all")
    p.add_argument("--size",default="960x540")
    p.add_argument("--baseline",type=Path)
    p.add_argument("--keep",action="store_true")
    p.add_argument("--diag",action="store_true",help="Pass --ay-gi-profile and --ay-ray-stats to the engine")
    a=p.parse_args()
    if not a.engine.is_file() or not re.fullmatch(r"[0-9]+x[0-9]+",a.size):
        p.error("Specify the engine executable and WIDTHxHEIGHT")
    w,h=map(int,a.size.split("x"))
    if h<270 or abs(w/h-16/9)>.005:
        p.error("Calibrated views require 16:9, at least 480x270")
    a.out.mkdir(parents=True,exist_ok=False)
    with (a.out/"import.log").open("wb") as log:
        subprocess.run([str(a.engine.resolve()),"--path",str(ROOT),"--headless","--import"],
                       stdout=log,stderr=subprocess.STDOUT,timeout=300,check=True)
    if b"ERROR:" in (a.out/"import.log").read_bytes():
        raise RuntimeError("Resource import failed. See import.log")
    files = {f.relative_to(ROOT).as_posix():hashlib.sha256(f.read_bytes()).hexdigest()
             for f in ROOT.rglob("*") if f.is_file() and f.suffix in
             {".godot",".gd",".tscn",".tres",".res",".gdshader",".py",".import"}
             and ".godot" not in f.relative_to(ROOT).parts and not f.is_relative_to(a.out.resolve())}
    manifest = dict(size=a.size,engine=str(a.engine.resolve()),files=files)
    (a.out/"manifest.json").write_text(json.dumps(manifest,indent=2),encoding="utf8")
    if a.baseline:
        other=json.loads((a.baseline/"manifest.json").read_text(encoding="utf8"))
        if files!=other["files"] or a.size!=other["size"]:
            raise ValueError("Fixture, scripts or resolution changed. Re-run reference engine first.")
    groups=GROUPS if a.suite=="all" else GROUPS[:-1] if a.suite=="visual" else [a.suite]
    results={}
    for group in groups:
        try:
            results[group]=execute(a,group)
        except Exception as exc:
            traceback.print_exc()
            results[group]=[str(exc)]
        summary(a.out,results)
    return int(any(results.values()))


if __name__=="__main__":
    sys.exit(main())
