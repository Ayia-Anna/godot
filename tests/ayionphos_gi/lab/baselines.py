"""Freeze an explicitly reviewed, independent GI Lab capture. No automatic promotion."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
from datetime import datetime, timezone


def read(path):
    return json.loads(path.read_text(encoding="utf8"))


def digest(path):
    with path.open("rb") as stream:
        h = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
        return h.hexdigest()


def eligible(folder, groups):
    verdict = read(folder / "verdict.json")
    manifest = read(folder / "manifest.json")
    if (verdict.get("suite") != "all" or verdict.get("complete") is not True
            or verdict.get("state") not in ("CAPTURED", "PASS")
            or verdict.get("groups") != {g: [] for g in groups}
            or manifest.get("diag") is not False or not manifest.get("capture_id")):
        raise ValueError("Only complete, clean, non-diagnostic all captures can be reviewed")
    for group in groups:
        if read(folder / group / "report.json").get("failures") != []:
            raise ValueError("Failed or incomplete group: " + group)
    return manifest


def evidence(folder, groups):
    yield from ("manifest.json", "verdict.json", "summary.json", "index.html", "review.html")
    for group in groups:
        for name in ("report.json", "engine.log", "index.html"):
            yield group + "/" + name
        if group == "stress":
            yield "stress/curves.npz"
        for image in sorted((folder / group).glob("*.png")):
            yield image.relative_to(folder).as_posix()


def freeze(src, dst, role, reviewer, notes, groups):
    if not reviewer.strip() or not notes.strip() or role not in ("anchor", "previous"):
        raise ValueError("Provide reviewer, review findings and reference role")
    if dst.resolve().is_relative_to(src.resolve()):
        raise ValueError("Keep the archive outside the capture")
    manifest = eligible(src, groups)
    engine = Path(manifest["engine"])
    if digest(engine) != manifest["binary_sha256"]:
        raise ValueError("The captured binary has changed")
    dst.mkdir(parents=True, exist_ok=False)
    records = {}
    for name in [*evidence(src, groups), engine.name]:
        target = dst / name
        target.parent.mkdir(exist_ok=True)
        shutil.copyfile(engine if name == engine.name else src / name, target)
        records[name] = digest(target)
    if records[engine.name] != manifest["binary_sha256"]:
        raise ValueError("Engine changed during archival")
    approval = dict(role=role, reviewer=reviewer, notes=notes, utc=datetime.now(timezone.utc).isoformat(),
                    capture_id=manifest["capture_id"], files=records)
    (dst / "approval.json").write_text(json.dumps(approval, indent=2, ensure_ascii=False), encoding="utf8")
    for name in [*records, "approval.json"]:
        (dst / name).chmod(0o444)


def validate(folder, role, groups):
    approval = read(folder / "approval.json")
    manifest = eligible(folder, groups)
    if (approval["role"] != role or not approval["reviewer"].strip() or not approval["notes"].strip()
            or approval["capture_id"] != manifest["capture_id"]):
        raise ValueError("Wrong approval role or capture identity")
    binary = Path(manifest["engine"]).name
    records = approval["files"]
    if records.get(binary) != manifest["binary_sha256"]:
        raise ValueError("Missing approved binary")
    expected = {*evidence(folder, groups), binary}
    if set(records) != expected:
        raise ValueError("Frozen evidence inventory changed")
    for name in expected:
        if records.get(name) != digest(folder / name):
            raise ValueError("Frozen evidence changed: " + name)
    return manifest


def check_pair(previous, anchor, groups):
    first = validate(previous, "previous", groups)
    second = validate(anchor, "anchor", groups)
    if first["capture_id"] == second["capture_id"]:
        raise ValueError("A copied capture cannot be its own anchor")
    for key in ("files", "size", "test_dynamic_bounce"):
        if first[key] != second[key]:
            raise ValueError("Incompatible references: " + key)


if __name__ == "__main__":
    from run import GROUPS, ROOT
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--role", choices=["anchor", "previous"], required=True)
    parser.add_argument("--reviewer", required=True)
    parser.add_argument("--notes", required=True)
    args = parser.parse_args()
    if args.archive.resolve().is_relative_to(ROOT):
        parser.error("Keep archives outside the lab")
    freeze(args.capture, args.archive, args.role, args.reviewer, args.notes, GROUPS)
