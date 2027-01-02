"""Build a local Windows debug export and compare it to the editor's M0 probe."""

import argparse
from datetime import datetime
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BIN = ROOT / "bin"


def unit(out, *trajectories):
    module = ROOT / "modules" / "cloth_sim"
    # SCons has already located Visual Studio and the Windows SDK for this build.
    env = os.environ.copy()
    env.update(json.loads((ROOT / ".scons_env.json").read_text(encoding="utf-8"))["ENV"])
    compiler = shutil.which("cl.exe", path=env["PATH"])
    if compiler is None:
        raise RuntimeError("Build the Windows editor with MSVC before running the numerical tests")
    exe = out / "chain_test.exe"
    with (out / "unit.log").open("w") as log:
        subprocess.run(
            [compiler, "/nologo", "/std:c++17", "/utf-8", "/EHsc", "/W4", "/WX", f"/Fe{exe}",
             *sorted((module / "solver").glob("*.cpp")), module / "tests/chain_test.cpp"],
            env=env, cwd=out, check=True, stdout=log, stderr=subprocess.STDOUT,
        )
        subprocess.run([exe, *trajectories], cwd=out, check=True, stdout=log, stderr=subprocess.STDOUT)


def digest(path):
    with path.open("rb") as stream:
        return sha256(stream.read()).hexdigest()


def run(binary, args, cwd, log, expected=0):
    command = [str(binary), "--log-file", str(log), *args]
    result = subprocess.run(command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
    text = log.read_text(encoding="utf-8", errors="replace") if log.exists() else ""
    if not text:
        text = result.stdout.decode("utf-8", errors="replace")
        log.write_text(text, encoding="utf-8")
    if result.returncode != expected or "ERROR:" in text or "SCRIPT ERROR" in text:
        raise RuntimeError(f"{log}: expected exit {expected}, got {result.returncode}\n{text[-1400:]}")
    return text.splitlines()


def probe(binary, out, name, delayed):
    directory = out / name
    directory.mkdir()
    args = ["--rendering-driver", "vulkan", "--quit-after", "100", "--", "--check", f"--capture={directory}"]
    if delayed:
        args.append("--delay")
    if "_transformed" in name:
        args.append("--transformed")
    cwd = binary.parent if name.startswith("export") else HERE / "m0"
    lines = run(binary, args, cwd, directory / "engine.log", 2 if delayed else 0)

    def records(tag):
        return [json.loads(line.removeprefix(tag)) for line in lines if line.startswith(tag)]

    frames = records("CLOTH_FRAME ")
    images = records("CLOTH_IMAGE ")
    results = records("CLOTH_RESULT ")
    expected = list(range(1, 12)) if delayed else []
    if [frame["frame"] for frame in frames] != list(range(12)):
        raise RuntimeError(f"{name}: missing or duplicated frames")
    if [image["frame"] for image in images] != [0, 1]:
        raise RuntimeError(f"{name}: missing image comparisons")
    if results != [{"failures": [], "misaligned_frames": expected}]:
        raise RuntimeError(f"{name}: unexpected probe results {results}")
    for frame in frames:
        anchor = frame["anchor"]
        pin = frame["pin"]
        error = sum((a - b) ** 2 for a, b in zip(anchor, pin)) ** 0.5
        if not abs(error - frame["pin_error"]) < 1e-5 or (error > 0.0002) != (frame["frame"] in expected):
            raise RuntimeError(f"{name}: inconsistent marker positions at frame {frame['frame']}")
    with (directory / "frames.jsonl").open("w", encoding="utf-8") as stream:
        for frame in frames:
            stream.write(json.dumps(frame) + "\n")
    return {
        "frames": len(frames),
        "max_pin_error": max(frame["pin_error"] for frame in frames),
        "misaligned_frames": results[0]["misaligned_frames"],
        "images": images,
        "device": next((line for line in lines if "Using Device" in line), ""),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--editor", type=Path, default=BIN / "godot.windows.editor.x86_64.exe")
    parser.add_argument("--template", type=Path, default=BIN / "godot.windows.template_debug.x86_64.exe")
    parser.add_argument("--out", type=Path, default=BIN / "cloth_m0" / datetime.now().strftime("%Y%m%d-%H%M%S"))
    args = parser.parse_args()
    editor = args.editor.resolve(strict=True)
    template = args.template.resolve(strict=True)
    out = args.out.resolve()
    out.mkdir(parents=True)
    print(out, flush=True)
    build = out / "export"
    build.mkdir()
    exported = build / "cloth_m0.exe"
    # Keep machine-specific template paths and generated import metadata out of the project.
    with tempfile.TemporaryDirectory(prefix="cloth_m0_") as temp:
        project = Path(temp)
        for filename in ("project.godot", "probe.tscn", "probe.gd"):
            shutil.copyfile(HERE / "m0" / filename, project / filename)
        (project / "export_presets.cfg").write_text(
            f"""[preset.0]
name="M0"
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
""",
            encoding="utf-8",
        )
        run(editor, ["--headless", "--import"], project, out / "import.log")
        run(editor, ["--headless", "--export-debug", "M0", str(exported)], project, out / "export.log")

    sources = [HERE / "run.py", *(HERE / "m0").glob("*"), *(ROOT / "modules" / "cloth_sim").rglob("*")]
    report = {
        "editor": str(editor),
        "template": str(template),
        "editor_sha256": digest(editor),
        "template_sha256": digest(template),
        "export_sha256": digest(exported),
        "pck_sha256": digest(exported.with_suffix(".pck")),
        "sources": {
            p.relative_to(ROOT).as_posix(): digest(p)
            for p in sorted(sources)
            if p.is_file() and p.suffix not in (".pyc", ".uid")
        },
        "checks": {},
    }
    for name, binary in (("editor", editor), ("export", exported),
                         ("editor_transformed", editor), ("export_transformed", exported)):
        for delayed in (False, True):
            key = name + ("_delay" if delayed else "_normal")
            report["checks"][key] = probe(binary, out, key, delayed)
            print(f"{key}: PASS", flush=True)
    (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
