#!/usr/bin/env python3
"""Package built Godot WebGPU export templates into an official .tpz archive.

The resulting .tpz can be installed directly inside the matching Godot editor via:
    Editor -> Manage Export Templates -> Install from File...

Usage:
    python platform/web/package_webgpu_tpz.py
    python platform/web/package_webgpu_tpz.py --output bin/custom.tpz --require-complete
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import zipfile
from pathlib import Path

# Mapping: (scons bin zip filename) -> (official filename inside templates/ in .tpz, expected threads, expected dlink)
TEMPLATE_SPECS = [
    ("godot.web.template_debug.wasm32.nothreads.zip", "web_nothreads_debug.zip", False, False),
    ("godot.web.template_release.wasm32.nothreads.zip", "web_nothreads_release.zip", False, False),
    ("godot.web.template_debug.wasm32.zip", "web_debug.zip", True, False),
    ("godot.web.template_release.wasm32.zip", "web_release.zip", True, False),
    ("godot.web.template_debug.wasm32.nothreads.dlink.zip", "web_dlink_nothreads_debug.zip", False, True),
    ("godot.web.template_release.wasm32.nothreads.dlink.zip", "web_dlink_nothreads_release.zip", False, True),
    ("godot.web.template_debug.wasm32.dlink.zip", "web_dlink_debug.zip", True, True),
    ("godot.web.template_release.wasm32.dlink.zip", "web_dlink_release.zip", True, True),
]


def load_version_config(repo_root: Path) -> tuple[str, str]:
    """Return (GODOT_VERSION_FULL_CONFIG, archive_tag) matching core/version.h."""
    ns: dict[str, object] = {}
    exec((repo_root / "version.py").read_text(encoding="utf-8"), ns)
    major = int(ns["major"])
    minor = int(ns["minor"])
    patch = int(ns.get("patch", 0))
    status = str(ns["status"])
    module_config = str(ns.get("module_config", ""))

    ver_num = f"{major}.{minor}.{patch}" if patch else f"{major}.{minor}"
    full_config = f"{ver_num}.{status}{module_config}"
    archive_tag = f"v{ver_num}-{status}"
    return full_config, archive_tag


def get_git_head(repo_root: Path) -> str:
    try:
        out = subprocess.check_output(
            ["git", "rev-parse", "HEAD"],
            cwd=str(repo_root),
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        return out
    except Exception:
        return ""


def inspect_template_zip(
    zip_path: Path, expected_threads: bool, expected_dlink: bool, expected_hash: str
) -> tuple[dict, bool]:
    with zipfile.ZipFile(zip_path, "r") as zf:
        names = set(zf.namelist())
        if "godot.manifest.json" not in names:
            raise ValueError(f"{zip_path.name}: missing godot.manifest.json (not a WebGPU manifest template)")
        manifest = json.loads(zf.read("godot.manifest.json").decode("utf-8"))
        if not manifest.get("webgpu", False):
            raise ValueError(f"{zip_path.name}: manifest has webgpu != true")
        if bool(manifest.get("threads", False)) != expected_threads:
            raise ValueError(
                f"{zip_path.name}: manifest threads={manifest.get('threads')} != expected {expected_threads}"
            )
        if bool(manifest.get("dlink", False)) != expected_dlink:
            raise ValueError(
                f"{zip_path.name}: manifest dlink={manifest.get('dlink')} != expected {expected_dlink}"
            )
        if expected_dlink and "godot.side.wasm" not in names:
            raise ValueError(f"{zip_path.name}: dlink template missing godot.side.wasm")

        wasm_entry = "godot.side.wasm" if "godot.side.wasm" in names else "godot.wasm"
        hash_matches = True
        if expected_hash:
            wasm_bytes = zf.read(wasm_entry)
            hash_matches = expected_hash.encode("ascii") in wasm_bytes
        return manifest, hash_matches


def main() -> int:
    parser = argparse.ArgumentParser(description="Package WebGPU Web export templates into an official .tpz file.")
    parser.add_argument("--bin-dir", type=Path, default=None, help="Directory containing built template ZIPs (default: <repo>/bin)")
    parser.add_argument("--output", type=Path, default=None, help="Output .tpz path (default: bin/Godot_<tag>_webgpu_export_templates.tpz)")
    parser.add_argument("--allow-hash-mismatch", action="store_true", help="Do not fail if a template's embedded git hash differs from HEAD")
    parser.add_argument("--require-all", action="store_true", help="Fail unless all 8 Web template variants exist")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    bin_dir = (args.bin_dir or (repo_root / "bin")).resolve()
    full_config, archive_tag = load_version_config(repo_root)
    git_head = get_git_head(repo_root)

    output_path = (
        args.output
        if args.output is not None
        else (bin_dir / f"Godot_{archive_tag}_webgpu_export_templates.tpz")
    ).resolve()

    found: list[tuple[Path, str, dict]] = []
    missing: list[str] = []
    hash_mismatches: list[str] = []

    for src_name, tpz_name, exp_threads, exp_dlink in TEMPLATE_SPECS:
        src_path = bin_dir / src_name
        if not src_path.is_file():
            missing.append(f"{src_name} ({tpz_name})")
            continue
        manifest, hash_ok = inspect_template_zip(src_path, exp_threads, exp_dlink, git_head)
        if not hash_ok:
            hash_mismatches.append(src_name)
        found.append((src_path, tpz_name, manifest))

    if not found:
        print(f"ERROR: No WebGPU template ZIPs found in {bin_dir}", file=sys.stderr)
        return 1

    if args.require_all and missing:
        print("ERROR: Missing templates:\n  " + "\n  ".join(missing), file=sys.stderr)
        return 1

    if hash_mismatches and not args.allow_hash_mismatch:
        print(
            f"ERROR: Embedded GODOT_VERSION_HASH does not match HEAD ({git_head[:10]}) in:\n  "
            + "\n  ".join(hash_mismatches)
            + "\nRebuild those templates from the same commit as the editor so baked shaders match, "
            "or pass --allow-hash-mismatch.",
            file=sys.stderr,
        )
        return 1

    output_path.parent.mkdir(parents=True, exist_ok=True)
    # Inner template ZIPs are already compressed; store them without re-deflating for fast install.
    with zipfile.ZipFile(output_path, "w", compression=zipfile.ZIP_STORED) as tpz:
        tpz.writestr("templates/version.txt", full_config + "\n")
        for src_path, tpz_name, _manifest in found:
            tpz.write(src_path, arcname=f"templates/{tpz_name}")

    total_mb = output_path.stat().st_size / (1024 * 1024)
    print(f"Created {output_path} ({total_mb:.2f} MB)")
    print(f"  templates/version.txt = {full_config}")
    if git_head:
        print(f"  git HEAD              = {git_head[:10]}")
    print("  Included templates:")
    for src_path, tpz_name, manifest in found:
        mb = src_path.stat().st_size / (1024 * 1024)
        print(
            f"    - templates/{tpz_name:32s} ({mb:5.2f} MB)  "
            f"threads={manifest.get('threads')} dlink={manifest.get('dlink')} "
            f"shaderVer={manifest.get('shaderContainerVersion')}"
        )
    if missing:
        print("  Not included (not built):")
        for m in missing:
            print(f"    - {m}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
