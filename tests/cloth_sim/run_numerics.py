"""Check native cloth trajectories using a fresh, headless Godot project."""

import argparse
from datetime import datetime
import json
import math
from pathlib import Path
import tempfile

from run import BIN, HERE, digest, run

BASELINE = HERE / "baselines" / "trajectories_v1.jsonl"
FIXTURES = ("numerics.gd", "m1/chains.gd", "m1/m20.gd", "m2/network.gd", "m2/review.gd", "m2/surfaces.gd")
RATES = (30, 60, 90, 120)
RMS_MM = 0.5
PEAK_MM = 2.0


def prepare(project):
    for name in FIXTURES:
        # Normalize line endings so the fixture hashes survive a Windows checkout.
        (project / Path(name).name).write_bytes((HERE / name).read_text(encoding="utf-8").encode("utf-8"))
    (project / "project.godot").write_bytes(
        b'config_version=5\n[application]\nconfig/name="Cloth numerics"\nrun/main_scene="res://main.tscn"\n'
    )
    (project / "main.tscn").write_bytes(
        b'[gd_scene load_steps=2 format=3]\n[ext_resource type="Script" path="res://numerics.gd" id="1"]\n'
        b'[node name="Numerics" type="Node3D"]\nscript = ExtResource("1")\n'
    )
    return {p.name: digest(p) for p in sorted(project.iterdir())}


def validate(channels, rows):
    if not channels or not all(isinstance(c, str) and c for c in channels) or len(set(channels)) != len(channels):
        raise ValueError("Invalid sample channels")
    if len(rows) != 2 * sum(RATES):
        raise ValueError(f"Incomplete trace: {len(rows)} frames")
    offset = 0
    for fps in RATES:
        for frame in range(2 * fps):
            row = rows[offset]
            steps = (frame + 1) * 90 // fps - frame * 90 // fps
            if (len(row) != 3 + 3 * len(channels) or row[:3] != [fps, frame, steps]
                    or not all(type(v) is int for v in row)):
                raise ValueError(f"Malformed trace at {fps} FPS, frame {frame}")
            offset += 1


def compare(channels, reference, actual):
    validate(channels, reference)
    validate(channels, actual)
    stats = {}
    failures = []
    offset = 0
    for fps in RATES:
        block = slice(offset, offset + 2 * fps)
        by_channel = {}
        for i, name in enumerate(channels):
            xyz = slice(3 + 3 * i, 6 + 3 * i)
            errors = [math.dist(r[xyz], a[xyz]) / 1000 for r, a in zip(reference[block], actual[block])]
            peak = max(errors)
            rms = math.sqrt(math.fsum(e * e for e in errors) / len(errors))
            worst = errors.index(peak)
            by_channel[name] = {"rms_mm": rms, "peak_mm": peak, "worst_frame": worst}
            if rms > RMS_MM or peak > PEAK_MM:
                failures.append(f"{fps} FPS {name}: RMS {rms:.4f} mm, peak {peak:.4f} mm at frame {worst}")
        stats[fps] = by_channel
        offset += 2 * fps
    return stats, failures


def capture(binary, cwd, out, label, fixtures):
    lines = run(binary, ["--headless", "--fixed-fps", "90", "--quit-after", "650"], cwd, out / f"{label}.log")

    def records(prefix):
        return [json.loads(s[len(prefix):]) for s in lines if s.startswith(prefix)]

    channels, = records("CHANNELS ")
    rows = records("SAMPLE ")
    bounds = records("BOUNDS ")
    if records("NUMERICS ") != [[]] or [b[0] for b in bounds] != list(RATES):
        raise ValueError(f"Incomplete {label} checks")
    validate(channels, rows)
    header = {
        "format": 1, "unit": "um", "channels": channels, "fixtures_sha256": fixtures,
        "engine": next(s for s in lines if s.startswith("Godot Engine")).split(" - ")[0],
        "binary_sha256": digest(binary),
    }
    trace = out / f"{label}.jsonl"
    with trace.open("x", encoding="utf-8", newline="\n") as stream:
        for item in [header, *rows]:
            stream.write(json.dumps(item, separators=(",", ":"), allow_nan=False) + "\n")
    return header, rows, bounds


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--editor", type=Path, default=BIN / "godot.windows.editor.x86_64.exe")
    parser.add_argument("--out", type=Path, default=BIN / "cloth_numerics" / datetime.now().strftime("%Y%m%d-%H%M%S-%f"))
    parser.add_argument("--exports", action="store_true", help="Also check Windows Debug and Release exports")
    for kind in ("debug", "release"):
        parser.add_argument("--" + kind, type=Path, default=BIN / f"godot.windows.template_{kind}.x86_64.exe")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--baseline", type=Path, default=BASELINE)
    mode.add_argument("--record", action="store_true", help="Write candidate traces only, never replace a baseline")
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True)
    print(out, flush=True)
    editor = args.editor.resolve(strict=True)
    report = {"mode": "record" if args.record else "check", "rms_limit_mm": RMS_MM, "peak_limit_mm": PEAK_MM,
              "runner_sha256": digest(Path(__file__)), "runs": {}, "failures": []}
    if not args.record:
        reference, *expected = [json.loads(line) for line in args.baseline.read_text(encoding="utf-8").splitlines()]
        report["baseline_sha256"] = digest(args.baseline)
    with tempfile.TemporaryDirectory(prefix="cloth_numerics_") as temp:
        project = Path(temp)
        fixtures = prepare(project)
        if args.exports:
            presets = ['[preset.0]', 'name="Numerics"', 'platform="Windows Desktop"', 'export_filter="all_resources"',
                       'runnable=true', 'include_filter=""', 'exclude_filter=""',
                       '[preset.0.options]', 'binary_format/architecture="x86_64"', 'binary_format/embed_pck=false',
                       'application/modify_resources=false']
            for kind in ("debug", "release"):
                template = getattr(args, kind).resolve(strict=True)
                presets.append(f'custom_template/{kind}="{template.as_posix()}"')
                report[f"{kind}_template_sha256"] = digest(template)
            (project / "export_presets.cfg").write_text("\n".join(presets) + "\n", encoding="utf-8")
            run(editor, ["--headless", "--import"], project, out / "import.log")
        for label in (("editor", "debug", "release") if args.exports else ("editor",)):
            binary, cwd = editor, project
            if label != "editor":
                cwd = out / label
                cwd.mkdir()
                binary = cwd / "cloth.exe"
                run(editor, ["--headless", "--export-" + label, "Numerics", str(binary)], project, out / f"export_{label}.log")
                report[f"{label}_pck_sha256"] = digest(binary.with_suffix(".pck"))
            header, rows, bounds = capture(binary, cwd, out, label, fixtures)
            if args.record and label == "editor":
                reference, expected = header, rows
            entry = {"binary_sha256": header["binary_sha256"], "bounds_m": bounds, "frames": len(rows)}
            report["runs"][label] = entry
            if not args.record or label != "editor":
                for key in ("format", "unit", "channels", "fixtures_sha256"):
                    if reference[key] != header[key]:
                        raise ValueError(f"Baseline mismatch: {key}. Review the fixture before recording a candidate.")
                entry["errors"], failures = compare(header["channels"], expected, rows)
                report["failures"].extend(f"{label}: {error}" for error in failures)
    (out / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    if report["failures"]:
        raise SystemExit("\n".join(report["failures"]))
    print("Candidate recorded" if args.record else "Numerical checks passed", ", ".join(report["runs"]))


if __name__ == "__main__":
    main()
