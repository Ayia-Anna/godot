"""Render L_MainRoom, measure temporal stability, and compare against a reviewed run."""

import argparse
import json
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image

VISUAL = ["hybrid", "off", "live", "baked", "glossoff", "nearoff", "rcoff", "strafe"]
PERF = ["off", "live", "baked", "hybrid", "novolume"]


def capture(args, modes):
    args.out.mkdir(parents=True, exist_ok=False)
    command = [
        str(args.engine.resolve()), "--path", str(Path(__file__).resolve().parents[1]), "--resolution", args.size,
        "--rendering-driver", "vulkan", "--disable-vsync", "--fixed-fps", "60",
        "--script", str(Path(__file__).with_name("capture.gd").resolve()), "--", str(args.out.resolve()), *modes,
    ]
    log = args.out / "engine.log"
    with log.open("w") as stream:
        subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, timeout=900, check=True)
    lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
    if any("ERROR:" in line for line in lines):
        raise RuntimeError(f"Renderer or script error in {log}")
    return lines


def frame(folder, mode, i):
    with Image.open(folder / f"{mode}_{i:02}.png") as image:
        return np.asarray(image.convert("RGB"), dtype=np.float32)


def crop(image):
    h, w = image.shape[:2]
    return image[round(h * 370 / 540):round(h * 470 / 540), round(w * 260 / 960):round(w * 680 / 960)]


def luminance(image):
    return image @ np.array([0.299, 0.587, 0.114], dtype=np.float32)


def measure(folder, mode):
    roi = np.stack([luminance(crop(frame(folder, mode, i))) for i in range(32)])
    # Compare symmetric pairs with identical camera transforms and different history.
    drift = np.abs(roi[7:19] - roi[31:19:-1])
    heat = np.clip(drift.mean(axis=0) * 16, 0, 255).astype(np.uint8)
    Image.fromarray(heat).save(folder / f"{mode}_drift.png")
    return dict(still=np.abs(np.diff(roi[:8], axis=0)).mean(), return_mae=drift.mean(),
                return_p95=np.percentile(drift, 95), floor_mean=roi.mean(), floor_std=roi.std())


def compare_frames(folder, baseline, mode, errors):
    for i in (7, 19, 31):
        image = frame(folder, mode, i)
        diff = np.abs(image - frame(baseline, mode, i))
        # Guard localized changes as well as global brightness/color shifts.
        tiles = [part.mean() for row in np.array_split(diff, 6) for part in np.array_split(row, 8, axis=1)]
        if diff.mean() > 5 or max(tiles) > 16:
            errors.append(f"{mode} frame {i} RGB MAE {diff.mean():.2f}, worst tile {max(tiles):.2f}")
            Image.fromarray(np.minimum(diff * 4, 255).astype(np.uint8)).save(folder / f"{mode}_{i}_delta.png")


def dynamic(folder, errors):
    empty, block, emit, move, clear = [crop(frame(folder, k, 95)) for k in ("empty", "block", "emit", "move", "clear")]

    def red_gain(a):
        diff = a - block
        return diff[..., 0] - diff[..., 1]

    left, right = np.array_split(red_gain(emit), 2, axis=1)
    moved_left, moved_right = np.array_split(red_gain(move), 2, axis=1)
    result = dict(occlusion=luminance(empty - block).mean(), emission=left.mean(),
                  shift=left.mean() - right.mean() + moved_right.mean() - moved_left.mean(), residual=np.abs(empty - clear).mean())
    for metric, minimum in {"occlusion": 0.3, "emission": 1, "shift": 1}.items():
        if result[metric] < minimum:
            errors.append(f"dynamic {metric} below {minimum}")
    if result["residual"] > 3:
        errors.append("Dynamic layer left a visible residual")
    return result


def measure_hold(folder):
    path = folder / "hold.rgb"
    w, h = map(int, np.fromfile(path, "<u4", 2))
    if min(w, h) <= 0 or path.stat().st_size != 8 + 216 * w * h * 3:
        raise ValueError("Incomplete hold capture")
    frames = np.memmap(path, mode="r", dtype="u1", offset=8, shape=(216, h, w, 3))
    roi = np.stack([luminance(crop(im)) for im in frames])
    if roi[0].std() < 5:
        raise ValueError("Invalid floor image")
    # Process the rest of the viewport in strips to keep 1080p memory bounded.
    full = np.empty((h, w), np.float32)
    for y in range(0, h, 32):
        full[y:y + 32] = luminance(frames[:96, y:y + 32]).std(axis=0)
    Image.fromarray(np.clip(full * 64, 0, 255).astype(np.uint8)).save(folder / "hold_noise.png")
    noise = roi[:96].std(axis=0)
    return dict(floor_sigma=noise.mean(), floor_p99=np.percentile(noise, 99),
                full_sigma=full.mean(), full_p99=np.percentile(full, 99),
                adjacent=np.abs(np.diff(roi[:96], axis=0)).mean(),
                pan=np.abs(roi[95:107] - roi[119:107:-1]).mean(),
                stop_error=np.abs(roi[120:136].mean(0) - roi[64:96].mean(0)).mean(),
                settled_sigma=roi[-48:].std(axis=0).mean(), mean=roi[:96].mean())


def measure_relight(folder):
    result = {}
    for start, key in [(0, "off"), (96, "on")]:
        target = luminance(crop(frame(folder, "relight", start + 95)))
        for i in (0, 3, 7, 15, 31, 63):
            sample = luminance(crop(frame(folder, "relight", start + i)))
            result[f"{key}_{i + 1}"] = np.abs(sample - target).mean()
    return result


def analyze(folder, lines, baseline=None):
    errors = []
    report = {}
    old = json.loads((baseline / "report.json").read_text()) if baseline else {}
    device = next(line for line in lines if line.startswith("AY_DEVICE "))
    report["device"] = device
    if baseline and old.get("device", device) != device:
        raise ValueError("Baseline GPU or resolution differs")
    results = [json.loads(line[10:]) for line in lines if line.startswith("AY_RESULT ")]
    for mode, times in results:
        if mode in ("hold", "relight"):
            data = measure_hold(folder) if mode == "hold" else measure_relight(folder)
            report[mode] = data
            if mode == "hold" and (data["floor_sigma"] > 0.45 or data["adjacent"] > 0.16
                                   or data["settled_sigma"] > 0.35 or data["stop_error"] > 1.25):
                errors.append("Excessive stationary noise or settling error")
            if baseline and mode not in old:
                errors.append(f"Missing {mode} baseline. Capture a new stability reference.")
            if baseline and mode in old:
                for key, value in data.items():
                    ref = old[mode][key]
                    if key == "mean":
                        if abs(value - ref) > 1:
                            errors.append("Hold brightness changed")
                        continue
                    allowance = 0.2 if mode == "relight" else 0.02
                    if value > ref * 1.1 + allowance:
                        errors.append(f"{mode} {key} regressed")
            continue
        if mode.startswith("bench_"):
            if len(times) != 120 or min(times) <= 0:
                errors.append(f"Invalid GPU samples for {mode}")
            report.setdefault(mode, []).append(times)
            continue
        data = measure(folder, mode)
        report[mode] = data
        if data["floor_std"] < 5 or not 5 < data["floor_mean"] < 250:
            errors.append(f"Invalid floor image for {mode}")
        if baseline:
            compare_frames(folder, baseline, mode, errors)
            for key, allowance in [("still", 0.12), ("return_mae", 0.3), ("return_p95", 1.5)]:
                if data[key] > old[mode][key] * 1.2 + allowance:
                    errors.append(f"{mode} {key} regressed")
    for mode in PERF:
        key = "bench_" + mode
        if key in report:
            samples = np.array(report[key])
            report[key] = dict(p50_ms=np.median(samples), p95_ms=np.percentile(samples, 95),
                               rounds_ms=np.median(samples, axis=1).tolist())
            if key in old and report[key]["p50_ms"] > old[key]["p50_ms"] * 1.15 + 0.15:
                errors.append(f"{mode} GPU median regressed")
    if "hybrid" in report:
        base = frame(folder, "hybrid", 7)
        report["cut_mae"] = [np.abs(frame(folder, "cut", i) - base).mean() for i in (0, 7, 63)]
        if report["cut_mae"][-1] > 4:
            errors.append("Camera cut failed to converge")
        if report["hybrid"]["return_mae"] > 1.7 or report["hybrid"]["still"] > 0.6:
            errors.append("Hybrid floor instability")
    if "strafe" in report and report["strafe"]["return_mae"] > 1.7:
        errors.append("Strafe floor instability")
    if (folder / "empty_95.png").exists():
        report["dynamic"] = dynamic(folder, errors)
    report["failures"] = errors
    content = json.dumps(report, indent=2, default=float, allow_nan=False)
    (folder / "report.json").write_text(content)
    template = Path(__file__).with_name("report.html").read_text(encoding="utf-8")
    (folder / "index.html").write_text(template.replace("__RESULTS__", content), encoding="utf-8")
    print("wide", errors or "MEASURED")
    return bool(errors)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engine", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--size", default="960x540")
    parser.add_argument("--suite", choices=["visual", "dynamic", "perf", "stability", "visuals", "all"], default="all")
    parser.add_argument("--keep-raw", action="store_true", help="Keep the 216-frame hold capture")
    args = parser.parse_args()
    modes = []
    if args.suite in ("visual", "visuals", "all"):
        modes.extend(VISUAL)
    if args.suite in ("dynamic", "visuals", "all"):
        modes.append("dynamic")
    if args.suite in ("perf", "all"):
        for i in range(3):
            modes.extend("bench_" + name for name in PERF[i:] + PERF[:i])
    if args.suite in ("stability", "visuals", "all"):
        modes.extend(["hold", "relight"])
    lines = capture(args, modes)
    expected = [m for m in modes if m != "dynamic"]
    if [json.loads(line[10:])[0] for line in lines if line.startswith("AY_RESULT ")] != expected:
        raise RuntimeError("Incomplete render sequence")
    if "dynamic" in modes and not (args.out / "clear_95.png").exists():
        raise RuntimeError("Missing injection test")
    failed = analyze(args.out, lines, args.baseline)
    if "hold" in modes and not args.keep_raw:
        (args.out / "hold.rgb").unlink()
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
