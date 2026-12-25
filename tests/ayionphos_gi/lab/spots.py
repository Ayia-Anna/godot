"""Rebaked source/control pairs. Coordinates are in the original camera frame."""
import numpy as np
from PIL import Image
from checks import load_run, write_report

PATCHES = {
    # view, control, x, y, half-width, source width, min/max response
    "left": ("bottle", "muted", 442, 378, 6, 1152, 60, 160),
    "right": ("bottle", "muted", 571, 385, 6, 1152, 55, 150),
    "wall": ("bottle", "muted", 520, 200, 6, 1152, 35, 140),
    "paper": ("chart", "paper", 538, 378, 6, 1152, 15, 85),
    "glass": ("cabinet", "zero", 925, 39, 8, 960, -10, 25),
    "floor": ("bed", "zero", 495, 509, 8, 960, -12, 55),
}


def evaluate(folder, baseline):
    lines, ref, report = load_run(folder, baseline, ["transitions"])
    shots = [s[5:] for s in lines if s.startswith("SHOT ")]
    if shots != ("bottle-original chart-original bottle-muted chart-paper "
                 "cabinet-original cabinet-zero bed-original bed-zero").split():
        raise ValueError("Incomplete spot pairs")
    bakes = [s.split() for s in lines if s.startswith("BAKE ")]
    if ([s[1] for s in bakes] != ["original", "muted", "paper", "whitebox"]
            or len({s[-1] for s in bakes}) != 4):
        raise ValueError("Missing or unchanged bake")
    report["geometry"] = {k: dict(lit=int(n), cosine=float(c)) for _, k, n, c in
                          (s.split() for s in lines if s.startswith("GEOMETRY "))}
    if set(report["geometry"]) != {"paper", "cabinet", "bed"}:
        raise ValueError("Missing geometry samples")
    images = {}
    for name in shots:
        with Image.open(folder / (name + ".png")) as img:
            images[name] = np.asarray(img.convert("RGB"))
    rows = report["cases"]["transitions"] = {}
    for key, (view, control, x, y, r, width, low, high) in PATCHES.items():
        a, b = (images[view + "-" + n] for n in ("original", control))
        if a.shape != b.shape:
            raise ValueError("Mismatched images")
        x0, x1, y0, y1 = [round(k * a.shape[1] / width) for k in (x-r, x+r, y-r, y+r)]
        if key not in ("right", "wall"):
            diff = np.abs(a.astype(np.int16) - b)
            Image.fromarray(np.minimum(diff * 4, 255).astype(np.uint8)).save(folder / (view + "-delta.png"))
        first, second = (float(im[y0:y1, x0:x1].mean()) for im in (a, b))
        row = rows[key] = dict(original=first, control=second, response=first-second)
        if not 8 < second < 200:
            report["failures"].append(key + " control clipped")
        if not low <= row["response"] <= high:
            report["failures"].append(key + " abnormal bounce")
        if ref:
            old = ref["cases"]["transitions"][key]
            if any(abs(row[k] - old[k]) > 12 for k in row):
                report["failures"].append(key + " local drift")
    return write_report(folder, report)
