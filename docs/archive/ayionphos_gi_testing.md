> 历史资料，仅反映记录时的设计或测试条件。当前实现与验收状态见[技术评审](../ayionphos_gi_review.md)。

# GI Lab 早期验收记录

## 6. 首轮实测与需要继续跟踪的缺陷

本机 RTX 3080 Ti，Vulkan Forward+，960×540，2026-12-22。[总报告](../../bin/gi-solo/suite/index.html) · [历史故障](../../bin/gi-solo/suite/history/index.html) · [性能](../../bin/gi-solo/suite/perf/index.html)。链接为本机生成物。此轮用于记录现状，尚未批准为无缺陷基线。

| 现象 | 观测值 | 处置 |
|---|---|---|
| Live 镜面突然变黑 | 红板区域回转后前四个采样中的最大黑像素比例 100%，Semi-Baked 为 0% | 比较 [起点](../../bin/gi-solo/suite/history/gallery-mirror-live-000.png) 和 [返回首帧](../../bin/gi-solo/suite/history/gallery-mirror-live-049.png)，保留失败 |
| Semi-Baked 首次移动色差 | 前移 6 cm 的 165 点平均通道差为 10.16，稳定后同一路径 0.64，4.32 m 扫描最差相邻差为 0.72 | 保留失败，结合下行固定相机对照，尚不能判定为 RC 跨层接管错误 |
| Semi-Baked 启动漂移 | 不移动相机，两次间隔 150 帧的读数仍相差 10.12，后续固定相机只差 0.45 | 先查加载和预热阶段的间接光历史。两条路径前置场景不同，仍需排查跨场景历史影响 |

主房间整视口 GPU 中位数为关闭 GI 1.567 ms，Live 2.793 ms，Semi-Baked 2.863 ms，Hybrid 3.283 ms，Hybrid 隐藏体积 2.842 ms。六球室中，1、10、50 个代理每帧注入调用中位数分别为 0.431、1.930、8.771 ms。均为当前设备观察值，未设为所有设备通用的预算。性能首次采集仅说明数据完整，只有配对比较才可判断性能是否回退。

## 7. 阶段 1 修复与定位验收记录（2026-12-22）

阶段 1 在同一测试机（RTX 3080 Ti，Vulkan Forward+，960×540）完成全部修复与配对复测：

1. **三条 `history` 报警全部关闭**（[history 报告](../../bin/gi-p1-history/history/index.html)）：
   - `gallery-mirror-live`：`panel_black` `1.000 → 0.289`，`panel_drop` `+11.90 → −6.53`，`first` `24.97 → 12.26`，`settle64` `3.99 → 3.69`；049/052/055 帧审图通过。
   - `gallery-fixed-baked`：`edge6` `10.12 → 0.50`，`steady` `0.53`。
   - `gallery-wall-baked`：`edge6` `10.16 → 0.86`，`warm_edge6` `0.70`，`worst6` `0.70`，`steady` `0.36`。
   - 完整 `all` 对照阶段 0 基线，`lab`、`room`、`wide`、`lifecycle` 全部 **PASS（0 漂移）**；同条件配对 `perf` 验证关闭诊断零额外开销，且多实例解耦移除冗余资源持有后整视口显存下降约 **29.5 MiB**。
2. **动态遮挡上限与多实例隔离配对通过**（参考 `aygi_p0` vs 候选 `aygi`）：
   - `behind_wall_rc_leak`：`207.36`（严重穿墙染红）→ `−0.0005`（零泄漏）；交棒前 `before_handoff_rc_red = 217.49`，关闭 RC 墙前 `before_wall_norc_red = 212.99`，无墙远端 `nowall_far_norc_red = 191.89`。
   - 多实例共享同一 `AyionphosGIData`：参考引擎 `multi_a_red = −13.89`、`multi_b_bleed = 217.26`（严重串扰且释放 B 误关 A）；候选引擎 `multi_a_red = 203.25`、`multi_b_bleed = 0.58`、`multi_b_drift = 0.20`、`multi_a_after_b_free_diff = 0.016`，全部 **PASS**。
3. **桌面诊断验证（`--diag`）**：
   - `dynamic` 与 `history` 共 3,734 条 `AY_*` 统计全部满足 `conserved=1`（0 条违规）。
   - `L_MainRoom` `room-wide-hybrid` 实测 `AY_GI_PROFILE` 揭示 `live_relight`（`0.54–1.28 ms`）+ `baked_relight`（`0.32 ms`）为头号 GPU 热点，`AY_RC_STATS_RAYS` 实测 Hybrid RC 中 Baked 覆写 Live 占比为 **27.3%–28.6%**，`AY_DYN_STATS` 准确记录单次提交 `442,376 B`。

## 8. 阶段 2 降低重复工作验收记录（2026-12-22）

按路线图将两项优化分别实现并独立计量（RTX 3080 Ti，Vulkan Forward+，960×540）：

1. **阶段 2A · Hybrid RC 方向分流与未命中回退**：
   - `ayionphos_radiance_cache.glsl` 改为 Baked 优先追踪、写出每探针 64-bit 命中掩码（`hybrid_mask_buf`）并按探针到体积 AABB 距离剔除，Live（`MODE_TRACE_LIVE_HYBRID`）跳过已命中方向并统一更新探针元数据。
   - 对照阶段 1 运行 `history --diag`：**PASS（0 漂移，0 条守恒违规）**。`L_MainRoom` Hybrid RC 中 `hybrid_overwrote_live` 由 `5,167 / 21,312`（首帧 24.24%）与 `579–748 / 2,688`（稳态 21.5%–27.8%）降至 **0（0.00%）**，Live RC 射线量同步减少 ~25%–31%。
2. **阶段 2B · 刚体局部表面缓存 + 12³ 脏砖重放 + `AYDP` 批量区间上传**：
   - `AyionphosGIVolume::inject_dynamic_meshes` 按 `(mesh_id, surface, step_bucket)` 缓存局部保守采样点（纯平移/旋转零三角形提取，静止帧零重投影、零上传；支持 `Mesh.changed` 失效与 `--ay-dyn-full` 回退），按 12×12×12 脏砖维护成员并确定性重放重叠实例，合并连续脏区间上传。
   - 画质对照：`dynamic`（对照阶段 1 全量基线）、`lifecycle`（含负非均匀缩放、重叠顺序无关、部分删除、清空）、`lab`、`room`、`wide` 全部 **PASS**。
   - 性能与带宽实测（配对阶段 1 参考 `aygi_p1` vs 阶段 2 `aygi`）：
     - `lab-inject1-hybrid`：`inject_us50` `452.0 → 72.0 µs`（**6.3×**），`inject_us95` `581.0 → 92.0 µs`（优于第 8.2 节目标 ≤ 200 / 350 µs）；
     - `lab-inject10-hybrid`：`inject_us50` `1,910.5 → 467.0 µs`（**4.1×**），`frame_ms50` `2.521 → 1.911 ms`；
     - `lab-inject50-hybrid`：`inject_us50` `8,784.5 → 2,201.0 µs`（**4.0×**），`frame_ms50` `9.584 → 2.806 ms`（**3.4×**）；
     - `AY_DYN_STATS` 增量更新上传量由 `442,376 B` 降至 **`17,160 B`（−96.1%）**，静止/重复提交为 **0 B**。

## 9. 加强检测后的复查

本节“工作区”指修改前的 V5 快照。后续候选与缓存开销见[阶段 0–3 复测](ayionphos_gi_phase3.md)。

RTX 3080 Ti，Vulkan，960×540。使用阶段 1、阶段 2 的留存引擎和本次带诊断计数的工作区构建，分别执行 room。以下为独立采集结果，未授予基线资格。局部面积按八连通统计，ppm 分母是各次有效检测区域。旧验收记录中的 PASS 不包含本节新增的检查。

| Hybrid 指标 | [阶段 1](../../bin/gi-guard/room-p1/room/index.html) | [阶段 2](../../bin/gi-guard/p2-retry/room/index.html) | [工作区](../../bin/gi-guard/full/room/index.html) |
|---|---:|---:|---:|
| 静止最坏帧 ppm | 0 | 261 | 1767 |
| 静止最大连通面积 px | 0 | 36 | 244 |
| 静止 16 帧周期重复面积 px | 0 | 25 | 225 |
| 关闭光泽后静止最坏帧 ppm | 0 | 0 | 0 |
| 关闭 RC 后静止最坏帧 ppm | 354 | 347 | 2466 |
| 转向最坏帧 ppm | 267 | 2023 | 3229 |
| 横移最坏帧 ppm | 1130 | 2146 | 2826 |
| 慢转最坏帧 ppm | 86 | 1889 | 2565 |
| 急停反向最坏帧 ppm | 698 | 2004 | 3757 |

[工作区静止亮斑前后帧](../../bin/gi-guard/full/room/still-hybrid.burst.png)的中心在 (572,206)，帧号 77 从 0 起计。三次关闭光泽后都未触发此项，关闭 RC 仍存在。建议分别检查光泽射线、历史复用及上游输入。单项开关会改变多条路径，暂不能定位到某一行代码。

- [阶段 2 动态隔墙](../../bin/gi-guard/dyn-p2/dynamic/index.html)的 RC 交接后墙前红增益 0.85，无墙远端 0.13，分别低于 2.0 和 0.4。[工作区](../../bin/gi-guard/dyn/dynamic/index.html)同两处恢复响应，但墙后红增益 4.92 超过 0.8。两类故障都需要保留。
- [工作区起点诊断](../../bin/gi-guard/check/stress/report.json)抽样 54 次，4249 个有 Baked 命中的延迟推出样本中 129 个发生偏移，最大 112500 微米。计数包含跨帧重复样本。[959×539 复核](../../bin/gi-guard/diag/stress/report.json)也有 129 个偏移。镜面和无光泽组恢复差、运动停稳漂移另行报警，需区分历史残留、场景本底漂移和采样波动。
- [双参考流程验证](../../bin/gi-guard/lc3/index.html)用阶段 2 与阶段 1 的 lifecycle 采集作技术对照，工作区对两边各报出 45 项差异。条目包含同一事件在多帧的重复，不代表 45 种独立缺陷。报告位于本机 bin 目录。
