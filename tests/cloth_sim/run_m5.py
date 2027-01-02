"""Export and measure the M5 visible crowd on the local Windows machine."""

import argparse
from datetime import datetime
import json
import math
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import time

import psutil
from PIL import Image, ImageChops

from run import BIN, HERE, ROOT, digest, run


def distribution(values):
    ordered = sorted(values)
    if not all(math.isfinite(v) and v >= 0 for v in values):
        raise ValueError("Invalid measurement")
    return {f"p{p}": ordered[math.ceil(p * len(values) / 100) - 1] for p in (50, 95, 99)} | {
        "max": ordered[-1],
        "worst_index": values.index(ordered[-1]),
    }


def require(test, message):
    if not test:
        raise ValueError(message)


def save(path, data):
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False, allow_nan=False) + "\n", encoding="utf-8")


def export(editor, template, out):
    build = out / "export"
    build.mkdir()
    game = build / "cloth_m5.exe"
    with tempfile.TemporaryDirectory(prefix="cloth_m5_") as temp:
        project = Path(temp) / "crowd"
        shutil.copytree(HERE / "m4", project, ignore=shutil.ignore_patterns(".godot", "*.uid", "export_presets.cfg"))
        config = project / "project.godot"
        config.write_text(config.read_text(encoding="utf-8").replace("fold.tscn", "crowd.tscn"), encoding="utf-8")
        (project / "export_presets.cfg").write_text(f"""[preset.0]
name="M5"
platform="Windows Desktop"
runnable=true
export_filter="all_resources"
include_filter=""
exclude_filter=""

[preset.0.options]
custom_template/debug="{template.as_posix()}"
binary_format/architecture="x86_64"
binary_format/embed_pck=false
application/modify_resources=false
""", encoding="utf-8")
        run(editor, ["--headless", "--import"], project, out / "import.log")
        run(editor, ["--headless", "--export-debug", "M5", str(game)], project, out / "export.log")
    return game

def measure(game, out, method):
    log = out / "benchmark.log"
    driver = "opengl3" if method == "gl_compatibility" else "vulkan"
    args = [str(game), "--log-file", str(log), "--rendering-method", method, "--rendering-driver", driver,
            "--fixed-fps", "90", "--quit-after", "14000", "--", "--probe", "--bench", f"--output={out}"]
    peak = 0
    with (out / "console.log").open("wb") as stream, subprocess.Popen(
        args, cwd=game.parent, stdout=stream, stderr=subprocess.STDOUT
    ) as child:
        proc = psutil.Process(child.pid)
        deadline = time.monotonic() + 300
        while child.poll() is None:
            if time.monotonic() > deadline:
                child.kill()
                raise TimeoutError(log)
            try:
                mem = proc.memory_info()
                peak = max(peak, getattr(mem, "peak_wset", mem.rss))
            except psutil.NoSuchProcess:
                break
            time.sleep(0.1)
        require(child.wait() == 0, f"Benchmark failed, see {log}")
    return peak


def snapshots(out, images):
    result = []
    for name in images:
        path = out / name
        with Image.open(path) as img:
            rgb = img.convert("RGB")
            background = Image.new("RGB", img.size, rgb.getpixel((0, 0)))
            require(img.size == (1280, 720) and ImageChops.difference(rgb, background).getbbox(), name)
        result.append(digest(path))
    require(len(result) == 3 and len(set(result)) > 1, f"Missing or static images {images}")
    return result


def analyze(out):
    log = (out / "benchmark.log").read_text(encoding="utf-8")
    require("M5_RESULT []" in log and not any(t in log for t in ("ERROR:", "FAILED ", "leaked at exit")), out)
    cases, swaps, splits = {}, {}, {}
    for line in log.splitlines():
        if not line.startswith(("M5_CASE ", "M5_SPLIT ", "M5_SWAP ")):
            continue
        key, text = line.split(" ", 1)
        data = json.loads(text)
        if key == "M5_SPLIT":
            size = data["vertices"]
            require(data["auto_mode"] == int(size >= 4096), size)
            require(len(data["times"]) == 3 and all(len(row) == 60 for row in data["times"]), size)
            splits[size] = {mode: distribution(row) for mode, row in zip(("serial", "parallel", "auto"), data["times"])}
            continue
        count = data["count"]
        if key == "M5_SWAP":
            rows = data["swaps"]
            require(len(rows) == 12, count)
            require(len(data["reuse"]) == 12 and min(data["reuse"]) >= count - 1, "missing shared proxy")
            swaps[count] = {"shared_hits": data["reuse"], "initial_us": data["initial_us"], "peak_static_bytes": max(row[2] for row in rows)}
            for tag, values in (("uncached", rows[:6]), ("baked", rows[6:])):
                swaps[count][tag] = {name: distribution([r[i] for r in values]) for i, name in enumerate(("cpu_us", "through_draw_us"))}
            continue
        tag = data["tag"]
        rows = data.pop("rows")
        kind = data["kind"]
        require(len(rows) == 120 and tag not in cases, tag)
        uploads = count * {"native": 0, "cape": 1, "reduced": 1, "fold": 1, "skirt": 2}[kind]
        expected_bytes = count * {"native": 0, "cape": 6000, "reduced": 6000, "fold": 1200, "skirt": 1200}[kind]
        require(all(r["uploads"] == uploads and r["upload_bytes"] == expected_bytes and r["draws"] >= count
                    and r["frame_us"] > 0 for r in rows), f"Frame or submission mismatch {tag}")
        if kind in ("fold", "skirt"):
            require(data["hits"] > 0 and data["timed_hits_first"] > 0 and sum(r["contacts_us"] for r in rows) > 0, tag)
        if data["mode"] == 3 and count > 1:
            require(all(r["dispatches"] == 1 for r in rows), f"Unexpected worker barrier {tag}")
        if data["mode"] in (2, 3) and count > 1:
            expected = int(kind in ("cape", "reduced"))
            require(all(r["display_dispatches"] == expected for r in rows), f"Display dispatch {tag}")
        require(all(r["pack_us"] + r["commit_us"] == r["pack_upload_us"] for r in rows), tag)
        require(all(r["display_us"] == r["display_prepare_us"] + r["display_fused_us"] +
                    r["map_us"] + r["pack_upload_us"] for r in rows), f"Display accounting {tag}")
        if data["mode"] in (2, 3) and count > 1:
            require(all(r["display_fused_us"] > 0 and r["batch_pack_task_us"] > 0 for r in rows), tag)
            if kind == "reduced":
                require(all(r["batch_map_task_us"] > 0 for r in rows), tag)
        data["metrics"] = {k: distribution([r[k] for r in rows]) for k in rows[0]}
        data["png_sha256"] = snapshots(out, data["images"])
        worst = data["metrics"]["frame_us"]["worst_index"]
        data["worst_images"] = [f"{tag}_{i}.png" for i in range(max(0, worst - 1), min(120, worst + 2))]
        require(all((out / name).is_file() for name in data["worst_images"]), tag)
        data["over_budget"] = {hz: sum(r["frame_us"] * hz > 1000000 for r in rows) for hz in (60, 90)}
        cases[tag] = data
    require(set(splits) == {299, 300, 301, 1024, 2048, 4096, 8192}, splits.keys())
    require(len(cases) == 33 and set(swaps) == {1, 10, 30}, cases.keys())
    for n in (1, 10, 30):
        require(f"native_{n}_-1" in cases, n)
        for kind in ("cape", "reduced", "fold", "skirt"):
            reference = cases[f"{kind}_{n}_0"]
            for mode in ([1, 2, 3] if kind == "cape" else [3]):
                test = cases[f"{kind}_{n}_{mode}"]
                for field in ("particles", "state", "hits", "timed_hits_first", "png_sha256"):
                    require(test[field] == reference[field], f"{test['tag']} differs from serial: {field}")
    return {"cases": cases, "swaps": swaps, "split_us": splits}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--editor", type=Path, default=BIN / "godot.windows.editor.x86_64.exe")
    parser.add_argument("--template", type=Path, default=BIN / "godot.windows.template_debug.x86_64.exe")
    parser.add_argument("--out", type=Path, default=BIN / "cloth_m5" / datetime.now().strftime("%Y%m%d-%H%M%S"))
    parser.add_argument("--method", default="forward_plus", choices=("forward_plus", "mobile", "gl_compatibility"))
    args = parser.parse_args()
    editor, template = (p.resolve(strict=True) for p in (args.editor, args.template))
    out = args.out.resolve()
    out.mkdir(parents=True)
    game = export(editor, template, out)
    files = [editor, template, game, game.with_suffix(".pck"), Path(__file__)]
    files.extend(p for p in (HERE / "m4").iterdir() if p.suffix in (".gd", ".tscn", ".godot"))
    files.extend(p for p in (ROOT / "modules/cloth_sim").rglob("*") if p.suffix in (".cpp", ".h"))
    metadata = {"method": args.method, "system": platform.platform(), "cpu": platform.processor(),
                "ram": psutil.virtual_memory().total, "sha256": {str(p): digest(p) for p in files}}
    save(out / "manifest.json", metadata)
    for label, flags in (("headless", ["--headless"]), ("window", ["--rendering-method", args.method])):
        lines = run(game, flags + ["--fixed-fps", "90", "--quit-after", "120", "--", "--boundaries"],
                    game.parent, out / f"boundaries_{label}.log")
        require("M54_RESULT []" in lines and "M55_RESULT []" in lines and "M551_RESULT []" in lines and not any("leaked" in line or "snapshots still live" in line for line in lines), label)
    metadata["peak_working_set"] = measure(game, out, args.method)
    metadata["device"] = (out / "benchmark.log").read_text(encoding="utf-8").splitlines()[:3]
    save(out / "manifest.json", metadata)
    result = analyze(out)
    save(out / "summary.json", result)
    for tag, case in result["cases"].items():
        m = case["metrics"]
        print(f"{tag:16} P50 {m['frame_us']['p50']:6} P95 {m['frame_us']['p95']:6} P99 {m['frame_us']['p99']:6} us")
    print(f"M5 PASS | 33 cases, 7 thresholds, 3 swap sequences, headless + window boundaries | {out}")


if __name__ == "__main__":
    main()
