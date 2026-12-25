from pathlib import Path
import argparse
import os
import html
import json
import subprocess
import sys
import uuid

import numpy as np
from PIL import Image

from guard import injected_checks, paired_image, repeat_failures
from metrics import frames, motion_metrics

ROOT = Path(__file__).resolve().parent
LAB = "sweep-hybrid sweep-off sweep-live sweep-baked diffuse-nogloss diffuse-off yaw-hybrid yaw-nogloss still-hybrid cut-hybrid near-hybrid relight-hybrid door-hybrid block-hybrid emit-hybrid move-hybrid remove-hybrid wall-baked wallbase-baked yawdiff-nogloss yawdiff-off yawlight-hybrid".split()
ROOM = "yaw-hybrid slide-hybrid yaw-nogloss yaw-off yaw-norc still-hybrid yaw-live yaw-baked slow-hybrid brake-hybrid still-nogloss still-norc".split()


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
        if name.split("-")[0] in ("still", "yaw", "slide", "sweep", "diffuse", "yawdiff", "slow", "brake"):
            row.update(motion_metrics(path, room, baseline))
        if not room and name in ("yaw-hybrid", "yawdiff-nogloss", "still-hybrid", "diffuse-nogloss"):
            if row["sigma"] > .65 or row["burst_ppm"] > 6000 or row["pop999"] > 6 or row["mae"] > .65:
                errors.append(name + " excessive temporal noise")
        if room and name in ("yaw-hybrid", "slide-hybrid", "yaw-live", "yaw-baked", "yaw-norc"):
            if row["peak"] > 32 or row["pop999"] > 6 or row["burst_ppm"] > 6000 or row["mae"] > .65:
                errors.append(name + " excessive local flicker")
        if room and name.startswith("still-"):
            errors.extend(name+" "+e for e in repeat_failures(row))
        if room and name == "still-hybrid" and (row["burst_ppm"]>150 or row["blob"]>=16):
            errors.append(name+" stationary flash")
        if room and name in ("slow-hybrid","brake-hybrid") and row["burst_ppm"]>6000:
            errors.append(name+" trajectory flash")
        if room and name == "still-hybrid" and (row["mae"] > .25 or row["sigma"] > .65):
            errors.append(name + " stationary noise")
        if room and name == "still-hybrid":
            report["injected_checks"] = injected_checks(data[0])
            errors.extend("detector missed "+k for k,v in report["injected_checks"].items() if not v)
        # Compare settled color and temporal behavior separately. Preserve the small
        # reference images even when the large RGB streams are discarded.
        for i in (0, 24, 48, 72):
            file = f"{name}-{i}.png"
            img = mean_image(folder, name, i)
            Image.fromarray(np.rint(img).astype(np.uint8)).save(folder / file)
            if ref:
                with Image.open(baseline / file) as prev:
                    diff = abs(img - np.asarray(prev))
                    for issue in paired_image(img, np.asarray(prev)):
                        errors.append(f"{name} frame {i} {issue}")
                worst = max(t.mean() for r in np.array_split(diff, 6) for t in np.array_split(r, 8, axis=1))
                if diff.mean() > 4 or worst > 16:
                    errors.append(f"{name} frame {i} color or local tile drift")
                    Image.fromarray(np.clip(diff*4,0,255).astype(np.uint8)).save(folder / ("delta-"+file))
        if ref:
            old = ref["cases"][name]
            if "coverage" in row and row["coverage"] < old["coverage"]*.9:
                errors.append(name+" receiver area shrank")
            still = name.startswith("still-")
            burst_slack = 50 if still else (350 if name.startswith("slide") else 200)
            for key, slack in {"sigma":.12, "mae":.12, "pop999":2, "jump999":3,
                               "return_mae":.3, "burst_ppm":burst_slack, "pop_ppm":3 if still else 45,
                               "blob":8 if still else 40, "win32":12 if still else 45,
                               "win64":16 if still else 60, "repeat_max":3 if still else 6, "settle":.35,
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
    print(folder, "FAIL" if report["failures"] else "MEASURED", report["failures"], flush=True)



GROUPS = ["lab", "room", "wide", "history", "lifecycle", "dynamic", "stress", "spots", "perf"]


def capture_group(args, group, dest):
    import checks
    from wide import run as wide
    if group in ("lab", "room"):
        render(args.engine, group, dest, args.size, ROOM if group == "room" else LAB)
        return
    if group=="wide":
        cfg=argparse.Namespace(engine=args.engine,out=dest,size=args.size)
        modes=wide.VISUAL+["dynamic","hold","relight"]
        lines=wide.capture(cfg,modes)
        if ([json.loads(s[10:])[0] for s in lines if s.startswith("AY_RESULT ")] !=
                [m for m in modes if m!="dynamic"] or not (dest/"clear_95.png").exists()):
            raise ValueError("Incomplete wide capture")
        return
    dest.mkdir()
    cases = {"history":checks.HISTORY,"lifecycle":checks.STATES,"dynamic":checks.DYNAMIC,
             "perf":checks.PERF,"spots":[],"desk":[],"boiler":[],"material_perf":[],"stress":[]}[group]
    extra = ["--ay-gi-profile","--ay-ray-stats"] if args.diag else []
    if group == "lifecycle":
        extra.append("--ay-bake-stats")
    cmd = [str(args.engine.resolve()),"--path",str(ROOT),"--resolution",args.size,
           "--rendering-driver","vulkan","--disable-vsync","--fixed-fps","60",
           "--script",str(ROOT/(group+".gd")),"--",str(dest.resolve()),*cases,*extra]
    with (dest/"engine.log").open("wb") as log:
        subprocess.run(cmd,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=1800)


def measure(group,dest,ref,diag):
    import checks
    from wide import run as wide
    if group in ("lab","room"):
        return analyze(dest,group=="room",ref,True)
    if group=="wide":
        wide.analyze(dest,(dest/"engine.log").read_text(encoding="utf8",errors="replace").splitlines(),ref)
        return json.loads((dest/"report.json").read_text())["failures"]
    if group=="history":
        return checks.history(dest,ref,True)
    if group=="stress":
        from stress import evaluate
        return evaluate(dest,ref,diag)
    if group=="spots":
        from spots import evaluate
        return evaluate(dest, ref)
    if group=="desk":
        from desk import evaluate
        return evaluate(dest, ref)
    if group=="boiler":
        from boiler import evaluate
        return evaluate(dest, ref)
    if group=="material_perf":
        from material_perf import evaluate
        return evaluate(dest)
    return {"perf":checks.performance,"dynamic":checks.dynamic,"lifecycle":checks.lifecycle}[group](dest,ref)


def execute(args,group):
    dest=args.out/group
    capture_group(args,group,dest)
    issues=[]
    # Compare exactly the same recorded input to both references. Preserve
    # separate reports and crops so one comparison cannot overwrite the other.
    if args.anchor:
        import shutil
        alt=args.out/"anchor"/group
        alt.mkdir(parents=True)
        for f in dest.iterdir():
            if f.is_file():
                if f.suffix==".rgb":
                    try:
                        (alt/f.name).hardlink_to(f)
                    except OSError:
                        shutil.copyfile(f,alt/f.name)
                else:
                    shutil.copyfile(f,alt/f.name)
        issues.extend("anchor: "+s for s in measure(group,alt,args.anchor/group,args.diag))
        for f in alt.glob("*.rgb"):
            f.unlink()
    ref=args.baseline/group if args.baseline else None
    issues.extend(measure(group,dest,ref,args.diag))
    if not args.keep and not issues:
        for f in dest.glob("*.rgb"):
            f.unlink()
    return issues


def selected_groups(suite):
    return GROUPS if suite=="all" else GROUPS[:-1] if suite=="visual" else [suite]


def summary(args,results,complete=False):
    paired=bool(args.baseline and args.anchor)
    state=("FAILED" if any(results.values()) or (complete and set(results)!=set(selected_groups(args.suite))) else "RUNNING" if not complete else
           "CAPTURED" if not args.baseline else "SINGLE_REFERENCE" if not paired else
           "DIAGNOSTIC" if args.diag else "PASS")
    links=[]
    for group,errors in results.items():
        target="index.html" if (args.out/group/"index.html").exists() else "engine.log"
        status=html.escape(" / ".join(errors) or "MEASURED")
        extra=f' · <a href="anchor/{group}/index.html">长期基线</a>' if args.anchor else ""
        links.append(f'<li><a href="{group}/{target}">{group}</a>{extra} · {status}</li>')
    (args.out/"summary.json").write_text(json.dumps(results,indent=2),encoding="utf8")
    (args.out/"verdict.json").write_text(json.dumps(dict(state=state,complete=complete,
        suite=args.suite,release=state=="PASS" and args.suite=="all" and getattr(args, "reviewed_pair", False),groups=results),indent=2),encoding="utf8")
    (args.out/"index.html").write_text('<meta charset="utf-8"><style>body{margin:5%;font:18px/2 system-ui}</style>'
        f'<h1>Ayionphos GI Lab · {args.suite} · {state}</h1><p>只有 all 双基线 PASS 可用于完整回归验收。</p><ul>'
        +(" <a href='review.html'>画质复核</a>" if complete else "")+"".join(links)+"</ul>",encoding="utf8")
    return state


def fingerprint(path):
    import hashlib
    h=hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda:f.read(1048576),b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    import re
    import traceback
    p=argparse.ArgumentParser(description="Run only the self-contained GI Lab project.")
    p.add_argument("engine",type=Path)
    p.add_argument("out",type=Path)
    p.add_argument("--suite",choices=["all","visual","material_perf","boiler","desk",*GROUPS],default="all")
    p.add_argument("--size",default="960x540")
    p.add_argument("--baseline",type=Path)
    p.add_argument("--anchor",type=Path,help="Reviewed long-term reference")
    p.add_argument("--ci",action="store_true",help="Require both references")
    p.add_argument("--keep",action="store_true")
    p.add_argument("--diag",action="store_true")
    a=p.parse_args()
    if not a.engine.is_file() or not re.fullmatch(r"[0-9]+x[0-9]+",a.size):
        p.error("Specify engine and WIDTHxHEIGHT")
    w,h=map(int,a.size.split("x"))
    if h<270 or abs(w/h-16/9)>.005:
        p.error("Calibrated views require 16:9, at least 480x270")
    if a.suite=="desk" and a.size!="1152x648":
        p.error("Use --size 1152x648 for the calibrated desk view")
    if a.suite=="boiler" and a.size!="2048x1152":
        p.error("Use --size 2048x1152 for the calibrated boiler wall ROI")
    if a.suite=="material_perf" and (a.ci or a.baseline or a.anchor):
        p.error("material_perf compares modes within one run. Use perf for cross-build CI.")
    if a.ci and not (a.baseline and a.anchor):
        p.error("--ci requires --baseline and --anchor")
    if a.anchor and (not a.baseline or a.anchor.resolve()==a.baseline.resolve()):
        p.error("Use separate previous and long-term references")
    if a.diag and a.suite not in ("history","stress","dynamic","lifecycle"):
        p.error("Use --diag with history, stress, dynamic or lifecycle")
    a.reviewed_pair = False
    if a.anchor and a.suite == "all":
        from baselines import check_pair
        try:
            check_pair(a.baseline, a.anchor, GROUPS)
        except (ValueError, KeyError, OSError) as exc:
            p.error(f"Full comparisons require independent frozen reviews: {exc}")
        a.reviewed_pair = True
    if a.out.resolve().is_relative_to(ROOT):
        p.error("Keep captures outside the test project")
    # Both import and shader caches are shared across binaries. Hold until exit.
    (ROOT / ".godot").mkdir(exist_ok=True)
    lock = (ROOT / ".godot" / "gi-lab.lock").open("a+b")
    try:
        if sys.platform == "win32":
            import msvcrt
            lock.seek(0)
            msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
        else:
            import fcntl
            fcntl.flock(lock,fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        p.error("GI Lab busy. Run captures sequentially.")
    a.out.mkdir(parents=True,exist_ok=False)
    summary(a,{})
    with (a.out/"import.log").open("wb") as log:
        subprocess.run([str(a.engine.resolve()),"--path",str(ROOT),"--headless","--import"],
                       stdout=log,stderr=subprocess.STDOUT,timeout=300,check=True)
    if b"ERROR:" in (a.out/"import.log").read_bytes():
        raise RuntimeError("Resource import failed. See import.log")
    files={f.relative_to(ROOT).as_posix():fingerprint(f) for f in ROOT.rglob("*")
           if f.is_file() and f.suffix in {".godot",".gd",".tscn",".tres",".res",".gdshader",".py",".import",".png"}
           and not set(f.relative_to(ROOT).parts)&{".godot","results"}}
    binary=a.engine.resolve()
    if binary.name.endswith(".console.exe"):
        binary=binary.with_name(binary.name.replace(".console.exe",".exe"))
    manifest=dict(capture_id=uuid.uuid4().hex, test_dynamic_bounce=os.environ.get("AY_GI_TEST_DYNAMIC_BOUNCE", "0"), size=a.size,engine=str(binary),binary_sha256=fingerprint(binary),files=files,diag=a.diag,
                  baseline=str(a.baseline or ""),anchor=str(a.anchor or ""))
    (a.out/"manifest.json").write_text(json.dumps(manifest,indent=2),encoding="utf8")
    groups=selected_groups(a.suite)
    for ref in (a.baseline,a.anchor):
        if ref:
            other=json.loads((ref/"manifest.json").read_text(encoding="utf8"))
            if manifest["test_dynamic_bounce"] != other.get("test_dynamic_bounce") or files!=other["files"] or a.size!=other["size"] or other.get("diag")!=a.diag:
                raise ValueError("Fixture, scripts, diagnostics or resolution changed. Recapture the reference engine.")
            status=json.loads((ref/"verdict.json").read_text())
            if not status["complete"] or any(status["groups"].get(g)!=[] for g in groups):
                raise ValueError("Reference group missing, incomplete or failed")
    results={}
    for group in groups:
        try:
            results[group]=execute(a,group)
        except Exception as exc:
            traceback.print_exc()
            results[group]=[repr(exc)]
        summary(a,results)
    state=summary(a,results,True)
    from review import generate
    generate(a.out, [(label, path) for label, path in
                     [("上次验收", a.baseline), ("长期基线", a.anchor)] if path])
    print(state,flush=True)
    lock.close()
    return int(state=="FAILED")


if __name__=="__main__":
    sys.exit(main())
