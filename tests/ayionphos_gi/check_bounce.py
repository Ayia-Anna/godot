"""Additional differential checks for a GI Lab dynamic bounce experiment."""

import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image


def flash_peak(tail):
    """Largest one-frame RGB excursion. A monotonic ramp is not a flash."""
    step = np.diff(tail.astype(np.float32), axis=0)
    return max(0.0, float(np.maximum(np.minimum(step[:-1], -step[1:]), np.minimum(-step[:-1], step[1:])).max()))


def settling(motion):
    # Frames 0..299 move. The pose discontinuity at 300 is intentional.
    if motion.shape != (420, 9, 16, 3) or not np.isfinite(motion).all():
        raise ValueError("Invalid motion trajectory")
    return dict(travel_pulse=flash_peak(motion[:300]), stopped_pulse=flash_peak(motion[300:]),
                stop_jump=float(np.abs(np.diff(motion[300:317], axis=0)).max()),
                recovery_jump=float(np.abs(np.diff(motion[316:341], axis=0)).max()))


def color_response(before, after):
    """Measure the extra bounce against a matched direct-hit control, in display codes."""
    def read(folder, name):
        with Image.open(folder / "lifecycle" / (name + "-111.png")) as image:
            return np.asarray(image.convert("RGB"), dtype=np.float32)

    def delta(name):
        return read(after, name) - read(before, name)

    empty = delta("empty")
    rgb = {}
    for name in ("red", "green", "blue", "scaled", "ab", "right", "split", "swapped", "same",
                 "reversed", "right_after", "empty_after"):
        # Keep left and right separate. Two direct hits still give a bright picture
        # with the old single-centroid implementation even when both bounces vanish.
        rgb[name] = [half.mean(axis=(0, 1), dtype=np.float64).tolist()
                     for half in np.array_split(delta(name) - empty, 2, axis=1)]
    return rgb


def color_failures(rgb):
    errors = []
    for name, channel in (("red", 0), ("green", 1), ("blue", 2), ("scaled", 0), ("right", 2)):
        gain = np.mean(rgb[name], axis=0)
        if gain[channel] < 0.25 or np.max(np.abs(np.delete(gain, channel))) > 0.25:
            errors.append(name + " missing or contaminated bounce")
    for name, channels in (("split", (0, 2)), ("swapped", (2, 0)), ("same", (0, 0))):
        for side, channel in enumerate(channels):
            gain = rgb[name][side]
            if gain[channel] - gain[1] < 0.25:
                errors.append(f"{name} side {side} missing bounce")
            if name != "same" and gain[channel] <= gain[2 - channel]:
                errors.append(f"{name} side {side} wrong color")
    combined = np.mean(rgb["ab"], axis=0)
    if min(combined[0], combined[2]) - combined[1] < 0.25:
        errors.append("overlap lost a color")
    for name, ref in (("reversed", "split"), ("right_after", "right"), ("empty_after", None)):
        if np.max(np.abs(np.asarray(rgb[name]) - (rgb[ref] if ref else 0))) > 0.25:
            errors.append(name + " stale or order dependent")
    return errors


def load(path):
    def read(name):
        return json.loads((path / name).read_text(encoding="utf8"))

    verdict = read("verdict.json")
    if not verdict["complete"] or not {"lab", "stress", "dynamic"}.issubset(verdict["groups"]):
        raise ValueError(f"{path} needs complete lab, stress and dynamic captures")
    lab = read("lab/report.json")
    stress = read("stress/report.json")["cases"]
    manifest = read("manifest.json")
    metrics = {k: lab["scene"][k] for k in ("wall_red", "clear_residual", "emission_red")}
    metrics["motion_drift"] = stress["motion"]["drift"]
    # Both fixtures end with the same emitter transform. Check energy as well
    # as drift so freezing the last moving frame cannot satisfy this guard.
    with Image.open(path / "stress/motion-419.png") as stopped, Image.open(path / "lab/emit-hybrid-72.png") as static:
        error = np.asarray(stopped.convert("RGB"), dtype=np.float32) - np.asarray(static.convert("RGB"))
        metrics["stop_pose_mae"] = float(np.abs(error).mean())
    for name in ("emit-hybrid", "move-hybrid", "remove-hybrid", "wall-baked"):
        raw = path / "lab" / (name + ".rgb")
        if not raw.is_file():
            raise ValueError("Recapture both builds using --keep")
        w, h = map(int, np.fromfile(raw, "<u4", 2))
        if f"{w}x{h}" != manifest["size"] or raw.stat().st_size != 8 + 80 * w * h * 3:
            raise ValueError("Invalid capture " + name)
        frames = np.memmap(raw, dtype=np.uint8, offset=8, mode="r", shape=(80, h, w, 3))
        # Process strips to keep memory bounded even for large captures.
        metrics[name + "_flash"] = max(flash_peak(frames[-28:, y:y+32]) for y in range(0, h, 32))
    with np.load(path / "stress/curves.npz") as curves:
        metrics.update(settling(curves["motion"]))
        for name in ("motion", "remove", "flags", "wall4", "wall8", "wall16"):
            # Last 28 frames are stationary. Preserve local one-frame impulses even if the mean is stable.
            tail = curves[name][-28:]
            if tail.shape != (28, 9, 16, 3) or not np.isfinite(tail).all():
                raise ValueError("Invalid trajectory " + name)
            metrics[name + "_jump"] = float(np.abs(np.diff(tail, axis=0)).max())
            if name.startswith("wall"):
                metrics[name + "_leak"] = stress[name]["leak"]
                metrics[name + "_lit"] = stress[name]["lit"]
    if not np.isfinite(list(metrics.values())).all():
        raise ValueError("Non-finite metrics")
    return (lab["device"], manifest["files"], manifest["size"], manifest["diag"]), metrics, verdict["state"]


def check(before, after, require_gain=False):
    failures = []
    for key, value in after.items():
        change = value - before[key]
        if key == "emission_red":
            if change < (0.25 if require_gain else -0.25):
                failures.append(key)
        elif key.endswith("_lit"):
            if change < -0.25:
                failures.append(key)
        elif key.endswith("_flash"):
            if change > 2:
                failures.append(key)
        elif change > (0.5 if key.endswith(("_jump", "_drift", "_pulse")) else 0.25):
            failures.append(key)
    return failures


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--require-gain", action="store_true", help="Require increased emitter response vs direct-only")
    args = parser.parse_args()
    meta, before, baseline_state = load(args.baseline)
    other, after, state = load(args.candidate)
    if meta != other:
        parser.error("Device, fixtures, resolution or diagnostics differ")
    failures = check(before, after, args.require_gain)
    rgb = None
    if args.require_gain:
        for path, expected in ((args.baseline, "0"), (args.candidate, "1")):
            manifest = json.loads((path / "manifest.json").read_text(encoding="utf8"))
            if manifest.get("test_dynamic_bounce") != expected:
                parser.error("Use an off/on pair captured with the updated GI Lab")
        rgb = color_response(args.baseline, args.candidate)
        failures.extend(color_failures(rgb))
    if "FAILED" in (baseline_state, state):
        failures.append("GI Lab verdict failed")
    print(json.dumps(dict(before=before, after=after, bounce_rgb=rgb, failures=failures), indent=2))
    raise SystemExit(int(bool(failures)))
