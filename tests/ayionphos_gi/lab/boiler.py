"""Camera roll invariance on a fixed patch of the wood panel beside the boiler."""
import numpy as np
from PIL import Image
from checks import load_run, write_report


def patch(folder, name, angle):
    with Image.open(folder / (name + ".png")) as image:
        if image.size != (2048, 1152):
            raise ValueError("Unexpected boiler capture size")
        rgb = np.asarray(image.convert("RGB"))
    # Pure optical-axis rotation. Transform pixel centers in the image plane.
    y, x = np.mgrid[810:985, 192:228]
    c, s = np.cos(np.deg2rad(angle)), np.sin(np.deg2rad(angle))
    u = np.rint((x - 1023.5) * c - (y - 575.5) * s + 1023.5).astype(int)
    v = np.rint((x - 1023.5) * s + (y - 575.5) * c + 575.5).astype(int)
    return rgb[v, u].mean(-1)


def evaluate(folder, baseline):
    lines, ref, report = load_run(folder, baseline, ["transitions"])
    rows = report["cases"]["transitions"] = {}
    cases = ["base", "roll", "reverse", "repeat", "black", "nogloss", "nogloss_roll", "norc", "norc_roll", "repeat_end"]
    if [s[5:] for s in lines if s.startswith("SHOT ")] != cases:
        raise ValueError("Incomplete camera roll capture")
    for name in cases:
        angle = -1 if name == "reverse" else int(name.endswith("roll"))
        original = name.split("_")[0] if name.endswith("_roll") else "base"
        a = patch(folder, original, 0)
        b = patch(folder, name, angle)
        peak = float(np.abs((a - b).reshape(7, 25, 36).mean((1, 2))).max())
        rows[name] = dict(mean=float(b.mean()), mae=float(np.abs(a - b).mean()), peak=peak)
        if name in ("roll", "reverse", "nogloss_roll", "repeat", "repeat_end"):
            if peak > 4:
                report["failures"].append(name + " wall patch shifted")
            if ref and peak > ref["cases"]["transitions"][name]["peak"] + 1:
                report["failures"].append(name + " drift increased")
    rows["base"]["cache_gain"] = rows["base"]["mean"] - rows["norc"]["mean"]
    states = ["saved", "original", "black_bake", "dielectric", "metal"]
    if [s[6:] for s in lines if s.startswith("METAL ")] != states:
        raise ValueError("Incomplete boiler rebakes")
    for name in states:
        rows[name] = dict(mean=float(patch(folder, name, 0).mean()))
    if lines.count("CONTROL dielectric_norc") != 1:
        raise ValueError("Incomplete dielectric cache control")
    rows["dielectric_norc"] = dict(mean=float(patch(folder, "dielectric_norc", 0).mean()))
    # The metal shell has little diffuse return. Require the original cache
    # contrast on a known diffuse reflector instead, with identical visible geometry.
    cache_gain = rows["dielectric"]["mean"] - rows["dielectric_norc"]["mean"]
    rows["dielectric"]["cache_gain"] = cache_gain
    if cache_gain < 5:
        report["failures"].append("lost cached illumination on dielectric")
    # Independently catch stale or missing illumination in the shipped fixture.
    change = patch(folder, "saved", 0) - patch(folder, "original", 0)
    rows["saved"]["rebake_peak"] = float(np.abs(change.reshape(7, 25, 36).mean((1, 2))).max())
    if rows["saved"]["rebake_peak"] > 4:
        report["failures"].append("saved wall differs from fresh bake")
    for angle in (1, -1):
        name = f"fresh{angle}"
        change = patch(folder, name, angle) - patch(folder, "original", 0)
        peak = float(np.abs(change.reshape(7, 25, 36).mean((1, 2))).max())
        rows[name] = dict(peak=peak)
        if peak > 4:
            report["failures"].append(name + " rebaked wall patch shifted")
    if lines.count("IDENTICAL_METAL false") != 1:
        report["failures"].append("metallic ignored in baked payload")
    black = rows["black_bake"]["mean"]
    gain = rows["dielectric"]["mean"] - black
    if gain < 5:
        report["failures"].append("missing diffuse control")
    elif rows["metal"]["mean"] - black >= gain * .95:
        report["failures"].append("metal reflects like a diffuse surface")
    return write_report(folder, report)
