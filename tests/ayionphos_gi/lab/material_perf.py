"""Paired moving-proxy timings. Frame intervals include deferred work outside inject_dynamic_meshes."""

import csv
import html
import json

import numpy as np

from checks import load_run


MODES = ("builtin", "cached", "realtime", "animated")
COUNTS = (1, 10, 50)


def evaluate(folder):
    lines, _, report = load_run(folder, None, [])
    samples = {}
    for line in lines:
        if not line.startswith("MATERIAL "):
            continue
        turn, n, mode, before, after, timing = json.loads(line[9:])
        key = (turn, n, mode)
        data = np.asarray(timing, dtype=float)
        if key in samples or data.shape != (360, 3) or not np.isfinite(data).all() or data.min() <= 0:
            raise ValueError(f"Invalid timing samples {key}")
        expected = 0 if mode == "builtin" else n
        captures = after["captures"] - before["captures"]
        if any(s["surfaces"] != expected for s in (before, after)) or before["captures"] < expected:
            raise ValueError(f"Missing warm captures {key}")
        if mode in ("builtin", "cached"):
            if captures or before["pending"] or after["pending"]:
                raise ValueError(f"Unexpected steady-state capture {key}")
        elif not 0 < captures <= len(data):
            raise ValueError(f"Missing refresh or exceeded frame budget {key}")
        samples[key] = data, captures
    expected_keys = {(r, n, m) for r in range(4) for n in COUNTS for m in MODES}
    if samples.keys() != expected_keys:
        raise ValueError("Incomplete material benchmark")

    rows = []
    for n in COUNTS:
        for mode in MODES:
            turns = [samples[r, n, mode] for r in range(4)]
            frame, inject, gpu = np.vstack([t[0] for t in turns]).T
            captures = sum(t[1] for t in turns)
            paired = [(t[0][:, 0].mean() - samples[r, n, "builtin"][0][:, 0].mean()) / 1000
                      for r, t in enumerate(turns)]
            if mode == "builtin":
                base_frame, base_inject = frame.mean(), inject.mean()
            row = dict(objects=n, mode=mode, frame_ms=frame.mean()/1000,
                       delta_ms=np.mean(paired), delta_pct=100*(frame.mean()/base_frame - 1),
                       frame_p50_ms=np.median(frame)/1000, frame_p95_ms=np.percentile(frame, 95)/1000,
                       inject_us=inject.mean(), delta_inject_us=inject.mean()-base_inject,
                       inject_p95_us=np.percentile(inject, 95), viewport_gpu_ms=gpu.mean(),
                       captures=captures, hz_per_object=captures*1e6/frame.sum()/n)
            rows.append(row)
            report["cases"][f"{n}-{mode}"] = dict(row, paired_delta_ms=paired)
    (folder/"report.json").write_text(json.dumps(report, indent=2, allow_nan=False), encoding="utf8")
    with (folder/"timings.csv").open("w", newline="", encoding="utf8") as out:
        writer = csv.DictWriter(out, fieldnames=rows[0])
        writer.writeheader()
        writer.writerows(rows)

    page = ['<meta charset="utf-8"><style>body{font:16px/1.6 system-ui;margin:5%;color:#15283b}'
            'td,th{padding:8px 12px;text-align:right;border-bottom:1px solid #ccd7e0}'
            'th,tr:nth-child(4n+2){background:#eaf3fa}table{font-variant-numeric:tabular-nums}</style>',
            '<h1>动态材质注入 · 移动物体</h1>', html.escape(report["device"]),
            '<p>Hybrid 六球室，每个物体独立网格与材质。每组 4 轮，每轮预热 96 帧、记录 360 帧。'
            '实时模式目标为每物体 15 Hz，所有物体合计每帧最多提交一批。</p>',
            '<table><tr><th>数量</th><th>材质</th><th>平均帧时 ms</th><th>差值 ms</th><th>差值 %</th>'
            '<th>P95 ms</th><th>注入调用 µs</th><th>视口 GPU ms</th><th>每物体实际 Hz</th></tr>']
    names = dict(builtin="内置", cached="命中缓存", realtime="实时恒定", animated="实时动画")
    for row in rows:
        page.append(f'<tr><td>{row["objects"]}</td><td>{names[row["mode"]]}</td>'
                    f'<td>{row["frame_ms"]:.3f}</td><td>{row["delta_ms"]:+.3f}</td>'
                    f'<td>{row["delta_pct"]:+.1f}</td><td>{row["frame_p95_ms"]:.3f}</td>'
                    f'<td>{row["inject_us"]:.1f}</td><td>{row["viewport_gpu_ms"]:.3f}</td>'
                    f'<td>{row["hz_per_object"]:.2f}</td></tr>')
    page.append('</table><p>差值相对同数量内置材质。实时恒定与内置均为固定红光，实时动画用 TIME 改变强度。'
                '帧时包含异步处理，注入调用和视口 GPU 计时仅覆盖各自区间，不可相加。Hz 按实时时钟统计提交批次。</p>'
                '<a href="timings.csv">CSV</a> · <a href="report.json">分轮差值</a> · <a href="engine.log">原始数据</a>')
    (folder/"index.html").write_text("".join(page), encoding="utf8")
    return report["failures"]
