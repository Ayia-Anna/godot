"""Replay deterministic cloth contacts and compare Windows editor and debug export."""

import argparse
import base64
from datetime import datetime
import json
import math
from pathlib import Path
import shutil
import struct
import tempfile
import zipfile

from run import BIN, HERE, ROOT, digest, run, unit

PROJECT = HERE / "m4"
KINDS = ("fold", "skirt", "remove")
NAMES = ("serial", "parallel", "batch", "capacity_3", "off")


def validate(frames):
    summary = {}
    if len(frames) != 3 * 5 * 64:
        raise RuntimeError("Incomplete M4 capture")
    for kind in KINDS:
        reference = None
        for mode in (0, 1, 2, 3, -1):
            case = f"{kind}_{NAMES[mode]}"
            rows = [v for v in frames if v["kind"] == kind and v["mode"] == mode]
            if [v["frame"] for v in rows] != list(range(64)):
                raise RuntimeError(f"Missing or reordered input in {case}")
            stats = [v["stats"] for v in rows]
            for i, (row, stat) in enumerate(zip(rows, stats)):
                count = 30 if kind == "remove" and i == 21 else 60
                for field in ("positions", "velocities"):
                    raw = base64.b64decode(row[field], validate=True)
                    if len(raw) != count * 12 or not all(math.isfinite(x) for x in struct.unpack(f"<{count*3}f", raw)):
                        raise RuntimeError(f"{case} {i}: bad {field}")
                if stat["steps"] != i + 1 or stat["accepted"] != stat["solved"] or stat["queued"]:
                    raise RuntimeError(f"{case} {i}: bad substep sequence")
            worst = max(rows, key=lambda row: row["gap_mm"])
            # A 0.01 mm dead band avoids counting float roundoff as a frame of penetration.
            duration = sum(row["gap_mm"] > 0.01 for row in rows)
            totals = {key: sum(s[key] for s in stats) for key in
                      ("candidates", "broadphase_builds", "narrow_visits", "overflow_passes", "parallel_ranges", "point_face", "edge_edge", "intersections")}
            residual = max(s["residual_m"] for s in stats) * 1000
            summary[case] = {**totals, "max_gap_mm": worst["gap_mm"], "worst_frame": worst["frame"],
                             "frames_over_0.01mm": duration, "ms_over_0.01mm": duration * 1000 / 90,
                             "max_residual_mm": residual, "max_initial_mm": max(s["peak_m"] for s in stats) * 1000}
            if mode < 0:
                if worst["gap_mm"] < 25 or totals["candidates"] or duration < 20:
                    raise RuntimeError(f"Negative control no longer penetrates in {case}")
                continue
            if not all(any(s["point_face"] for s in cycle) for cycle in (stats[:37], stats[37:])):
                raise RuntimeError(f"Second fold did not make contact in {case}")
            if not 0 < totals["broadphase_builds"] <= 64 or totals["narrow_visits"] <= totals["candidates"]:
                raise RuntimeError(f"Expected candidate reuse within each substep in {case}")
            if not totals["point_face"] or not totals["edge_edge"] or residual > 3:
                raise RuntimeError(f"Missing or unresolved contact in {case}")
            # While the partner is absent only the original lining plane exists as a reference.
            live = [row for row in rows if kind != "remove" or row["frame"] != 21]
            max_live = max(row["gap_mm"] for row in live)
            summary[case]["max_attached_mm"] = max_live
            if kind == "remove" and (not 1 < rows[21]["gap_mm"] < 8 or rows[22]["gap_mm"] > 0.5):
                raise RuntimeError(f"Expected one absent frame and prompt recovery in {case}")
            # At least 90% of the 10 mm target separation must remain on every attached frame.
            if max_live > 1 or duration > 12:
                raise RuntimeError(f"Unexpected penetration in {case}")
            if bool(totals["overflow_passes"]) != (mode == 3) or (mode in (1, 2) and not totals["parallel_ranges"]):
                raise RuntimeError(f"Capacity or parallel branch was not exercised in {case}")
            if reference is None:
                reference = rows
            for row, expected in zip(rows, reference):
                for key in ("positions", "velocities", "gap_mm"):
                    if row[key] != expected[key]:
                        raise RuntimeError(f"{case} frame {row['frame']}: {key} differs from serial")
                for key in ("candidates", "broadphase_builds", "narrow_visits", "point_face", "edge_edge", "intersections", "peak_m", "residual_m"):
                    if row["stats"][key] != expected["stats"][key]:
                        raise RuntimeError(f"{case} frame {row['frame']}: {key} differs from serial")
    return summary


def replay(binary, project, folder):
    folder.mkdir()
    args = ["--rendering-driver", "vulkan", "--fixed-fps", "90", "--quit-after", "320", "--", "--verify", f"--captures={folder}"]
    lines = run(binary, args, project, folder / "engine.log")
    if [s for s in lines if s.startswith("M4_RESULT ")] != ["M4_RESULT []"] or any("leaked" in s for s in lines):
        raise RuntimeError(f"Lifecycle or script failure in {folder}")
    frames = [json.loads(s.removeprefix("M4_TRACE ")) for s in lines if s.startswith("M4_TRACE ")]
    with (folder / "frames.jsonl").open("w", encoding="utf-8") as stream:
        for row in frames:
            stream.write(json.dumps(row, sort_keys=True, allow_nan=False) + "\n")
    summary = validate(frames)
    timing = {}
    for line in lines:
        if not line.startswith("M4_BENCH "):
            continue
        data = json.loads(line.removeprefix("M4_BENCH "))
        if len(data["usec"]) != 31:
            raise RuntimeError("Incomplete timing samples")
        for label, samples in zip(("advance_flush", "flush", "through_post_draw"), zip(*data["usec"])):
            timing[f"{data['actors']}_{NAMES[data['mode']]}_{label}_ms"] = {
                f"p{q}": sorted(samples)[math.ceil(q * len(samples) / 100)-1] / 1000 for q in (50, 95)}
    if len(timing) != 12:
        raise RuntimeError("Missing benchmark")
    for n in (1, 3):
        hashes = [digest(folder / f"{n}_0_{tick}.png") for tick in (14, 24, 34)]
        if len(set(hashes)) < 2 or hashes != [digest(folder / f"{n}_2_{tick}.png") for tick in (14, 24, 34)]:
            raise RuntimeError(f"Serial and batch image mismatch with {n} actors")
    return {"cases": summary, "timing": timing, "trace": digest(folder / "frames.jsonl")}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--editor", type=Path, default=BIN / "godot.windows.editor.x86_64.console.exe")
    parser.add_argument("--template", type=Path, default=BIN / "godot.windows.template_debug.x86_64.exe")
    parser.add_argument("--out", type=Path, default=BIN / "cloth_m4" / datetime.now().strftime("%Y%m%d-%H%M%S"))
    args = parser.parse_args()
    editor, template = (p.resolve(strict=True) for p in (args.editor, args.template))
    out = args.out.resolve()
    out.mkdir(parents=True)
    unit(out)
    build = out / "export"
    build.mkdir()
    game = build / "cloth_m4.exe"
    with tempfile.TemporaryDirectory(prefix="cloth_m4_") as temp:
        project = Path(temp) / "fold"
        shutil.copytree(PROJECT, project, ignore=shutil.ignore_patterns(".godot", "*.uid", "export_presets.cfg"))
        (project / "export_presets.cfg").write_text(f"""[preset.0]
name="M4"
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
        run(editor, ["--headless", "--export-debug", "M4", str(game)], project, out / "export.log")
        results = {"editor": replay(editor, project, out / "editor"),
                   "export": replay(game, build, out / "exported"),
                   "repeat": replay(game, build, out / "repeat")}
    run(game, ["--rendering-driver", "vulkan", "--fixed-fps", "60", "--quit-after", "140", "--",
               f"--preview={out / 'preview.png'}"], build, out / "preview.log")
    if not (out / "preview.png").is_file():
        raise RuntimeError("Missing demonstration preview")
    if len({entry["trace"] for entry in results.values()}) != 1:
        raise RuntimeError("Editor, export or repeat trajectory mismatch")
    with zipfile.ZipFile(out / "cloth_m4.zip", "w", zipfile.ZIP_DEFLATED) as package:
        for path in [game, game.with_suffix(".pck")]:
            package.write(path, path.name)
    files = [editor, template, game, game.with_suffix(".pck"), Path(__file__).resolve(), HERE / "run.py",
             *PROJECT.rglob("*"), *(ROOT / "modules/cloth_sim").rglob("*")]
    report = {"sha256": {str(f): digest(f) for f in files if f.is_file() and ".godot" not in f.parts},
              "results": results}
    (out / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False), encoding="utf-8")
    print(out, results["export"]["trace"], results["export"]["timing"])


if __name__ == "__main__":
    main()
