"""Reproduce the M7 editor, reimport, scene round trip and export checks in a fresh project."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import shutil
import tempfile

from run import BIN, HERE, ROOT, digest, run


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--editor", type=Path, default=BIN / "godot.windows.editor.x86_64.console.exe")
    for kind in ("debug", "release"):
        parser.add_argument("--" + kind, type=Path, default=BIN / f"godot.windows.template_{kind}.x86_64.exe")
    parser.add_argument("--out", type=Path, default=BIN / "cloth_m7" / datetime.now().strftime("%Y%m%d-%H%M%S"))
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True)
    editor = args.editor.resolve(strict=True)
    debug, release = args.debug.resolve(strict=True), args.release.resolve(strict=True)
    artifacts = [editor, debug, release, HERE / "run.py", Path(__file__).resolve()]
    with tempfile.TemporaryDirectory(prefix="cloth_m7_") as temp:
        project = Path(temp)
        plugin = project / "addons/assemble"
        plugin.mkdir(parents=True)
        shutil.copyfile(HERE / "m7/assemble.gd", plugin / "assemble.gd")
        shutil.copyfile(HERE / "m7/run.gd", project / "run.gd")
        (plugin / "plugin.cfg").write_text('[plugin]\nname="Fixture"\nscript="assemble.gd"\n')
        config = project / "project.godot"
        config.write_text('config_version=5\n[application]\nconfig/name="Cloth validation"\n'
                          '[editor_plugins]\nenabled=PackedStringArray("res://addons/assemble/plugin.cfg")\n')
        result = run(editor, ["--headless", "--editor", "--quit-after", "60", "--", "--assemble"], project, out / "assemble.log")
        if "M7_ASSEMBLE true" not in result:
            raise RuntimeError("Assembly failed")
        config.write_text('config_version=5\n[application]\nconfig/name="Cloth validation"\nrun/main_scene="res://demo.tscn"\n')
        plain = config.read_text()
        config.write_text(plain + '[editor_plugins]\nenabled=PackedStringArray("res://addons/assemble/plugin.cfg")\n')
        (project / "panel.obj").write_text("o panel\nv 0 0 0\nv 1 0 0\nv 0 -1 0\nf 1 2 3\n")
        run(editor, ["--headless", "--import"], project, out / "obj_import.log")
        live = run(editor, ["--headless", "--editor", "--quit-after", "1200", "--", "--live"], project, out / "debugger.log")
        if "M7_DEBUG true" not in live or "M7_OBJ true" not in live:
            raise RuntimeError("No remote sample")
        config.write_text(plain)
        shutil.rmtree(plugin)
        shutil.copyfile(project / "demo.tscn", out / "demo.tscn")
        artifacts.append(out / "demo.tscn")
        (project / "export_presets.cfg").write_text(f"""[preset.0]
name="M7"
platform="Windows Desktop"
runnable=true
export_filter="all_resources"
include_filter=""
exclude_filter=""

[preset.0.options]
custom_template/debug="{debug.as_posix()}"
custom_template/release="{release.as_posix()}"
binary_format/architecture="x86_64"
binary_format/embed_pck=false
application/modify_resources=false
""", encoding="utf-8")
        run(editor, ["--headless", "--import"], project, out / "import.log")
        for kind in ["editor", "debug", "release"]:
            game = editor
            if kind != "editor":
                game = out / kind / "cloth.exe"
                game.parent.mkdir()
                run(editor, ["--headless", "--export-" + kind, "M7", str(game)], project, out / f"export_{kind}.log")
                artifacts.extend([game, game.with_suffix(".pck")])
            result = run(game, ["--headless", "--quit-after", "15"], project if game == editor else game.parent, out / f"{kind}.log")
            if "M7_RUNTIME true" not in result:
                raise RuntimeError(kind + " round trip failed")
    artifacts.extend((ROOT / "modules/cloth_sim").rglob("*"))
    artifacts.extend((HERE / "m7").glob("*.gd"))
    hashes = {str(f): digest(f) for f in artifacts if f.is_file()}
    (out / "report.json").write_text(json.dumps({"sha256": hashes}, indent=2), encoding="utf-8")
    print(out, "M7 passed")


if __name__ == "__main__":
    main()
