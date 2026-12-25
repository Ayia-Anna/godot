"""Static, offline review sheet. Use only already captured frames."""
from html import escape
import json


def generate(folder, refs=()):
    def read(name):
        return json.loads((folder / name).read_text(encoding="utf8"))

    verdict = read("verdict.json")
    manifest = read("manifest.json")
    html = ['''<!doctype html><html lang="zh"><meta charset="UTF-8">
<title>GI Lab · 画质复核</title><style>
body{font:16px/1.65 system-ui;background:#11161d;color:#eee;max-width:1420px;margin:3% auto;padding:1em}
a,h2{color:#9cddda}h2{margin-top:2em}main{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:10px}
figure{margin:0;background:#212831;padding:10px}img{width:100%;display:block}td,th{padding:5px 16px;text-align:right}
tr:nth-child(even){background:#212831}.alert{color:#ffbc90}small{color:#aabbd2}code{overflow-wrap:anywhere}</style>
<h1>Ayionphos GI · 画质复核</h1>''']
    html.append(f'<p>{escape(verdict["state"])} · {escape(manifest["size"])} · '
                f'<code>{manifest["binary_sha256"][:16]}</code> · <a href="index.html">分组报告</a></p>')
    html.append(f'<small>采集编号　{escape(manifest.get("capture_id", "未记录"))}</small>')
    if not verdict["release"]:
        html.append('<p class="alert">本次结果不能作为双基线全量通过的证明。</p>')
    for group, errors in verdict["groups"].items():
        if errors:
            html.append(f'<details open class="alert"><summary>{escape(group)} · {len(errors)}</summary>'
                        + '<br>'.join(escape(s) for s in errors) + '</details>')

    def grid(items):
        html.append("<main>")
        for label, src in items:
            html.append(f'<figure><figcaption>{escape(label)}</figcaption>'
                        f'<a href="{src}"><img loading="lazy" src="{src}"></a></figure>')
        html.append("</main>")

    def compare(label, name):
        if not (folder / name).is_file():
            return
        items = [(label + " · 本轮", name)]
        for title, root in refs:
            if root and (root / name).is_file():
                items.append((title, (root / name).resolve().as_uri()))
        grid(items)

    if (folder / "spots/report.json").is_file():
        data = read("spots/report.json")
        html.append("<h2>局部反弹与遮挡</h2><p>读数为取样框的 RGB 均值，范围 0–255。差值为原场景减去对照。"
                    "热图显示逐通道绝对差扩大四倍的结果。</p><table><tr><th>区域</th><th>原场景</th><th>对照</th><th>差值</th></tr>")
        for key, row in data["cases"]["transitions"].items():
            html.append(f'<tr><td>{escape(key)}</td>' + ''.join(f'<td>{row[k]:.2f}</td>'
                        for k in ("original", "control", "response")) + '</tr>')
        html.append("</table>")
        for view, title, control, desc in [("bottle", "玻璃瓶", "muted", "瓶塞停止发光"),
                ("chart", "卷纸", "paper", "纸张改黑"), ("cabinet", "玻璃柜", "zero", "关闭反弹"),
                ("bed", "床底", "zero", "关闭反弹")]:
            grid([(title + " · " + label, f"spots/{view}-{state}.png")
                  for label, state in [("重烘", "original"), (desc, control), ("差异", "delta")]])
            if refs:
                compare(title, f"spots/{view}-original.png")
        if "geometry" in data:
            html.append("<p>独立几何对照 · 每个接收点 256 条余弦加权射线中，首次命中点可见太阳的数量。"
                        "只估算单次漫反射路径的可见性，不能预测像素亮度。</p>")
            html.append("　".join(f'{escape(k)} {v["lit"]}/256' for k,v in data["geometry"].items()))

    for group in ("lab", "room"):
        if not (folder / group / "report.json").is_file():
            continue
        cases = read(group + "/report.json")["cases"]
        html.append(f"<h2>{group} · 静止、运动和停稳</h2>")
        for name, row in cases.items():
            stem = f"{group}/{name}"
            if not (folder / (stem + ".burst.png")).exists():
                continue
            html.append(f'<details open><summary>{escape(name)} · 最大爆发帧 {row["worst"]} · 峰值 {row["peak"]}</summary>')
            grid([(label, stem + suffix) for label,suffix in
                  [("前一帧 / 最差帧 / 后一帧", ".burst.png"), ("脉冲热图", ".peak.png"),
                   ("上版位置对照", ".pair.png")] if (folder / (stem + suffix)).exists()]
                 + ([("长期位置对照", "anchor/" + stem + ".pair.png")]
                    if (folder / ("anchor/" + stem + ".pair.png")).exists() else []))
            html.append("</details>")
    html.append("<h2>关键帧</h2>")
    for label, name in [("漫反射", "lab/diffuse-nogloss-24"), ("镜面", "history/gallery-mirror-baked-024"),
                        ("切回", "history/gallery-mirror-baked-049"), ("恢复", "history/gallery-mirror-baked-055"),
                        ("急停", "room/brake-hybrid-48"), ("停稳", "room/brake-hybrid-72"),
                        ("窗边", "wide/hybrid_31"), ("床底", "history/room-fast-baked-012"),
                        ("透明发光", "lifecycle/receiver-blend"), ("不透明对照", "lifecycle/receiver-standard")]:
        compare(label, name + ".png")
    html.append("</html>")
    (folder / "review.html").write_text("".join(html), encoding="utf8")
