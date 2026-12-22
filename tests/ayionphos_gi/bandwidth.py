"""Summarize sampled GI Lab --diag payloads. These are logical bytes, not DRAM counters."""

import argparse
import json
import math
from pathlib import Path
from statistics import median


def samples(lines):
    rows, uploads = [], []
    row = None
    for line in lines:
        tag, _, fields = line.strip().partition(" ")
        if tag not in {"AY_RAY_STATS", "AY_RC_STATS_RAYS", "AY_DYN_STATS"}:
            continue
        data = dict(field.split("=", 1) for field in fields.split())
        frame = int(data["frame"])
        if tag == "AY_DYN_STATS":
            # CPU intervals and asynchronous GPU records need not arrive together.
            uploads.append(dict(end_frame=frame, bytes=int(data["upload_bytes"]), calls=int(data["upload_calls"])))
            continue
        kind = data["kind"] if tag == "AY_RAY_STATS" else "rc"
        if kind == "diffuse":
            # Frame indices can restart within one process.
            w, h = map(int, data["size"].split("x"))
            if min(w, h) <= 0:
                raise ValueError("Invalid internal size")
            # Temporal always stores two histories, ambient, reflection (RGBA16F) and depth (R32F).
            row = dict(frame=frame, mode=data["mode"], size=data["size"], temporal=w * h * 36)
            rows.append(row)
        if not row or row["frame"] != frame or row["mode"] != data["mode"] or kind in row:
            raise ValueError("Unpaired or duplicate counters: " + line)
        if kind == "rc":
            # 8x8 RGBA16F scratch store and fetch, R32F depth, 10x10 RGBA16F border commit.
            row[kind] = int(data["scheduled"]) * (64 * (8 + 8 + 4) + 100 * 8)
        elif kind in ("diffuse", "glossy"):
            if data["conserved"] != "1" or int(data["overflow"]) or int(data["overflow2"]):
                raise ValueError("Invalid queue accounting: " + line)
            # Three vec4 per compacted ray. Hybrid misses write/read a uint and reread the ray.
            row[kind] = int(data["queued"]) * 96 + int(data["queued2"]) * (8 + 48)
        else:
            raise ValueError("Unknown counter " + kind)
    if not rows:
        raise ValueError("No GPU samples. Capture GI Lab with --diag.")
    return rows, uploads


def report(lines, fps):
    if not math.isfinite(fps) or fps <= 0:
        raise ValueError("Invalid target FPS")
    rows, uploads = samples(lines)
    groups = {}
    for row in rows:
        keys = [key for key in ("temporal", "diffuse", "glossy", "rc") if key in row]
        name = " ".join([row["mode"], row["size"], *keys])
        row["bytes"] = sum(row[k] for k in keys)
        groups.setdefault(name, []).append(row["bytes"])
    summary = {}
    for name, values in groups.items():
        p95 = sorted(values)[math.ceil(len(values) * 0.95) - 1]
        summary[name] = dict(samples=len(values), median_bytes=median(values), p95_bytes=p95,
                             median_GB_s=median(values) * fps / 1e9, p95_GB_s=p95 * fps / 1e9)
    return dict(metric="logical queue, RC and temporal store payload, not measured DRAM", target_fps=fps,
                groups=summary, gpu_samples=rows, upload_intervals=uploads)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--fps", type=float, default=60)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    with args.log.open(encoding="utf8") as log:
        result = report(log, args.fps)
    args.out.write_text(json.dumps(result, indent=2) + "\n", encoding="utf8")
    print(json.dumps(result["groups"], indent=2))
