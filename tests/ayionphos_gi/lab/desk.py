"""Secondary illumination inside an opaque enclosure, with a sunlit control."""
import numpy as np
from PIL import Image
from checks import load_run, write_report


def evaluate(folder, baseline):
    lines, ref, report = load_run(folder, baseline, ["transitions"])
    states = ["open", "sealed", "dark", "zero", "repeat"]
    if [s[5:] for s in lines if s.startswith("SHOT ")] != states:
        raise ValueError("Incomplete desk captures")
    bakes = [s.split()[-1] for s in lines if s.startswith("BAKE ")]
    if len(set(bakes)) != 2:
        raise ValueError("Missing or identical open and sealed bakes")
    rows = report["cases"]["transitions"] = {}
    # Receiver patches behind the box and stacked books at 1152 x 648.
    for state in states:
        with Image.open(folder / (state + ".png")) as image:
            if image.size != (1152, 648):
                raise ValueError("Unexpected desk resolution")
            rgb = np.asarray(image.convert("RGB"))
        rows[state] = {key: float(rgb[y-9:y+9, x-10:x+10].mean())
                       for key, x, y in [("left", 239, 314), ("right", 661, 310)]}
    for key in ("left", "right"):
        dark = rows["dark"][key]
        if rows["open"][key] - dark < 10:
            report["failures"].append(key + " missing open illumination")
        for state in ("sealed", "repeat", "zero"):
            if abs(rows[state][key] - dark) > 4:
                report["failures"].append(key + " " + state + " desk light leak")
    return write_report(folder, report)
