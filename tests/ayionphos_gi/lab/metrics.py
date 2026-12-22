"""Offline metrics for consecutive, uncompressed frames. Units are 8-bit display codes."""
import math
from guard import hotspots

import numpy as np
from PIL import Image, ImageFilter


def frames(path):
    w, h = map(int, np.fromfile(path, "<u4", 2))
    n = 256 if path.stem.startswith("still-") else 80
    if min(w, h) < 128 or path.stat().st_size != 8 + n * w * h * 3:
        raise ValueError(f"Truncated capture {path}")
    return np.memmap(path, dtype=np.uint8, offset=8, mode="r", shape=(n, h, w, 3))


def warp(w, h, step, motion):
    # Map frame-zero rays into the current frame. Yaw is exact at any depth.
    # Slide assumes a horizontal receiver at y=0 in the MainRoom closeup.
    f = h / (2 * math.tan(math.radians(35)))
    x, y = w / 2, h / 2
    if motion == "slide":
        d = step * 0.0015 / 0.27
        return (1, -d * math.cos(.755), d * (y * math.cos(.755) - f * math.sin(.755)), 0, 1, 0, 0, 0)
    a = step * 0.0025
    if motion == "slow":
        a = step * .00035
    if motion == "brake":
        a = .06 * (step / 24)**3
    c, s = math.cos(a), math.sin(a)
    b = c + x * s / f
    return tuple(np.array([c - x*s/f, 0, s*(f + x*x/f), -y*s/f, 1, y*(b-1), -s/f, 0]) / b)


def heat(path, a, gain):
    Image.fromarray(np.clip(a * gain, 0, 255).astype(np.uint8)).save(path)


def spikes(a, mask):
    # A jump captures steps. An impulse has to reverse on the next frame.
    # The warped samples are integral 8-bit codes. Histograms avoid building
    # several full-size float videos for a 256-frame still.
    def percentile(hist, q):
        rank = (hist.sum()-1)*q
        lo = int(rank)
        v = np.searchsorted(hist.cumsum(), [lo, math.ceil(rank)], side="right")
        return float(v[0]+(rank-lo)*(v[1]-v[0]))

    jumps = np.zeros(256, np.int64)
    pops = np.zeros_like(jumps)
    peak = np.zeros(mask.shape, np.uint8)
    per_frame = []
    counts = []
    for i in range(1,len(a)):
        d = a[i].astype(np.int16)-a[i-1].astype(np.int16)
        hist = np.bincount(abs(d[mask]), minlength=256)
        jumps += hist
        per_frame.append(percentile(hist,.99))
        if i>1:
            impulse = np.where((d>0)!=(prev>0),np.minimum(abs(d),abs(prev)),0).astype(np.uint8)
            np.maximum(peak,impulse,out=peak)
            hist = np.bincount(impulse[mask], minlength=256)
            pops += hist
            counts.append(hist[4:].sum())
        prev = d
    return dict(mae=jumps@np.arange(256)/jumps.sum(), jump999=percentile(jumps,.999),
                pop999=percentile(pops,.999), pop_ppm=pops[4:].sum()/pops.sum()*1e6,
                burst_ppm=max(counts)/mask.sum()*1e6, worst=int(np.argmax(counts))+1,
                peak=int(np.flatnonzero(pops)[-1]), p99frame=max(per_frame)), peak


def motion_metrics(path, room, baseline=None):
    data = frames(path)
    _, h, w, _ = data.shape
    motion = path.stem.split("-")[0]
    luma = []
    for i, rgb in enumerate(data):
        frame = Image.fromarray(rgb).convert("L")
        if (motion.startswith("yaw") or motion in ("slide","slow","brake")) and 0 < i < 48:
            frame = frame.transform((w,h), Image.Transform.PERSPECTIVE, warp(w,h,min(i,48-i),motion),
                                    Image.Resampling.BILINEAR)
        luma.append(np.asarray(frame))
    a = np.asarray(luma, np.float32)
    y, x = np.mgrid[:h,:w]
    x, y = x / w, y / h
    # Ignore high-contrast material and depth edges in the floor measurement.
    # Keep the unmasked results separately, so silhouette failures remain visible.
    center = Image.fromarray(np.median(a[::5],axis=0).astype(np.uint8))
    span = np.asarray(center.filter(ImageFilter.MaxFilter(5)), int) - np.asarray(center.filter(ImageFilter.MinFilter(5)))
    valid = (x > .10) & (x < .90) & (y > .10) & (y < .90)
    mask = valid & (span < 9)
    if room:
        mask &= (y > .34) & (y < .82) & ((x < .3) | ((x > .42) & (x < .82)))
    if mask.sum() < .01*w*h:
        raise ValueError("Insufficient valid receiver area")
    seq = a[:49] if motion != "still" else a
    stats, peak = spikes(seq, mask)
    if room:
        stats.update(hotspots(seq,mask))
    edges = valid & (span >= 9)
    stats["edges999"] = np.percentile(peak[edges], 99.9) if edges.any() else 0
    if room:
        for name, side in [("left", x < .35), ("right", x > .4)]:
            stats[name + "_peak99"] = np.percentile(peak[mask & side], 99)
    else:
        # Sphere centers are projected onto the row y=0.43, z=0.
        for index, rough in enumerate(["02", "18", "31", "36", "41", "85"]):
            cx = .5 + (index - 2.5) * 1.03 * (h/w) / (2 * math.tan(math.radians(35)) * 3.267)
            sphere = ((x - cx) * w/h)**2 + (y - .603)**2 < .066**2
            if sphere.any():
                stats["ball_" + rough] = np.percentile(peak[sphere], 95)
    stats["sigma"] = a[48:,mask].std(0).mean()
    stats["mean"] = a[0,mask].mean()
    stats["coverage"] = mask.mean()
    stats["return_mae"] = abs(a[:24,mask] - a[48:24:-1,mask]).mean()
    stats["settle"] = abs(a[48:56,mask].mean(0) - a[-8:,mask].mean(0)).mean()
    heat(path.with_suffix(".peak.png"),peak.astype(float)*mask,16)
    idx = stats["worst"]
    # Show compensated samples at t-1,t,t+1 around the worst burst.
    strength = np.minimum(abs(a[idx]-a[idx-1]),abs(a[idx]-a[idx+1])) * mask
    strength *= (a[idx]-a[idx-1])*(a[idx]-a[idx+1]) > 0
    cy,cx = np.unravel_index(strength.argmax(),strength.shape)
    cy,cx = int(np.clip(cy,64,h-64)),int(np.clip(cx,64,w-64))
    stats["xy"] = [cx,cy]
    strip = np.hstack(a[idx-1:idx+2,cy-64:cy+64,cx-64:cx+64]).astype(np.uint8)
    Image.fromarray(strip).resize((768,256),Image.Resampling.NEAREST).save(path.with_suffix(".burst.png"))
    if baseline:
        import json
        ref = json.loads((baseline / "report.json").read_text(encoding="utf8"))["cases"][path.stem]
        ix = ref["worst"]
        bx, by = ref["xy"]
        same = np.hstack(a[ix-1:ix+2,by-64:by+64,bx-64:bx+64]).astype(np.uint8)
        with Image.open(baseline / path.with_suffix(".burst.png").name) as old:
            pair = Image.new("L", (768, 516))
            pair.paste(old)
            pair.paste(Image.fromarray(same).resize((768,256),Image.Resampling.NEAREST), (0,260))
            pair.save(path.with_suffix(".pair.png"))
        stats["reference_frame"] = ix
        stats["reference_xy"] = [bx, by]
    stats["texture"] = a[0,mask].std()
    return stats
