"""Regression tests for the room and gallery snapshots inside GI Lab."""
import html
import json
from pathlib import Path

import numpy as np
from PIL import Image

HISTORY = "gallery-mirror-baked gallery-mirror-live room-still-live room-still-dark room-wide-taa room-wide-hybrid room-roof-live room-roof-baked room-fast-live room-fast-baked gallery-wall-baked gallery-wall-live gallery-wall-nocache room-fast-hybrid gallery-fixed-baked".split()
PERF = "room-hold-off room-hold-live room-hold-baked room-hold-hybrid room-hold-novolume room-hold-norc room-hold-nogloss room-hold-aooff room-hold-nearoff room-hold-single room-hold-taa room-pan-hybrid room-cut-hybrid room-toggle-hybrid gallery-pan-live gallery-pan-baked gallery-hold-baked lab-inject0-hybrid lab-inject1-hybrid lab-inject10-hybrid lab-inject50-hybrid".split()


def load_run(folder, baseline, cases):
    lines = (folder / "engine.log").read_text(encoding="utf8", errors="replace").splitlines()
    if any("ERROR:" in line for line in lines):
        raise ValueError(f"Engine errors in {folder}/engine.log")
    device = next(s[7:] for s in lines if s.startswith("DEVICE "))
    ref = json.loads((baseline / "report.json").read_text(encoding="utf8")) if baseline else {}
    if ref and (device != ref["device"] or list(ref["cases"]) != cases):
        raise ValueError("Reference device, resolution or case list differs")
    return lines, ref, dict(device=device, engine=lines[0], cases={}, failures=[])


def write_report(folder, report):
    failures = report["failures"]
    (folder / "report.json").write_text(json.dumps(report, indent=2, default=float, allow_nan=False), encoding="utf8")
    page = ['<!doctype html><meta charset=utf-8><style>body{font:15px system-ui;background:#121923;color:#edf4ff;margin:3%}td,th{padding:6px;border-bottom:1px solid #344252;text-align:right}summary{cursor:pointer;padding:10px}img{width:48%}a{color:#81cbff}</style>',
            '<h2>' + html.escape(report["device"]) + '</h2>', html.escape(" / ".join(failures) or "MEASURED"),
            ' · <a href="report.json">JSON</a> · <a href="engine.log">原始记录</a>']
    if "bake_cost" in report:
        page.append("<h3>静态材质烘焙</h3><pre>" + json.dumps(
            {k: report.get(k) for k in ("bake_cost", "uv2_peak_bytes", "receivers")}, indent=2) + "</pre>")
    if "room-hold-off" in report["cases"]:
        page.append("<table><tr><th>场景</th>" + "".join(f"<th>{k}</th>" for k in report["cases"]["room-hold-off"] if k != "rounds") + "</tr>")
        for name, row in report["cases"].items():
            page.append(f"<tr><td>{name}</td>" + "".join(f"<td>{v:.3f}</td>" for k,v in row.items() if k != "rounds") + "</tr>")
        page.append("</table><p>整视口毫秒，注入为微秒。显存为轮末全局采样。每轮中位数见 JSON。</p>")
    else:
        page.append("<p>展开查看指定帧。镜面和快速转向的 049 是切回首帧，055 是恢复第 64 帧。墙面 000 和 001 相距 6 cm，003 和 004 相距 5 m。</p>")
        for name, row in report["cases"].items():
            page.append(f"<details><summary>{name}</summary><pre>" + json.dumps(row, indent=2, default=float) + "</pre>")
            pattern = "*.png" if name in ("transitions", "dynamic") else name + "-*.png"
            for path in sorted(folder.glob(pattern)):
                page.append(f'<a href="{path.name}"><img loading="lazy" title="{path.stem}" src="{path.name}"></a>')
            page.append("</details>")
    (folder / "index.html").write_text("".join(page), encoding="utf8")
    print(folder, failures or "MEASURED", flush=True)
    return failures


def performance(folder, baseline=None):
    lines, ref, report = load_run(folder, baseline, PERF)
    results = [json.loads(s[5:]) for s in lines if s.startswith("PERF ")]
    if len(results) != len(PERF)*3:
        raise ValueError("Incomplete benchmark")
    for name in PERF:
        runs = [r for r in results if r[0] == name]
        a = np.array([r[3] for r in runs])
        if ([r[1] for r in runs] != [0,1,2] or a.shape != (3,120,4) or
                not np.isfinite(a).all() or a[:,:,[0,1,3]].min() <= 0 or min(r[2] for r in runs) <= 0):
            raise ValueError("Invalid benchmark samples " + name)
        row = {}
        for col, label in enumerate(["gpu_ms","cpu_ms","inject_us","frame_ms"]):
            values = a[:,:,col] / (1000 if col == 3 else 1)
            for pct in ([50,95,99] if col == 0 else [50,95]):
                row[label+str(pct)] = np.percentile(values, pct)
        row["MiB"] = max(r[2] for r in runs)/2**20
        row["rounds"] = np.median(a[:,:,0],axis=1).tolist()
        if "inject" in name and row["inject_us50"] <= 0:
            report["failures"].append(name + " missing injection samples")
        report["cases"][name] = row
        if ref:
            for metric, factor, slack in [("gpu_ms50",1.12,.12),("gpu_ms95",1.2,.3),
                    ("cpu_ms50",1.25,.25),("inject_us50",1.2,40),("inject_us95",1.3,80),("MiB",1.08,16)]:
                if row[metric] > ref["cases"][name][metric]*factor + slack:
                    report["failures"].append(name + " " + metric)
    return write_report(folder, report)


def wall_metrics(samples):
    a = np.asarray(samples, dtype=np.float32)
    if a.shape != (83,495) or not np.isfinite(a).all() or a.std() < 1:
        raise ValueError("Missing or blank wall samples")
    step = abs(np.diff(a[10:],axis=0))
    chroma = a.reshape(83,165,3)
    rg = chroma[:,:,0] - chroma[:,:,1:].mean(2)
    return dict(edge6=abs(a[0]-a[1]).mean(), far_near=abs(a[3]-a[4]).mean(),
                steady=abs(a[6]-a[7]).mean(), warm_edge6=abs(a[7]-a[8]).mean(),
                reverse6=abs(a[1]-a[2]).mean(), far_return=abs(a[3]-a[5]).mean(), worst6=step.mean(1).max(),
                worst_index=int(step.mean(1).argmax()), tint6=abs(np.diff(rg[10:],axis=0)).mean(1).max(),
                local6=np.percentile(step,99.9), tint_range=abs(rg[3]-rg[4]).mean())


def linescore(a):
    # A narrow dark ridge with brighter samples on both sides.
    return max(np.maximum(0, np.minimum(a[:,:-2*d],a[:,2*d:])-a[:,d:-d]).mean(0).max() for d in (1,2,4))


def crop(a,x,y,u,v):
    h,w = a.shape[-2:]
    return a[...,int(y*h):int(v*h),int(x*w):int(u*w)]


def spatial(rgb):
    a = rgb.astype(np.float32).mean(2)
    core = crop(a,.05,.05,.95,.95)
    # Separate the two axes. Outdoor windows and real beams also score here.
    return dict(dark_rows=linescore(core.T), dark_columns=linescore(core),
                brightness=a.mean(), black_pct=(a<6).mean()*100,
                texture=abs(np.diff(core,axis=0)).mean())


def temporal(data, name):
    # Half-size luminance for long-period oscillation and localized afterimages.
    a = np.stack([np.asarray(Image.fromarray(im).convert("L").reduce(2)) for im in data]).astype(np.float32)
    if len(a) == 192:
        low = a.reshape(24,8,*a.shape[1:]).mean(1)
        diff = np.diff(a,axis=0)
        r = dict(sigma=a.std(0).mean(), ripple=np.percentile(low.std(0),99),
                 breathe=np.percentile(np.ptp(low,axis=0),99.9),
                 jitter=abs(diff).mean(), stripes=abs(diff.mean(2)).max())
        if "still" in name:
            for key, box in {"beam":(.16,.06,.48,.32),"corner":(.32,.43,.40,.66),
                             "base":(.23,.66,.4,.75),"top":(.05,0,.95,.06)}.items():
                channels = np.array([crop(np.moveaxis(im,2,0),*box).mean((1,2)) for im in data[::8]])
                r[key+"_blue"] = (channels[:,2]-channels[:,0]).mean()
                r[key+"_luma"] = channels.mean()
        return r
    match = a[:24]-a[48:24:-1]
    clip = abs(a[49:]-a[0])
    r = dict(back=abs(match).mean(), seam=abs(match.mean(1)).max(),
             band=abs(match.mean(2)).max(), first=clip[0].mean(),
             ghost8=clip[3].mean(), settle64=clip[-1].mean(),
             reveal99=np.percentile(clip[0],99))
    if "mirror" in name:
        panel = crop(a,.76,.34,.85,.63)
        balls = crop(a,.46,.46,.59,.77)
        column = crop(a[0],.49,.18,.53,.48)
        r.update(panel_black=(panel[49:53]<12).mean((1,2)).max(),
                 panel_drop=panel[0].mean()-panel[49:53].mean((1,2)).min(),
                 ball_layers=abs(np.diff(balls[0],n=2,axis=1)).mean(),
                 ball_ghost=abs(balls[49]-balls[0]).mean(),
                 grid=max(linescore(column),linescore(column.T)))
        yy,xx = np.indices(a[0].shape)
        radius = np.hypot(xx-.519*a.shape[2],yy-.669*a.shape[1])/a.shape[1]
        rings = [a[0][(radius>=i*.005)&(radius<(i+1)*.005)].mean() for i in range(19)]
        r["ring"] = abs(np.diff(rings,n=2)).max()
    return r


def history(folder, baseline=None, keep=False):
    lines, ref, report = load_run(folder, baseline, HISTORY)
    w,h = map(int,report["device"].split("(")[-1].strip(")").split(","))
    captures = [s.split()[1:] for s in lines if s.startswith("CHECK ")]
    if [c[0] for c in captures] != HISTORY:
        raise ValueError("Capture order mismatch")
    errors = report["failures"]
    for name,n in captures:
        kind = name.split("-")[1]
        count = {"wall":10,"fixed":10,"wide":192,"still":192}.get(kind,56)
        path = folder / (name+".rgb")
        if int(n)!=count or path.stat().st_size != w*h*3*count:
            raise ValueError("Short recording " + name)
        data = np.memmap(path,dtype="u1",mode="r",shape=(count,h,w,3))
        row = spatial(data[0])
        if data[0].std()<4:
            errors.append(name+" blank")
        if kind in ("wall","fixed"):
            row.update(wall_metrics(json.loads((folder/(name+".json")).read_text())))
            if row["edge6"]>6 or row["worst6"]>9 or row["warm_edge6"]>6 or row["steady"]>4:
                errors.append(name+(" startup drift" if kind=="fixed" else " discontinuous wall lighting"))
            save = range(10)
        else:
            row.update(temporal(data,name))
            save = [0,63,127,191] if count==192 else [0,12,24,36,48,49,52,55]
            if row.get("settle64",0)>8 or row.get("sigma",0)>2 or row.get("panel_black",0)>.6:
                errors.append(name+" unstable or black reflection")
        report["cases"][name] = row
        for i in save:
            file = f"{name}-{i:03}.png"
            Image.fromarray(data[i]).save(folder/file)
            if ref:
                with Image.open(baseline/file) as before:
                    diff = abs(data[i].astype(np.float32)-np.asarray(before))
                tile = np.array(Image.fromarray(diff.mean(2)).resize((24,14),Image.Resampling.BOX))
                if diff.mean()>5 or tile.max()>28:
                    errors.append(file+" visual drift")
                    Image.fromarray(np.clip(diff*4,0,255).astype("u1")).save(folder/("delta-"+file))
        if ref:
            for key,value in row.items():
                if key=="worst_index":
                    continue
                old=ref["cases"][name][key]
                if key.endswith(("_blue","_luma")) or key in ("brightness","texture"):
                    bad=abs(value-old)>(.35 if key=="texture" else 3)
                else:
                    slack={"sigma":.12,"ripple":.3,"jitter":.1,"panel_black":.04,"black_pct":.7}.get(key,1.5)
                    bad=value-old > .25*abs(old)+slack
                if bad:
                    errors.append(name+" "+key)
        del data
    write_report(folder,report)
    if not keep and not errors:
        for name in HISTORY:
            (folder/(name+".rgb")).unlink()
    return errors

STATES = "empty red green blue ab ba remaining scaled outside red2 hidden cleared right split reversed same swapped right_after empty_after".split()
DYNAMIC = "wall_empty_rc behind_wall_rc after_handoff_before_wall_rc before_handoff_rc wall_empty_norc behind_wall_norc shader_behind_wall before_wall_norc nowall_empty_rc nowall_far_rc nowall_near_rc nowall_empty_norc nowall_far_norc multi_a_clean multi_b_clean multi_a_injected multi_b_isolated multi_a_after_b_free multi_a_after_churn shader_red shader_blue shader_cut shader_updated control_blue control_cut shader_split".split()


def bake_checks(folder, lines, report, ref):
    failures = report["failures"]
    costs = {}
    for line in lines:
        if not line.startswith("BAKE_COST "):
            continue
        kind, before, samples = json.loads(line[10:])
        if len(samples) != 32 or kind in costs:
            raise ValueError("Incomplete or duplicate bake sequence")
        elapsed = np.array([row[0] for row in samples], dtype=float)[8:] / 1000
        memory = np.array([row[1:] for row in samples], dtype=float)
        if memory.shape != (32, 2, 5) or not np.isfinite(memory).all() or np.min(memory[:, :, 2]) <= 0:
            raise ValueError("Missing memory counters")
        if kind != "idle" and (elapsed <= 0).any():
            raise ValueError("Missing bake time")
        # Measure after deferred releases. A steadily growing buffer pool is
        # significant even when its total is small compared to the scene.
        steady = memory[7:, 1]
        delta = steady[-1] - steady[0]
        costs[kind] = dict(ms50=float(np.median(elapsed)), ms95=float(np.percentile(elapsed, 95)),
                           peak_bytes=float(memory[:, :, 2].max()), before_bytes=before[2],
                           growth=delta.tolist())
        if np.any(delta > [8, 2 * 1024**2, 4 * 1024**2, 65536, 65536]):
            failures.append(kind + " bake resource growth")
        if ref and kind != "idle":
            old = ref["bake_cost"][kind]
            if costs[kind]["ms50"] > old["ms50"] * 1.3 + 1:
                failures.append(kind + " bake time")
    if list(costs) != ["standard", "shader", "idle"]:
        raise ValueError("Missing bake benchmark")
    report["bake_cost"] = costs
    start = lines.index("BAKE_BEGIN shader")
    end = lines.index("BAKE_BEGIN idle")
    readings = [int(s.split()[1]) for s in lines[start:end] if s.startswith("UV2_MEMORY ")]
    if len(readings) >= 64:
        report["uv2_peak_bytes"] = max(readings)
        if ref and max(readings) > ref["uv2_peak_bytes"] * 1.25 + 8 * 1024**2:
            failures.append("UV2 peak memory growth")
    else:
        failures.append("missing UV2 allocation samples")

    def receiver(name):
        with Image.open(folder / ("receiver-" + name + ".png")) as img:
            return np.asarray(img.convert("RGB"), dtype=np.float32)

    dark = receiver("dark")
    h, w = dark.shape[:2]
    rows = {}
    for name in ("custom", "standard", "clear", "blend", "blend_standard"):
        delta = receiver(name) - dark
        signal = delta[..., 0] - delta[..., 1]
        # The emitter is excluded from the camera. Ignore the center divider
        # and measure the back wall of each bay independently.
        lit = float(signal[h*2//9:h*5//9, w*3//16:w*7//16].mean())
        leak = float(signal[h*2//9:h*5//9, w*10//16:w*13//16].mean())
        rows[name] = dict(lit=lit, leak=leak, mae=float(np.abs(delta).mean()))
        if name == "clear":
            if rows[name]["mae"] > .25 or max(abs(lit), abs(leak)) > .25:
                failures.append("static emission residual")
        elif lit < 1 or abs(leak) > .8:
            failures.append(name + " missing indirect light or wall leak")
        if ref and any(abs(rows[name][k] - ref["receivers"][name][k]) > .4 for k in ("lit", "leak")):
            failures.append(name + " receiver drift")
    if any(abs(rows["custom"][k] - rows["standard"][k]) > .25 for k in ("lit", "leak")):
        failures.append("custom receiver disagrees with standard")
    for name in ("blend", "blend_standard"):
        if any(abs(rows[name][k] - rows["standard"][k]) > .25 for k in ("lit", "leak")):
            failures.append(name + " alpha-scaled emission disagrees with opaque reference")
    report["receivers"] = rows


def lifecycle(folder, baseline=None):
    lines, ref, report = load_run(folder, baseline, ["transitions"])
    bake_checks(folder, lines, report, ref)
    if lines.count("SHADER_BAKE_OK") != 1 or any("ShaderMaterial capture unavailable" in s for s in lines):
        raise ValueError("Missing shader bake checks or unexpected material fallback")
    if [s[6:] for s in lines if s.startswith("STATE ")] != STATES:
        raise ValueError("Incomplete lifecycle test")
    def image(k, i=111):
        with Image.open(folder/f"{k}-{i:03}.png") as img:
            return np.asarray(img, dtype=np.float32)[:,:,:3]
    def diff(a,b):
        return abs(image(a)-image(b)).mean()
    def gain(k, c):
        delta = (image(k)-image("empty")).mean((0,1))
        # In the red + blue overlap, only green is unilluminated.
        return delta[c] - (delta[1] if k=="ab" else np.delete(delta,c).mean())
    metrics = dict(red=gain("red",0), green=gain("green",1), blue=gain("blue",2),
                   both_red=gain("ab",0), both_blue=gain("ab",2), scale=gain("scaled",0),
                   order=diff("ab","ba"), remaining=diff("remaining","blue"),
                   outside=diff("empty","outside"), hidden=diff("empty","hidden"),
                   cleared=diff("empty","cleared"), repeat=diff("red","red2"),
                   split_order=diff("split", "reversed"), split_remaining=diff("right", "right_after"),
                   split_clear=diff("empty", "empty_after"))
    errors=report["failures"]
    report["cases"]["transitions"]=metrics
    for name, channels in (("split", (0, 2)), ("swapped", (2, 0)), ("same", (0, 0))):
        for side, region in enumerate(np.array_split(image(name) - image("empty"), 2, axis=1)):
            signal = float((region[..., channels[side]] - region[..., 1]).mean())
            metrics[f"{name}_{side}"] = signal
    for key,v in metrics.items():
        if key in ("red","green","blue","both_red","both_blue","scale") or key.endswith(("_0", "_1")):
            if v<.12:
                errors.append(key+" missing color")
        elif v>1:
            errors.append(key+" residual")
        if ref and abs(v-ref["cases"]["transitions"][key])>.4:
            errors.append(key+" drift")
    if ref:
        for k in STATES:
            for i in (0,7,31,111):
                with Image.open(baseline/f"{k}-{i:03}.png") as old:
                    if abs(image(k,i)-np.asarray(old)[:,:,:3]).mean()>3:
                        errors.append(f"{k} frame {i} changed")
    return write_report(folder,report)


def dynamic(folder, baseline=None):
    lines, ref, report = load_run(folder, baseline, ["dynamic"])
    if [s[10:] for s in lines if s.startswith("DYN_STATE ")] != DYNAMIC:
        raise ValueError("Incomplete dynamic occlusion/isolation test")

    def image(k):
        with Image.open(folder / f"{k}.png") as img:
            return np.asarray(img, dtype=np.float32)[:, :, :3]

    def roi(im):
        h, w = im.shape[:2]
        return im[int(0.20 * h):int(0.80 * h), int(0.20 * w):int(0.80 * w)]

    def red_gain(a, b):
        delta = (roi(image(a)) - roi(image(b))).mean((0, 1))
        return float(delta[0] - 0.5 * (delta[1] + delta[2]))

    def mae(a, b):
        return float(abs(roi(image(a)) - roi(image(b))).mean())

    left, right = [(half[..., 0] - half[..., 2]).mean()
                   for half in np.array_split(roi(image("shader_split")), 2, axis=1)]
    metrics = dict(
        before_handoff_rc_red=red_gain("before_handoff_rc", "wall_empty_rc"),
        after_handoff_before_wall_rc_red=red_gain("after_handoff_before_wall_rc", "wall_empty_rc"),
        behind_wall_rc_leak=red_gain("behind_wall_rc", "wall_empty_rc"),
        before_wall_norc_red=red_gain("before_wall_norc", "wall_empty_norc"),
        behind_wall_norc_leak=red_gain("behind_wall_norc", "wall_empty_norc"),
        nowall_far_rc_red=red_gain("nowall_far_rc", "nowall_empty_rc"),
        nowall_near_rc_red=red_gain("nowall_near_rc", "nowall_empty_rc"),
        nowall_far_norc_red=red_gain("nowall_far_norc", "nowall_empty_norc"),
        multi_a_red=red_gain("multi_a_injected", "multi_a_clean"),
        multi_b_bleed=red_gain("multi_b_isolated", "multi_b_clean"),
        multi_b_drift=mae("multi_b_isolated", "multi_b_clean"),
        multi_a_after_b_free_red=red_gain("multi_a_after_b_free", "multi_a_clean"),
        multi_a_after_churn_diff=mae("multi_a_after_churn", "multi_a_injected"),
        shader_behind_wall=red_gain("shader_behind_wall", "wall_empty_norc"),
        updated_difference=mae("shader_updated", "control_blue"),
        shader_red=red_gain("shader_red", "multi_a_clean"),
        shader_match=mae("shader_red", "multi_a_injected"),
        shader_blue=float((roi(image("shader_blue")) - roi(image("multi_a_clean"))).mean((0, 1)) @ [-0.5, -0.5, 1.0]),
        shader_cut=mae("shader_cut", "multi_a_clean"),
        control_cut=mae("control_cut", "multi_a_clean"),
        cut_difference=mae("shader_cut", "control_cut"),
        blue_difference=mae("shader_blue", "control_blue"),
        split_contrast=abs(left - right),
        multi_a_after_b_free_diff=mae("multi_a_after_b_free", "multi_a_injected"),
    )
    errors = report["failures"]
    report["cases"]["dynamic"] = metrics

    for key, low in {
        "after_handoff_before_wall_rc_red": 2.0,
        "before_handoff_rc_red": 2.0,
        "before_wall_norc_red": 1.0,
        "nowall_far_rc_red": 0.4,
        "nowall_near_rc_red": 2.0,
        "nowall_far_norc_red": 0.4,
        "multi_a_red": 2.0,
        "multi_a_after_b_free_red": 2.0,
        "shader_red": 2.0,
        "shader_blue": 2.0,
        "split_contrast": 2.0,
    }.items():
        if metrics[key] < low:
            errors.append(key + " missing emission")

    for key, high in {
        "behind_wall_rc_leak": 0.8,
        "behind_wall_norc_leak": 0.8,
        "multi_b_bleed": 0.8,
        "multi_b_drift": 1.5,
        "multi_a_after_churn_diff": 2.0,
        "shader_match": 2.0,
        # Match the preceding blue exposure, including normal history decay.
        "cut_difference": 1.5,
        "blue_difference": 2.0,
        "updated_difference": 2.0,
        "shader_behind_wall": 0.8,
        "multi_a_after_b_free_diff": 2.0,
    }.items():
        if metrics[key] > high:
            errors.append(key + " leak or crosstalk")

    if ref:
        for key, value in metrics.items():
            if abs(value - ref["cases"]["dynamic"][key]) > 1.5:
                errors.append(key + " drift")
        for k in DYNAMIC:
            with Image.open(baseline / f"{k}.png") as old:
                if abs(image(k) - np.asarray(old)[:, :, :3]).mean() > 3.0:
                    errors.append(f"{k} image changed")

    return write_report(folder, report)
