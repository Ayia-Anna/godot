> 历史资料，仅反映记录时的设计或测试条件。当前实现与验收状态见[技术评审](../ayionphos_gi_review.md)。

# AyionphosGI 早期评审与外部源码对照

## 1. 总路线图

**阶段 3 已有候选构建，尚未完成双基线验收。** [阶段 0–3 同机复测](ayionphos_gi_phase3.md)记录了探针起点、表面取光、历史权重与动态遮挡的隔离实验。阶段 2 在原七组测试通过后，新加的局部周期检测复现了静止闪点，交接点两侧的发光对照也暴露了漏测。下表的历史结果仅对当时的验收范围有效。

所有画质与性能测试只在 [GI Lab](../../tests/ayionphos_gi/lab/project.godot) 内运行。[测试手册](../ayionphos_gi_testing.md)列出八组用例及当前的验收条件。

| 阶段 | 首轮修复与画质保护 | 动态体素注入 | 性能优化 | 进入下一阶段的条件 |
|---|---|---|---|---|
| 0 · 已完成首轮采集 | 固定主房间、展厅、六球室的机位和故障样本 | 全量 CPU 注入，验证烘焙读写及 12 个连续状态 | 21 种负载，记录 GPU、CPU、显存和注入开销 | 保留三条报警，首轮结果仅作修复前对照 |
| 1 · 已完成修复与定位 | **已完成**：修复 Live 镜面变黑与 Semi-Baked 跨场景启动漂移，`history` 三条报警全部关闭并审图通过，见 1.1 | **已完成**：收紧 `SEMI_BAKED` RC 交棒与超步动态距离上限，改为每 `AyionphosGIVolume` 独立持有 `volume_rid`；新增 GI Lab `dynamic` 套件完成交棒前后、墙前后、无墙及多实例配对验收 | **已完成**：开放桌面按需 `--ay-gi-profile`（全链路含重照/RC 子阶段 GPU 毫秒）与 `--ay-ray-stats`（3,734 行全守恒 `conserved=1`，含动态命中、RC 探针年龄、Hybrid 覆盖占比与上传字节数），关闭诊断零开销 | 三条报警全部关闭，新增 `dynamic` 套件通过，关闭诊断复现配对耗时基线 |
| 2 · 已完成降低重复工作 | **已完成**：保留静止、横移、转回首帧和开关灯对照，全部 7 组 GI Lab 套件通过（0 回退） | **已完成**：按 `(mesh_id, surface, step_bucket)` 缓存保守局部表面样本（纯变换零三角形提取、静止 0 字节上传），按 12³ 脏砖确定性重放重叠实例并合并 `AYDP` 批量区间上传（保留 `--ay-dyn-full` 全量对照）；`lab-inject1/10/50` 加速 **6.3× / 4.1× / 4.0×**（单盒 P50 `72 µs`、P95 `92 µs`），增量上传字节降幅 **96.1%** | **已完成**：Hybrid RC 改为 Baked 优先追踪 + 每探针 64-bit 命中掩码 + 探针 AABB 距离剔除，Live 仅补追未命中方向；Baked 覆写 Live 比例由 **21.5%–28.6% 降至 0.00%**，稳态 Live RC 追踪量下降 ~25%–31%，后续发现探针起点不一致，阶段 3 将定位移至分流前 | 动态缓存与全量路径对照通过，RC 方向分流与动态优化两项收益分别计量 |
| 3 · 候选待复核 | 共用探针起点，检查静止、运动、移除残留与跨墙泄漏 | 动态候选沿实际射线做静态遮挡检查。暂停动态辐射写入粗方向 RC，保留直接查询与动态遮挡 | 保留未命中索引压缩、分相重照、按需分配与刚体缓存 | 移除后旧位置清空，重叠物保留，开关灯和移动物体无新增冻结、闪斑或拖影 |
| 4 · 扩展质量档 | 比较镜面细节、暗部和缺探针区域，补 WebGPU 真机测试 | 按负载决定是否引入 GPU 投影及 Live 动态层 | RC 覆盖稳定后再验证 Lite，单独测资源占用与切档卡顿 | 目标设备有可重复收益，低覆盖时能回退，原质量档保持可用 |

### 1.1 首轮三条报警怎么关闭（阶段 1 已全部关闭）

| 顺序与用例 | 根因与修复 | 阶段 1 验收证据 |
|---|---|---|
| 1 · `gallery-mirror-live` | `ayionphos_gi.cpp` 原 `reset_world_cache \|= !has_baked_world && reset_history;` 在 Live 纯原地大角度旋转时误清空世界 RC，随后 `world_live.update_direct_light` 写入零间接反弹。移除该行后原地旋转保留 360° camera-cage 探针 | `panel_black` 由 `1.000` 降至 `0.289`（≤ 0.60），`panel_drop` 由 `+11.90` 降至 `−6.53`，`first` 由 `24.97` 降至 `12.26`，`settle64 = 3.69`（≤ 8）。000/049/052/055 审图确认首帧红板、白柱、顶梁清晰且无黑位抬升 |
| 2 · `gallery-fixed-baked` | 从 `L_MainRoom` 切入 `gallery` 共用同一视口且相机位移 2.33 m ≤ 5 m，`RenderBuffersAyionphosGI` 未跟踪场景/体积/模式切换，导致主房间高亮 RC 探针与 `bounce_history_buf` 跨场景泄漏。增加 `environment`、`volume_rid`/`data_generation`、`mode`、RC 与 `live_world` 变更检测并在体积重启用时清零 `bounce_history_buf` | 保留原采样时刻：`edge6` 由 `10.12` 降至 `0.50`（≤ 6），`steady = 0.53`（≤ 4），`warm_edge6 = 0.48`，`worst6 = 0.67`，000/001 帧视觉一致 |
| 3 · `gallery-wall-baked` | 与第 2 项同源（前置 `room-fast-baked` 跨场景泄漏到 `gallery`）；第 2 项修复后无需改动 RC 跨层接管 | `edge6` 由 `10.16` 降至 `0.86`（≤ 6），`warm_edge6 = 0.70`（≤ 6），`worst6 = 0.70`（≤ 9），`steady = 0.36`（≤ 4）；与 Live（`edge6 = 0.52`）和关闭 RC（`edge6 = 0.40`）一致 |

阶段 1 桌面诊断首测（`L_MainRoom` `room-wide-hybrid` 960×540，RTX 3080 Ti）为阶段 2 提供了直接数据依据：
- **GPU 分段热点**：GI 总 GPU 耗时约 `1.71–2.44 ms`，其中 `live_relight`（`0.54–1.28 ms`）与 `baked_relight`（`0.32 ms`）合计占 **50%–65%**，远高于追踪阶段（`baked_trace ≈ 0.12 ms`、`live_trace ≈ 0.10 ms`、`glossy_baked ≈ 0.05 ms`、`glossy_live ≈ 0.10 ms`）。
- **Hybrid RC 重复追踪占比**：`AY_RC_STATS_RAYS` 实测 `live_written = 2688`、`baked_tested = 2688`、`hybrid_overwrote_live = 748`，**Baked 覆写 Live 占比约 27.3%–28.6%**（即约 72% 的 Baked RC 追踪未命中），阶段 2 P1 应优先先裁掉无效 Baked RC 尝试，再评估是否调整两场追踪顺序。
- **全守恒验证**：开启 `--ay-ray-stats` 在 `dynamic` 与 15 项 `history` 共 3,734 行日志中 `conserved=0` 为 **0**，且动态上传精确记录 `442,376 B`。

以上是 [现有检测脚本](../../tests/ayionphos_gi/lab/checks.py) 的报警线。过线后仍要看关键帧，并与修复前的稳态表现比较。第 2、3 项的初始采样都叫 `edge6`，其中固定组没有位移。

### 1.2 并行顺序与合并条件

- **可以并行**。首轮修复期间可补诊断和动态层测试。刚体缓存可在动态正确性对照齐备后独立开发。RC 分流要等背墙漂移定位后再改，避免同时改变历史和命中来源。
- **分开验收**。每次只改一条路径。先跑对应组，再用同版本测试脚本对参考引擎和候选引擎跑完整 `all`。修复期间只允许尚未处理的已知报警继续存在，记录其数值，新增报警或原问题恶化就回退本项。三条报警关闭并审图后再更新基线。
- **性能目标**。首轮 960×540 的 Hybrid 比隐藏体积慢 0.441 ms，1、10、50 个代理的注入中位数为 0.431、1.930、8.771 ms。第 8.2 节另列单盒纯平移和 1080p 配对优化目标，需按对应负载重新测量。各项实验与回退方式见第 6.3、7、8.3 节。

外部参考锁定 `dynamic_gi_6` 的 `3790227883` 和 UE 5.9。下文区分本工程已有机制、外部源码和待验证方案。

## 2. 分支核验和本地源码

上次找到的 [reduz #86267](https://github.com/godotengine/godot/pull/86267) 是技术来源之一。目标是 [maidopi-usagi 的 PR #122999](https://github.com/godotengine/godot/pull/122999)，它还引用了 [OrangeeZ #119869](https://github.com/godotengine/godot/pull/119869)。查阅时 #122999 仍为开放草案。作者在[讨论中明确了 PR 版本](https://github.com/godotengine/godot/pull/122999#issuecomment-7483443896)。

| 分支 | 头提交、日期（UTC+8） | 实际内容和用途 |
|---|---|---|
| [dynamic_gi_2](https://github.com/maidopi-usagi/godot/tree/4a8f64a6dd659a5c1093e551c4354c027363bcc4) | `4a8f64a6dd` · 11-24 | PR head，已有物体空间刚体表面缓存，适合查最初设计 |
| [dynamic_gi_5](https://github.com/maidopi-usagi/godot/tree/aef9249633d1231b5de86f7432dbbf1800f09b37) | `aef9249633` · 12-08 | 接收面分类稳定化，正好是 6 的父提交，可对照反射变化 |
| [dynamic_gi_6](https://github.com/maidopi-usagi/godot/tree/3790227883b1bc44947dd79bffbd0e2fd573dddc) | `3790227883` · 12-10 | 本次阅读主线，最后一次集中修改 GGX |
| `origin/dynamic_gi_hw`（本地远端分支） | `0de3e28ab6` · 09-15 | 早期（9 月）独立硬件光追分叉（相对 6 为 34 领先 / 1933 落后）：含 Vulkan `VK_KHR_ray_query`、Bindless GPU 场景材质、蒙皮网格 GI、持久化 HWRT 辐照度缓存，以及末次提交“不重置时域历史的平滑光照变化” |
| `origin/dynamic_gi_3` / `dynamic_gi_2_backup_20261126` | `db26dc9365` / `618b46b8a8` · 09-05 | 重基到 11 月主线前的早期屏端探针迭代快照，仅作历史对照 |
| [dynamic_lights_fix](https://github.com/maidopi-usagi/godot/commit/f61462cdc156c8092ca5ca5ca34febce4f43e5d6) | `f61462cdc1` · 12-18 | 末次提交仅在 `instance_set_scenario` 添加两行，把可见、动态烘焙模式的非方向灯加入列表。文件树没有 HDDAGI 文件 |

[2 → 6 的比较](https://github.com/maidopi-usagi/godot/compare/dynamic_gi_2...dynamic_gi_6) 经本地 Git 核验为 0 落后、5 领先，29 文件、+2114/−1100。依次为 Vulkan 共享切片格式检查、射线排序和原生分辨率漫反射重建、探针优化及预设、接收面分类稳定化、GGX 改进。[6 → lights_fix](https://github.com/maidopi-usagi/godot/compare/dynamic_gi_6...dynamic_lights_fix) 的 GitHub 比较结果是分叉，后者缺少前者 16 个提交。日期更晚并不意味着继承关系。若需参考硬件光追材质或“曝光/灯光变化不粗暴清零时域历史”的思路，可单独用 `git show` 查阅 `origin/dynamic_gi_hw`，不要把两套不同基线的代码混为一谈。

**可用性边界。** 本机已下载完整文件树和有限深度 Git 历史。源树自报 4.8 beta。使用 MSVC、Windows SDK 10.0.22621、SCons，关闭 AccessKit、D3D12、ANGLE，成功生成 `gi.cpp`、`gi_hddagi_screen_probes.cpp`、`hddagi_rigid_cache.cpp`、`hddagi_screen_probe_svgf.cpp` 四个目标文件。[构建日志](file:///E:/Github/maidopi-gi-review/build.log)。两个候选头提交的 GitHub check-runs 查询均为 0。没有完成该 fork 整机链接、GPU 着色器运行或场景验收，不能据此称它为稳定版。它也没有本项目的 Ayionphos 专用资源类型，跨引擎比画质应使用项目副本或中性测试场景。

- 本机 Git 工作树 [E:/Github/maidopi-godot](file:///E:/Github/maidopi-godot)，当前分支 `dynamic_gi_6`。另存了 2、6 和 lights_fix 的 [固定 SHA 源码快照](file:///E:/Github/maidopi-gi-review)。
- 对照 UE 源码在 [Renderer/Private/Lumen](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Source/Runtime/Renderer/Private/Lumen) 和 [Shaders/Private/Lumen](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Shaders/Private/Lumen)。本机 `Build.version` 为 5.9.0，Changelist 为 0。以下 UE 行号按这份源码记录。
- 本项目为 `d1c53b207` 加工作树中的动态层和时域修改，测试使用 `bin/godot.windows.editor.x86_64.aygi.console.exe`。以下项目行号指本次工作树。

复查版本时可执行

```powershell
git -C E:/Github/maidopi-godot rev-list --left-right --count origin/dynamic_gi_2...HEAD
git -C E:/Github/maidopi-godot log --oneline origin/dynamic_gi_2..HEAD
git -C E:/Github/maidopi-godot show origin/dynamic_lights_fix -- servers/rendering/renderer_scene_cull.cpp
```

## 3. 当前工程的证据

### 3.1 整帧基准

场景为 `SteampunkWebsite/Arts/Scenes/L_MainRoom/L_MainRoom.tscn`，RTX 3080 Ti，Vulkan 1.4.341，1920×1080，固定相机，关垂直同步，隐藏粒子。每组预热 100 帧，采样 120 帧，轮换三轮。计时来自 `viewport_get_measured_render_time_gpu`，计时阶段不读回截图。每项为 360 帧数据的中位数或 P95。两个表是独立批次，差值只在表内计算。

| 第一批，修订版 | GPU 中位数 ms | P95 ms | 阅读方式 |
|---|---:|---:|---|
| 关闭 AyionphosGI | 3.849 | 4.726 | 最终亮度也变了，只作整帧参照 |
| Live | 6.720 | 7.780 | 实时世界场 |
| Semi-Baked | 7.159 | 8.083 | 仍然有重照、RC、屏幕前端与反射 |
| Hybrid 隐藏体积 | 6.644 | 7.617 | 同模式对照 |
| Hybrid 启用体积 | 7.047 | 7.987 | 比隐藏体积约多 0.40 ms |

[第一批数据](../../bin/aygi-results/perf1080/report.json) · [原版对照](../../bin/aygi-results/original1080/report.json)。原版同一差值约 +0.42 ms。这里没有证据表明烘焙体积节省了总 GPU 时间，它仍可能提供更稳定的室内可见性与细节。不同模式的亮度和遗漏范围都不同。

### 3.2 本次新增的开关与注入对照

| 第二批，Hybrid | GPU 中位数 ms | P95 ms | 相对本批基线 ms |
|---|---:|---:|---:|
| 正常、动态层空 | 6.866 | 7.735 | 0 |
| 关闭光泽追踪 | 6.464 | 7.473 | −0.402 |
| 关闭 RC | 6.005 | 6.874 | −0.861 |
| 短程 GI 强度设零 | 6.882 | 7.931 | +0.016 |
| 静止遮挡盒，只注入一次 | 6.761 | 7.884 | −0.105 |
| 移动遮挡盒，每帧注入 | 7.027 | 7.872 | +0.161 |
| 隐藏体积 | 6.326 | 7.354 | −0.540 |

移动盒为 1 × 0.85 × 0.35 m 的纯黑无自发光 BoxMesh（区别于第 8.1 节动态视觉测试中 `emission_energy_multiplier = 64` 的红盒），排除在相机可见层之外，禁投影，X 轴按 `0.48 sin(0.05 i)` 平移；脚本同时置 `cam.attributes = null` 关闭自动曝光。只计 `inject_dynamic_meshes` 调用，CPU 中位数 **690 µs**，P95 **769.2 µs**。包含构网格、打包与提交，不能当作 GPU 时间，也不能简单与 GPU 差值相加。静止盒的微小负差不能证明注入加速，遮挡会改变射线终点，且不同轮次存在噪声。

**解释限制。** 关闭 RC 会改变回退距离、间接反弹与亮度。−0.861 ms 是一次配置差值，不能直接列入优化收益。短程 GI 强度归零仍会保留 AO 等工作。各项有交互，不可相加。3 轮适合排序，发布决策需增加独立轮次、记录温度与频率、固定后台负载，再对比移动镜头及 P95。

本机复现材料为 [GDScript](file:///E:/Github/maidopi-gi-review/ablation.gd)、[逐帧数据](file:///E:/Github/maidopi-gi-review/ablation.log)、[统计脚本](file:///E:/Github/maidopi-gi-review/stats.py)。脚本是基于仓库 [capture.gd](../../tests/ayionphos_gi/lab/capture.gd) 的独立副本。运行时从引擎根目录开始。

```powershell
$d = 'E:/Github/maidopi-gi-review'
$modes = 'bench_hybrid','bench_glossoff','bench_rcoff','bench_nearoff','bench_box','bench_move','bench_novolume'
$orders = foreach ($i in 0,3,5) { foreach ($j in 0..6) { $modes[($i+$j)%7] } }
& ./bin/godot.windows.editor.x86_64.aygi.console.exe --path ../GodotProjects/SteampunkWebsite --resolution 1920x1080 --rendering-driver vulkan --disable-vsync --fixed-fps 60 --script "$d/ablation.gd" -- $d @orders *> "$d/repeat.log"
```

统计脚本默认读取当前目录的 `ablation.log`。复测时在新目录中将本次数据命名为 `ablation.log`，从该目录运行 `python "$d/stats.py"`，保留原始样本。

## 4. maidopi-usagi 的实现，哪些值得移植

以下位置均锁定 `3790227883`（另对 `origin/dynamic_gi_hw` 的相关机制单独注明）。先明确底层架构差异：maidopi 的 HDDAGI **不是** SDFGI 的小修小补，而是**分层位掩码占据体素（HDDA）+ 8³ 稀疏表面页 + 26 方向表面法线位掩码 + 6 向反照率 + 各向异性发光 + 区域级 128-bit 灯光裁剪（`hddagi_light_cull.glsl`，含 Area Light）+ 世界探针命中缓存与 EMA 历史**，前端再叠加带引导/多候选重要采样的定向屏幕探针、短程 AO、GGX 镜面与依赖 `velocity_buffer` 的 SVGF 降噪。

最有价值的部分是它把“表面变了”“实例移动了”“世界区域要重算”分成不同事件。可以保留 Ayionphos 的静态稀疏砖与烘焙格式，只吸收这些机制，同时避开其源码中已暴露的局限。

### 4.1 刚体从场景到 GPU 的完整路径

| 步骤 | 源码事实 | 对本项目的启示与已知局限 |
|---|---|---|
| 登记 | [visual_instance_3d.cpp 508–515](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/scene/3d/visual_instance_3d.cpp#L508-L515) 设置独立 RIGID 标记。[renderer_scene_cull.cpp 1788–1796](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_scene_cull.cpp#L1788-L1796) 按场景跟踪 mesh、AABB、版本与图层，移除时注销 | 保持显式选择，避免把所有动态角色纳入刚体缓存。按 GI 可见层和体积相交筛选，不能按当前视锥删掉屏外光源 |
| 失效 | [hddagi_rigid_cache.cpp 113–162](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/hddagi_rigid_cache.cpp#L113-L162) 跟踪 transform、surface revision、全局材质 epoch，必要时检查有效材质版本 | 平移旋转仅更新投影。几何、材质覆盖、发光变化分别失效。对象刚停止运动也需要结算。**注意局限**：其 `surfaces` 以 `RenderGeometryInstance *` 为键（136 行），**不按 Mesh/材质共享缓存**，N 个相同刚体会捕获 N 份独立缓冲 |
| 捕获 | [同文件 194–275](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/hddagi_rigid_cache.cpp#L194-L275) 借用渲染器在对象参考系捕获 albedo、法线、各向异性发光。采样间距取 `cascades[0]` 半格和最长轴除以 92 的较大值（`gi.cpp:774` 始终传入最细级联尺度），另留 5 格边界并对齐偶数 | 给长薄百叶窗按厚度设最小覆盖，对巨型物体限制缓存分辨率。动态层首版先缓存代理即可，但应按 `(mesh RID, 有效材质版本, 采样间距)` 共享对象缓存 |
| 压缩 | [hddagi_rigid_cache.glsl 43–74](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/shaders/environment/hddagi_rigid_cache.glsl#L43-L74) 材质按 2³ 共享，非空样本追加 8-bit/轴坐标与朝向，每 64 项增加一个间接调度组 | 把绘制时的致密临时纹理与每帧投影的有效样本分开。其缓冲按容量预分配，不能把非空数当作实际显存 |
| 局部更新 | [gi.cpp 1658–1778](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/gi.cpp#L1658-L1778) 收集旧、新和删除范围，外扩一格、对齐到 8³ 区域，按额外体积合并，最多 4 区。细级联优先，粗级联可挂起轮转 | 两个相距很远的物体不要合成一块巨大脏包围盒。瞬移时旧、新位置单独入队 |
| 静态恢复 | [rigid_cache.cpp 316–401](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/hddagi_rigid_cache.cpp#L316-L401) 维护 4 个静态补丁，按最近使用时间替换。没有运动或补丁体积超过级联网格的 1/8 时走常规区域路径。投影尺度超过 `PROJECT_MAX_SCALE (2.0)` 回退几何体素化 | 本项目已有不可变烘焙场，无须复制这层静态补丁。**注意局限**：maidopi 仅把 `moving == true` 的刚体放进动态列表（350、409 行），停下来的刚体会改变静态集合。是否重建补丁取决于覆盖列表、版本及缓存命中情况。无运动或区域过大时还可能直接进入常规路径。建议用反复启停的轨迹统计实际重建次数，本项目可让可移动刚体停下后仍保留在动态层 |
| 投影 | [rigid_cache.glsl 136–237](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/shaders/environment/hddagi_rigid_cache.glsl#L136-L237) 旋转法线与发光方向，重选材质朝向，当投影尺度 `1 < scale <= 2` 时按 `subsamples` 展开至多 `2³` 子采样，裁剪到目标区域 | 不能把门板两侧当成同一发光面。**注意局限**：除 `dst_normals`（`imageAtomicOr`）和发光（`imageAtomicMax`）需为 WebGPU 改走 SSBO 原子外，其 `dst_albedo`（230 行）是**非原子直接 `imageStore`**，多实例或多面落入同一 `2³` 材质块存在写入竞态 |

### 4.2 空间、照明与调度

- [gi.cpp 623–706](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/gi.cpp#L623-L706) 以实例边界估计需要的页，0 表示缺页，空闲页回收，容量按二次幂增长，合并连续新页清零。一个 8³ 表面页每格两个 uint，共 4096 B，未含其他资源。收益取决于有效区域和容量高水位。对只有 48³ 的动态层，先做非空砖索引比直接引入完整页池更好验证。
- [gi.cpp 731–782](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/gi.cpp#L731-L782) 在刚体区域重复更新时复用灯光处理列表前缀，区分稳定和运动。应借鉴的是保留未受影响部分，避免门动一次就重排全体积。
- [hddagi_direct_light.glsl 280–365](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/shaders/environment/hddagi_direct_light.glsl#L280-L365) 在体素直接光中按区域 128-bit 灯光裁剪掩码（`hddagi_light_cull.glsl`，含 Area Light）筛选光源，并用 HDDA 检查光源可见性。当前 Ayionphos 的动态盒只挡部分间接射线，也未接入区域灯光裁剪，因此还无法完整表达百叶窗关闭后室内反弹光的变化，也缺少多灯场景的体素重照加速。
- **刚体变化与下游缓存的联动**：[gi.cpp 1893–1905](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/gi.cpp#L1893-L1905) 将当前与上一更新周期（见同文件 1637 行附近的轮转，周期可能跨帧）的 `rigid_change_bounds` 合并写入 `cascades_ubo`，供世界探针感知刚体变动区域；[gi_hddagi_screen_probes.cpp 546–551](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/gi_hddagi_screen_probes.cpp#L546-L551) 与 [hddagi_screen_probe_trace_inc.glsl 453–469](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/shaders/environment/hddagi_screen_probe_trace_inc.glsl#L453-L469) 将刚体总包围球传给镜面追踪，结合深度缓冲测试跳过保守体素化导致的近距自相交。

### 4.3 屏幕探针与镜面反射

[gi_hddagi_screen_probes.cpp 173–220](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/gi_hddagi_screen_probes.cpp#L173-L220) 区分均匀、引导（`DIRECTIONAL_GUIDE`）、多候选（`DIRECTIONAL_IMPORTANCE_MULTISAMPLE`）采样，由世界探针镜面辐射度引导方向，资源不满足时退回均匀；并结合提交 `7caec67220` 按 tile（`2` 或 `4`）做射线重排序以提高追踪相干性、在原生分辨率重建漫反射，另包含短程 AO（`5e029662cb`）与接收面分类稳定化（`aef9249633`）。面的重投影和方向历史分开。注意 `dynamic_gi_6` 将曝光归一化参数直接纳入 `transport_configuration` 哈希（211–216 行），曝光变化会直接重置历史；而 Ayionphos 已支持 `prev_exposure_to_current` 归一化，移植时应保留归一化并参考 `origin/dynamic_gi_hw` 末次提交的“无重置平滑光照过渡”思路。

| 预设 | 漫反射 resolve 每轴步幅 | 镜面策略 |
|---|---:|---|
| Performance | 4 | 半尺寸，局部补射上限为 16×16 内 32 个像素，关闭发光物引导图 |
| Balanced | 2 | 半尺寸，局部补射上限为 16×16 内 64 个像素，启用 `RB_TEX_HDDAGI_SPECULAR_EMITTERS` 发光物 tile 追踪 |
| High | 1 | 全尺寸目标，棋盘采样，启用发光物 tile 追踪，不能按全像素每帧发射估算 |

这些是 [416–478 行](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/gi_hddagi_screen_probes.cpp#L416-L478) 的尺寸及队列容量，不能直接推导 FPS。Performance 的方向交错还要求单候选、SVGF 可用、有效历史且序列和历史上限达到 4。[调度 899–938](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/environment/gi_hddagi_screen_probes.cpp#L899-L938) 和[方向累积 1564–1597](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/shaders/environment/hddagi_screen_probe.glsl#L1564-L1597)显示，交错路径仅写四分之一方向，并做能量补偿。切镜、首次显示及几何变化区必须优先补齐历史。

最适合处理 L_MainRoom 地板与椅腿交界的两处实现如下，同时必须注意 **Velocity 管线前提**：

1. [半分辨率重建与补射](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/shaders/environment/hddagi_screen_probe_specular_inc.glsl#L592-L720) 同时评估平面距离、法线和粗糙度。完全没有支持样本的像素优先，弱支持次之。局部位掩码排名后才追加到队列。优先验证椅腿和桌脚缺样，避免整块粗糙木板持续补射。
2. [镜面 SVGF](https://github.com/maidopi-usagi/godot/blob/3790227883b1bc44947dd79bffbd0e2fd573dddc/servers/rendering/renderer_rd/shaders/environment/hddagi_screen_probe_svgf_specular_inc.glsl#L665-L765) 用历史长度、矩估计和变异系数判断空间滤波需求，并结合 Balanced/High 档的 `specular_emitters` 缓解小发光物反射闪烁。**关键差异**：maidopi 的漫反射与镜面 SVGF 均强依赖逐像素 `velocity_buffer`（`gi_hddagi_screen_probes.cpp:456` 要求 `all_views_have_velocity`，且 `hddagi_screen_probe_svgf_specular_inc.glsl:688` 直接按 `motion_pixels` 调节滤波响应），而 **AyionphosGI 运行在 Forward+ `_pre_opaque_render` 阶段，Opaque Pass 尚未写出本帧速度缓冲**。若要在 Ayionphos 中直接移植 SVGF 运动响应，需先评估是否仅靠矩阵静态重投影 + `is_dynamic` 标记，还是在 Depth Prepass 提前产出动态物体速度。

[作者早期性能表](https://github.com/godotengine/godot/pull/122999#issuecomment-7192119033) 和[后续 WIP 参数](https://github.com/godotengine/godot/pull/122999#issuecomment-7482076134) 的场景、版本与采样项不同。本文没有把这些数字用作本项目的目标收益。

## 5. UE 5.9 的 Lumen 与 Lumen Lite

### 5.1 路径是如何切换的

[官方性能指南](https://dev.epicgames.com/documentation/unreal-engine/lumen-performance-guide-for-unreal-engine?lang=en-US) 将 Lite 放在 Medium 质量档。源码入口是 [BaseScalability.ini](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Config/BaseScalability.ini) 356–497、548–582 行（另 498–546、583–594 行为 Cinematic 档）。配置分别控制 GI 和 Reflection，可以独立组合。以下为本机基础配置，平台和项目仍可覆盖。

| 参数 | Medium / Lite (`@1`) | High (`@2`) | Epic (`@3`) |
|---|---|---|---|
| `r.Lumen.FinalGatherMethod` | 0，Irradiance Field | 1，Screen Probe | 1，Screen Probe |
| Surface Cache 图集 / 密度 / 裁剪球 | 2048 / 50 / `ClipSphereRadius=2500` | 3584 / 100 / 关（0） | 4096 / 100 / 关（0） |
| 每 tile 最大灯数 | 4 | 4 | 8 |
| DirectLighting / Radiosity UpdateFactor | 128 / 128（Radiosity 间距 4、3²） | 64 / 128（间距 8、3²） | 32 / 64（间距 4、4²） |
| 独立 Mesh SDF 细节追踪 / HitLighting | 关 / 关 | 关 / 关 | 开 / 开 |
| 骨骼网格卡片 & 动态光追更新上限 | 骨骼卡片关 / 1000 prim/帧 | 开 / 不限（−1） | 开 / 不限（−1） |
| 屏幕探针降采样 / RC 探针分辨率 / 预算 | 走独立辐照度场，见 5.3 | 32 / 16 / 100 | 16 / 32 / 150 |
| 短程 AO 降采样 / 切片 / BentNormal | **1 / 1 / 0**（无时域滤波故不降采样） | 2 / 2 / 0 | 1 / 2 / 1 |
| 透明体积共享不透明 RC | 开（`ShareRadianceCacheWithOpaque=1`） | 关（独立 70 预算） | 关（独立 100 预算） |
| 同档反射 | Lumen 反射关闭，SSR 质量 2（半尺寸） | Lumen 半尺寸 | Lumen 全尺寸 |

[Lumen.cpp](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Source/Runtime/Renderer/Private/Lumen/Lumen.cpp) 56–62、189–208 行表明 `r.Lumen.FinalGatherMethod` 的帮助文本仅列出 `0`（Irradiance Field）和 `1`（Screen Probe）两档；当它不为 `0` 时，若判定函数 `Lumen::UseReSTIRGather(...)`（[LumenReSTIRGather.cpp](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Source/Runtime/Renderer/Private/Lumen/LumenReSTIRGather.cpp)，274–294 行）返回真则走 ReSTIR Gather。该函数读取同一个 CVar 的值 `2`，并受编译期 RHI_RAYTRACING、运行时光追、硬件光追、PC D3D SM6 与 Lumen GI 平台支持等条件限制。条件不满足时回退 Screen Probe Gather。[LumenScreenProbeGather.cpp](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Source/Runtime/Renderer/Private/Lumen/LumenScreenProbeGather.cpp) 2123 起分流。Lite 的关键成本变化来自最终收集方法切换，仍需世界几何、缓存与遮挡；且因为 Irradiance Field Gather **没有独立时域滤波器**，Medium 预设采用 `CardClipSphereCulling.Radius=2500` 稳定卡片分辨率，并将短程 AO 设为全分辨率（`DownsampleFactor=1, BentNormal=0, FoliageOcclusionStrength=1`）。这些是该档的配套选择，移植时应分别验证画质和成本。

### 5.2 标准路径与动态几何值得借用的设计

| 本机源码相对 Renderer/Private | 机制 | Ayionphos 对应改动 |
|---|---|---|
| `Lumen/LumenSceneRendering.cpp:366–460, 1311–1435` | 对卡片捕获、页映射、失效重捕（`PagesToRecaptureHeap`）和周期刷新设帧预算 | 将动态表面捕获与每帧投影分开，超预算时继续使用有效旧表面 |
| `Lumen/LumenSceneLighting.cpp:95–125` | 由图集尺寸和更新因子推导 tile 容量，轴向尺度约按更新因子平方根的倒数调整 | 给直接光与多次反弹分别限额。UpdateFactor 128 不能理解为固定每 128 帧整体重刷 |
| `Lumen/LumenScreenProbeTracing.cpp:895–931` | 压缩后间接调度，依据实际追踪后端和缓存配置选择变体 | 避免 Hybrid 二次扫描完整射线域，同时控制变体与绑定数 |
| `Lumen/LumenRadianceCache.cpp:2080–2265` | 优先级直方图、选取预算截止桶，再发射探针 | 用优先级和老化替代只看入队先后，保护刚体移走后的露出区域 |
| `Lumen/LumenReflections.cpp:519–675` | 反射 tile 列表、邻域和无效追踪数据清理 | 光泽 tile 稀疏时跳过空白区，同时防止上一帧旧值被读取 |
| `GlobalDistanceField.cpp` & `Lumen/LumenScene.cpp:965, 1504–1524` | **SWRT 动态物体双层架构**：Global SDF 将 MostlyStatic 静态缓存与 Movable 可动物体拆开合成，刚体移动只重合成脏页；物体空间 Mesh Cards 持久化，仅材质/变形变动时调用 `LumenInvalidateSurfaceCacheForPrimitive` 失效重捕 | 直接印证 Ayionphos“不可变烘焙场 + 独立动态脏砖层 + 刚体对象空间缓存”的分层路线 |
| `Lumen/LumenRadiosity.cpp:22–105` | 在 Surface Cache 上独立维护持久化的多反弹 Radiosity 探针（按 `ProbeSpacing` / `HemisphereProbeResolution` 分帧更新），不完全依赖视角相关 RC | 对照 Ayionphos `ayionphos_baked_direct_light.glsl:97, 375–405` 已有的 `bounce_history_buf`，需为动态遮挡变化补齐表面反弹历史的局部衰减/失效 |

另见 [LumenReflectionDenoiserTemporal.usf 380–548](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Shaders/Private/Lumen/LumenReflectionDenoiserTemporal.usf)。该路径基于 `EncodedVelocity` 比较表面和反射命中两种历史，在 YCoCg 邻域中裁剪并传播二阶矩（`SpecularSecondMoment`），同时对降采样后非本帧追踪的重建像素（`bReconstructedSample`，465–547 行）将邻域半径放大 2 倍并压低新帧混合权重（`1 / (NumFramesAccumulated + 4)`）。**注意不要误读 421–463 行**：基于上一帧法线、粗糙度与反射瓣宽的 `LOBE_CONFIDENCE` 块在 UE 5.9 中被 `#define LOBE_CONFIDENCE 0` **编译期关闭**（官方留有 `#lumen_todo` 注释说明尚难在不增噪的前提下检测瓣失配）。Ayionphos 已有双历史和邻域裁剪，下一步优先补充非本帧重建像素差异化权重、表面身份验证和低置信区域的局部响应；继续全局提高历史权重会加重门和发光物移动后的拖影。

### 5.3 Lite 如何在本项目落地

[LumenIrradianceFieldGather.cpp](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Source/Runtime/Renderer/Private/Lumen/LumenIrradianceFieldGather.cpp) 23–164 行的核心默认参数包括：6 个 clipmap、64³ 逻辑网格、16² 追踪/遮挡分辨率（带 **3 级 Mip** 供 `MaxRoughnessToEvaluateRoughSpecular = 0.8` 的粗糙镜面按圆锥角查表）、**6² 预卷积八面体辐照度图集（`IrradianceProbeResolution = 6`）**、100 个探针更新预算、仅保留 2 帧缓存防快速移动溢出（`NumFramesToKeepCachedProbes = 2`）、**半分辨率像素插值（`InterpolateDownsampleFactor = 2`）** 以及叠加其上的 **再降 2 倍抖动标记（`MarkProbesDownsampleFactor = 2`，即 1/16 屏幕像素标记，见 `LumenIrradianceFieldGather.usf:36–41`）**。467–696 行组织 RC、短程 AO、漫反射和粗糙镜面输出，并在 Medium 档让**半透明光照体积复用这份不透明辐照度场的 RC**（`ShareRadianceCacheWithOpaque = 1`，522–539、610–613 行；注意 Medium 档中透明体积的 30 探针预算仅在不共享时生效，不等于不透明辐照度场的 100 探针预算）。

[LumenIrradianceFieldInterpolation.ush](file:///E:/UnrealEngineCompiled/UnrealEngine_5_9/Engine/Shaders/Private/Lumen/LumenIrradianceFieldInterpolation.ush) 的核心机制包括：110–156、310–312 行的**切比雪夫距矩（`Mean, MeanSq`）可见性测试 + 低权重压制（`Weight < 0.2` 立方衰减）+ DDGI 感知开方插值（`sqrt` 加权后平方还原）**；而 351–372 行的 `HandleInterpolationMisses` 失败反馈与自适应世界探针受 `r.Lumen.IrradianceFieldGather.AdaptivePlacement` 控制，**在 UE 5.9 中默认关闭（`0`，`LumenIrradianceFieldGather.cpp:133`）**。

建议单独建立实验开关，保留现有 High 路径作参照。

1. 先把现有世界 RC 输出预卷积为紧凑八面体漫反射辐照度（或低阶 SH），同时保留方向深度/距离矩（`Mean, MeanSq`）供切比雪夫邻近探针可见性判断，并采用 `sqrt` 感知加权与低权重压制。禁止直接把任意方向 radiance 当 irradiance。
2. 第一轮只输出并列调试视图。记录低权重区域占比、门缝漏光、椅腿接触阴影和切镜露黑。没有足够覆盖时回退到有效粗级探针或既有低频环境，不能把缺页当作无遮挡天空。
3. 当覆盖可用后，绕开屏幕探针放置、SIS、方向追踪、过滤和 SH 转换。保留独立的降采样抖动可见表面标记（否则 RC 会失去更新需求）。**特别注意短程 AO 耦合**：UE 5.9 Lite 没有屏幕探针时域滤波，Medium 预设采用全分辨率短程 AO 且关闭 BentNormal；Ayionphos 若在 Lite 中也停掉后置 `temporal_denoise`，不能直接沿用现有半分辨率 `short_range_ao`，必须同步决定是切全分辨率 1-slice 标量 AO 还是保留轻量时域滤波。光泽降为 RC 多级 Mip 粗糙镜面或经测试的 SSR。
4. 如果只是关掉多个 dispatch 却仍分配全部历史、射线和纹理，显存收益不会兑现。Lite 必须有独立的资源申请和有效性标记，并实测峰值显存、切档卡顿和 WebGPU 绑定数。

## 6. AyionphosGI 的具体开销与优化顺序

### 6.1 先区分四条链与已知管线缺陷

```text
表面重照      Baked 表面（含持久 bounce_history_buf）+ Live 3 级联，读上一轮 RC 与光源，纯 SDF 阴影
世界缓存      Probe Placement 标记 → Manage/Allocate/Schedule → Live 生成 scratch/offset → Baked 命中无条件覆盖 → Border
屏幕漫反射    Hi-Z + SRAO → Placement → SIS Generate → Screen Trace → Compact A → Baked → Compact A2 → Live → SIS Composite → Spatial Filter → L1 SH & Border → Integrate ┐
光泽反射      半尺寸 GGX + Screen Trace & Compact B → Baked → Compact B2 → Live → Glossy Resolve ────────────────────────────────────────────────────────────────────┴→ 共享 Temporal Denoise
```

以上表示数据依赖。实际帧内顺序见 [ayionphos_gi.cpp 744–793](../../servers/rendering/renderer_rd/environment/ayionphos_gi.cpp#L744)、948–1650 行。表面重照早于当帧 RC 更新；`probe_filter` 当前为纯空间滤波（`temporal_weight = 0.0f`，1344 行），`probe_to_sh` 输出的是 **L1 SH**（3 张 RGBA16F 对应 R/G/B 各 4 系数）+ 1px 边界八面体；最终漫反射与镜面反射由同一个 `ayionphos_temporal_denoise.glsl` 统一时域降噪并写出 `ambient_buffer`、`reflection_buffer` 及 `prev_depth_tex[curr]`。动态重照如果直接读写本帧同一 RC，容易引入反馈或读写冲突。

- **烘焙场仍然重照，且存在持久化反弹历史。** [world_baked.cpp 491–530](../../servers/rendering/renderer_rd/environment/ayionphos_gi_world_baked.cpp#L491) 首批帧或 dirty 全量，稳定后每帧轮换两相表面体素，并在 [ayionphos_baked_direct_light.glsl 97、375–405](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_baked_direct_light.glsl#L375) 维护每体素 6 面持久化 `bounce_history_buf`。[world_live.cpp 242–290](../../servers/rendering/renderer_rd/environment/ayionphos_gi_world_live.cpp#L242) 也有脏帧与 2 帧轮换。Hybrid 两者均可执行。把静态几何烘焙理解为“运行时不再更新光照”会高估收益。
- **阴影提交时序与注释中的资源依赖不一致。** [render_forward_clustered.cpp 1723–1729](../../servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.cpp#L1723) 的注释声称 Tier 1 在 `world_direct_light` 采样 CSM 阴影图，因此提前调用 `_render_shadow_end()`，可能影响阴影与 GI 重叠；但 [ayionphos_world_direct_light.glsl](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_world_direct_light.glsl) 与 [ayionphos_baked_direct_light.glsl](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_baked_direct_light.glsl) 目前均**只做 SDF Raymarch 阴影，未绑定任何 CSM/Shadow Atlas**。仅凭提交顺序无法确定 GPU 串行。应先核对其他消费者、屏障和 GPU 时间线，再对照测试调整提交顺序的收益，或在后续明确是否真的接入 CSM 采样。
- **RC 的两次追踪存在顺序反转、无条件覆盖和粗糙偏移三处耦合。** [radiance_cache.cpp 279–345](../../servers/rendering/renderer_rd/environment/ayionphos_gi_radiance_cache.cpp#L279) 两次使用同一 indirect buffer。[radiance_cache.glsl 784–793、858–866、964–994](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_radiance_cache.glsl#L784) 显示：Hybrid 借用 Live 已写的偏移与更新次数，Baked 未命中直接返回，**命中则不比较深度直接覆写 Live 的 scratch 和深度**；同时 `MODE_TRACE_BAKED_HYBRID` 跳过了 `push_probe_out_of_baked_wall`，导致室内薄墙附近探针沿用 Live 粗糙级联（15/30/60 cm）的脱墙偏移。删掉 Live dispatch 会同时破坏元数据和未命中回退。
- **Tier 1 Live 复用静态 SDFGI，不含动态几何。** [gi.cpp 451–458](../../servers/rendering/renderer_rd/environment/gi.cpp#L451) 与 [render_forward_clustered.cpp 1946–1950](../../servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.cpp#L1946) 显示 `ayionphos_mode` 使用 3 级各向同性 SDFGI 级联（跳过旧 SDFGI 探针/光照），只在级联滚动时体素化 `GI_MODE_STATIC` 网格。Live 世界场没有这套动态体素层。屏幕追踪仍可看到可见移动物体，Hybrid 从体积外出发的射线也可能进入烘焙体积。
- **体积选择不等于覆盖证明。** [world_baked.cpp 298–319](../../servers/rendering/renderer_rd/environment/ayionphos_gi_world_baked.cpp#L298) 相机在体积外仍可选择最近体积。房间中的射线能穿过窗户，不能只凭相机在体积内就关闭 Live。

### 6.2 1080p 的工作量上界

[质量配置](../../servers/rendering/renderer_rd/environment/ayionphos_gi.cpp#L146)、[分配逻辑](../../servers/rendering/renderer_rd/environment/ayionphos_gi.cpp#L285) 和 [默认设置](../../servers/rendering/rendering_server.cpp#L3759) 给出下表。主项目未显式覆写时默认索引 1，即 Web Medium。容量与实际发射量要分开统计。

| 档位 | 探针间距 | 均匀探针数 | 含自适应上限的方向槽 | 稳态 RC 上限 | 积分 / 独立光泽 |
|---|---:|---:|---:|---:|---|
| Web Low | 16 | 8,160 | 367,200 | 128 | 半尺寸 / 关 |
| Web Medium | 16 | 8,160 | 652,800 | 256 | 原尺寸 / 可开 |
| High | 12 | 14,400 | 1,157,120 | 384 | 原尺寸 / 可开 |
| Epic | 8 | 32,400 | 2,595,840 | 512 | 原尺寸 / 可开 |

计算为 `ceil(W / step) × (ceil(H / step) + max(4, ceil(rows / 4))) × trace_res²`，其中 rows 为均匀探针行数，Low 的方向分辨率为 6，其他为 8。

- Web Medium 的 compact 缓冲为 `max(652800, 960 × 540) × 48`，约 **29.88 MiB**。Epic 同一缓冲约 **118.83 MiB**。这只是单个 SSBO，不含纹理、历史、对齐、驱动或临时资源。另注意 [332–334 行](../../servers/rendering/renderer_rd/environment/ayionphos_gi.cpp#L332) 在 `Web Low`（光泽反射强制关闭，931 行）下仍取 `max(367200, 518400)`，多占了 **6.92 MiB**。
- [324–345 行](../../servers/rendering/renderer_rd/environment/ayionphos_gi.cpp#L324) 在关闭独立光泽时仍按尺寸创建相关资源。Web Medium 下三张半尺寸光泽纹理共 20 B/像素，原尺寸 resolve 与 hit distance 共 12 B/像素，名义合计 **33.62 MiB**（Web Low 半尺寸积分下仍多占 15.82 MiB）。先核实引用和驱动实际驻留，再尝试按需创建。频繁调阈值需延迟释放，防止分配抖动。
- **WebGPU 绑定上限已逼近 Core 下限。** [ayionphos_gi.cpp 357](../../servers/rendering/renderer_rd/environment/ayionphos_gi.cpp#L357) 已要求 `LIMIT_MAX_STORAGE_IMAGES_PER_SHADER_STAGE >= 5`（高于 WebGPU Core 默认值 4）。在 `maxStorageBuffersPerShaderStage`（Core 下限 8）上，`ayionphos_baked_trace.glsl`（`FINAL` 模式）接入 `binding = 14` 动态缓冲后已占 **6 个** SSBO（开启 `AY_RAY_STATS` 时 7 个），`ayionphos_baked_direct_light.glsl` 已占 **6 个** SSBO + 3 张 3D Storage Image。动态系统若再追加多个分散缓冲极易触顶，必须从设计阶段就合并只读布局。
- [RC 常量](../../servers/rendering/renderer_rd/environment/ayionphos_gi_radiance_cache.h#L45) 为三层 16³、池 4096、每探针 8²。Medium 稳态预算 256 对应最多 16,384 个方向槽，预热或重置预算 512。Hybrid 下两个世界后端可能都消费这批方向。工作量不能直接换算成毫秒。
- 当前已有 48 B 射线条目，漫反射与光泽复用队列。第二次压缩不要直接复制一份同尺寸 SSBO。优先测 32 位索引队列，Medium 最大约 2.49 MiB。重读原射线的随机带宽也必须计入。

### 6.3 推荐实验，按依赖排序

| 优先级 | 实验 | 实施要点 | 继续条件 |
|---|---|---|---|
| P0 | 桌面计时与命中计数 | 将现有 Web Debug 下的分段时间戳、射线统计变为可选桌面诊断。单独计入 Baked/Live 重照、RC 分配与双追踪、两次压缩、反射、动态上传 | 计数守恒、连续帧无强制同步，关闭诊断时能复现原基线 |
| P1 | RC 避免覆盖式重复工作 | 先记录每个方向最终来自哪里。拆出共用的 relocation/计数，再用体积相交掩码减少无用 Baked 尝试，最后实验 Baked 命中优先、未命中才 Live | 保持命中来源、天空可见性、深度与探针年龄一致，收益覆盖新增队列开销 |
| P1 | 刚体表面缓存与脏砖 | 按第 7 节实施，CPU 与 GPU 分开验收 | 无变化零重提，纯变换不取三角形，删除与重叠正确 |
| P2 | 只压缩原队列中的 miss | Baked 输出有效索引，独立生成 Live indirect args，漫反射和光泽分别实验，保留原路径 | 全屏扫描减少且 P95 无退化。低命中率时允许回到原路径 |
| P2 | 表面重照预算 | 按砖跟踪光源、阴影覆盖、动态几何、发光、RC 反馈与上次照明帧。直接光优先，间接反弹低频轮换 | 固定灯光下降，开关灯、百叶窗和天空变化不出现冻结、条带或持久残影 |
| P2 | 光泽 tile 分类 | 对粗糙度、有效深度和邻域需求做保守分类。保留边界膨胀、未写像素清理和探针反射回退 | 低光泽覆盖时节省成本，高覆盖时分类开销可控，地板与金属镜面都通过 |
| P3 | Lite 最终收集 | 独立开关、独立资源、保留 RC 标记和 AO，先测覆盖再停屏幕链 | 低配实际受益且缺探针区域有合理回退 |

**P0 的两个易错点。** [ayionphos_gi.cpp 41–119](../../servers/rendering/renderer_rd/environment/ayionphos_gi.cpp#L41) 的宏受 `DEBUG_ENABLED && WEB_ENABLED` 限制，不能假定当前 Windows 已有这些分段。写时间戳会切开 compute list，应分别记录开启诊断和关闭诊断的整帧差值。动态命中在 [baked_trace.glsl 423–432](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_baked_trace.glsl#L423) 提前返回，必须在此处单独计数。常规模式只读回小型聚合计数器，异步延迟数帧。

建议按 diffuse、glossy 和 RC 分开记录 `screen_valid, screen_hit, queued, baked_hit, dynamic_hit, rc_hit, live_hit, sky, timeout, overflow`。每条射线只给一个最终来源，尝试次数与最终来源分别计数。主队列需满足“入队数量 = 静态终止 + 动态终止 + 缓存终止 + 交给 Live 或天空 + 明确丢弃”。RC 另记“Live 已写但被 Baked 覆盖”的方向占比。占比低时优先裁掉无效 Baked 测试，占比高时优先改调度顺序。

**不要漏掉混合场语义。** 现有 RC 用 Live 做探针定位。改变顺序时，第一版沿用同一偏移，按方向确定唯一的新辐射值，再由一个步骤更新帧号、深度、天空和历史。相机瞬移、窗边、体积外、极薄墙和探针在实体内必须逐项验证。若 Live 含未烘焙的更近遮挡物，单纯“Baked 命中即结束”不能保证最近命中，需要约束两场的责任范围或对重叠区保留距离比较。

## 7. 动态体素从当前原型到刚体系统

### 7.1 先修正确性，再缩小更新范围

当前入口 [AyionphosGIVolume::inject_dynamic_meshes](../../scene/3d/ayionphos_gi_volume.cpp#L988) 使用对象变换将代理三角面转换到体积网格，逐三角形检查相交单元。可见代理共享一个 48³ 网格，前两字存边界，零为空，黑色遮挡用非零指数表示。每次非空提交重建 `(48³ + 2) × 4 = 442,376 B`，60 次/秒约 25.31 MiB/s。这个吞吐量本身不证明 PCIe 是问题，已测到的 690 µs 还包括分配、清空、三角形测试和命令提交。

[上传](../../servers/rendering/renderer_rd/environment/ayionphos_gi_world_baked.cpp#L272) 绑定在烘焙数据 RID 上。[动态 DDA](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_baked_trace.glsl#L181) 用整体非空包围盒裁剪，逐格遍历到静态命中距离。两个相距很远的物体会放大空格遍历。以下风险需用独立用例确认。

| 风险 | 原因和处理 |
|---|---|
| 重叠物体颜色不可靠 | 对打包 RGB9E5 做整数 MAX 只能选其中一个编码，不能代表亮度最大，更无法混合多个发光面。把占用与发光分开，定义确定性材质归属、单侧发光与合并规则 |
| 提前结束或穿墙漏挡 | 屏幕命中依赖原图，纯 GI 代理没有屏幕深度。在 `SEMI_BAKED` 中，静态 SDF 可能在 `sample_rc` 成功后提前退出，此时 `hit_t` 仍可为最大追踪距离。动态追踪可能越过尚未验证的静态遮挡，存在漏光风险。建议在外层记录动态距离上限，仅在 RC 成功时把它收紧到同一射线参数下的 `min(hit_t, coverage.handoff_distance, max_world_trace_dist)`。循环内的 `t_cur` 可能已跨过边界。RC 交棒距离并非真实墙深，若要保留更远的动态命中，需要补测至该命中的静态可见性。分别测试交棒前后、墙前后、RC 失败继续步进和无墙对照，未完成前不判定为已复现穿墙 |
| 表面反弹历史滞后 | `ayionphos_baked_direct_light.glsl:375–405` 维护了持久化 6 面 `bounce_history_buf`，当 RC 覆盖不足时旧值保持不衰减。动态遮挡或发光变化后，即使 RC 更新了，表面反弹仍需多帧混合；若局部失去 RC 覆盖，旧反弹会长期残留 |
| 作用域边界（仅 Baked） | 当前动态注入仅绑定在 Tier 2 `BakedVolume` 上，Tier 1 Live 复用静态 `GI::SDFGI` 级联，未绑定此动态层。只走 Live 级联的追踪不会采到注入数据，后续需明确是否将刚体动态层同步接入 Live 级联或限定为室内体积特性 |
| 运动已停止仍快速更新 | 动态命中直接写 moving=true。将“动态层所有者”与“最近移动或材质变化”分离。退出旧位置没有新命中，必须主动降低旧区历史置信度 |
| 不发光物体过黑 | 当前只有常量发光或黑色遮挡。需要另存反照率、法线和有效面，使用与静态一致的曝光及光照单位，最后再启用动态反弹 |
| 多实例串扰 | 共享 AyionphosGIData 即共享 renderer RID。烘焙资源保持只读共享，动态状态按场景与体积实例分离，销毁或重烘焙时撤销旧绑定 |
| 比例和薄面 | 体积局部归一化方向、世界距离上限与非均匀缩放不能混用。将射线参数统一成世界距离，局部方向保留变换长度。测试负缩放、零厚度门板、平行射线与格边角 |
| 间接遮挡不完整 | RC 和烘焙直接光的 SDF 阴影尚未读动态层。盒子在测试里让地板变暗，不等于对所有光路生效。场景可见直接阴影仍由原阴影系统负责 |

### 7.2 建议的数据结构

第一版保留现有 48³ 以隔离算法差异，按 4³ 分砖，共 12³ = 1728 砖。每砖 64 个占用位用两个 uint，所有砖的位掩码约 13.5 KiB。页表每项一个 uint，约 6.75 KiB。发光和材质载荷独立。**48³ 已经很小，第一轮保留致密载荷**，先验证只更新脏砖和跳空；密度、显存及多体积数据支持时再引入物理页池。

| 所属层 | 建议字段 | 生命周期 |
|---|---|---|
| 不可变烘焙资产 | 原有砖、SDF、静态表面 | 烘焙数据版本。运行时动态更新不得写回 |
| 对象表面缓存 | mesh RID、几何版本、有效材质版本、采样间距、局部样本、法线、面朝向、发光 | 相同代理可共享。纯变换更新只读，材质单独失效 |
| 实例 | 稳定 ID 和代次、前后变换、旧新 AABB、前后砖列表、可见层、变化类型 | 场景加入至退出，RID 重用时检查代次 |
| 动态砖 | 占用、载荷索引、覆盖实例列表、几何和照明版本、上次更新时间 | 按体积实例持有。最后一个实例退出时立即置空 |
| 更新队列 | 待清空、投影、直接光、RC、历史失效、溢出计数 | 按帧消费。超预算项保留年龄，旧遮挡清除优先 |

建议将原 `inject_dynamic_meshes(Array[MeshInstance3D])` 保留为兼容入口与正确性参照。在场景层生成注册、更新、移除事件，渲染线程持有不可变快照。不要让渲染线程遍历场景节点。首版可在 [dynamic_volume.gd](../../tests/ayionphos_gi/dynamic_volume.gd) 外部驱动，后续接入 RendererSceneCull 版本通知。

### 7.3 脏砖更新算法

```text
for each changed instance:
    mark previous bricks, including old bounds of removed instances
    if removed: erase membership and continue
    if mesh / material / sampling scale changed: refresh object samples
    calculate new conservative bounds and new brick membership
    mark new bricks and replace old membership

for each unique dirty brick:
    clear this brick's transient occupancy and material
    for each current instance intersecting this brick:
        project cached samples into the brick
        reduce overlaps with a deterministic rule
    compare occupancy / material revisions
    queue lighting and history work for the affected regions
publish version only after all writes and required barriers
```

- **删除和重叠。** 两块门板 A、B 重叠，移开 A 时 B 必须仍在。只减占用引用计数无法恢复 B 的材质。重放这个砖的当前实例，遍历顺序变化也要得到相同结果。
- **瞬移和旋转。** 离散位置用旧、新范围分别标记，不把中间整条走廊刷一遍。若要表达曝光期运动覆盖，再单独使用扫掠范围。对局部样本做保守覆盖，防止门板旋转到 45° 出现针孔。
- **缓存尺度。** 对普通刚体按局部采样间距缓存。过度放大、剪切、网格拓扑变化需要重采样或回退到 CPU 三角形参考。骨骼与顶点着色器动画先使用简化代理，明确不支持任意变形。
- **数据提交。** CPU 版合并连续砖区间，统计上传字节和调用数。若 RD 小写入调用过多，改为一次上传补丁列表，由一个 compute pass 分发。脏砖比例过高时允许全量重建，切点通过实测选择。
- **双层遍历。** 先遍历非空砖，再在砖中做细格 DDA。只在动态层存在且射线与动态边界相交时执行。可在静态和动态最近命中之间互相收紧上界，禁止让静态 SDF 空步直接越过动态物体。比较距离前统一单位与偏置。

### 7.4 GPU 投影与 WebGPU 路线

先做一条可在 Vulkan 和 WebGPU 共用的路径，保留 CPU 参考用于逐砖校验。外部分支的 `imageAtomicOr`、`imageAtomicAdd` 不应直接照搬到本工程的 WebGPU 变换链。

1. **阶段 A，CPU 缓存 + GPU 投影。** 首次从低模代理生成对象空间样本，常驻 SSBO。每帧只上传变化实例及脏砖索引。以一个 workgroup 独占一个砖，按单元分配唯一写入者。先做空间分箱，避免每个砖扫描全部对象样本。
2. **阶段 B，高密度或大量重叠。** 若采用按样本散射，第一遍用存储缓冲的整数原子合并占用与确定性 owner key，第二遍按胜出 owner 写材质。禁止一个线程改 owner、另一个线程写旧颜色。发光累加需单独定义重叠策略，不能直接相加打包浮点字。
3. **阶段 C，间接调度。** 在 GPU 生成有效砖列表与 indirect 参数，显式处理零工作、队列溢出、清空和跨 pass 可见性。预算不足时先保证旧砖清除与最小遮挡，推迟高成本重照，记录降级。
4. **兼容性验收。** 分别审计 diffuse、glossy、RC、重照四种变体的 storage buffer、纹理与采样器数。现有 Baked 动态缓冲已占 `set 0 binding 14`（使 `baked_trace` `FINAL` 达 6 个 SSBO、开 `AY_RAY_STATS` 达 7 个，逼近 WebGPU Core 下限 8），且当前工作树改动后尚未重新通过 [wgsl_precompile.py](../../drivers/webgpu/wgsl_precompile.py) / `wgsl_convert_cli` 验证。优先合并只读布局，离线 WGSL 转换后仍需真实浏览器验证。不能把 Windows Vulkan 通过当作 WebGPU 通过。

### 7.5 把动态影响闭合到各条光路

| 顺序 | 位置 | 具体改动与约束 |
|---|---|---|
| 1 | `ayionphos_baked_trace.glsl` | 将可见性查询抽成共享函数，返回距离、占用、实例代次与材质索引；优先验证 `SEMI_BAKED` 下 RC 交棒后的动态查询是否越过静态遮挡，按第 7.1 节处理。先验证原有漫反射和镜面结果一致，再扩展 |
| 2 | `ayionphos_radiance_cache.glsl` | 在 Baked 与 Hybrid 的 RC 方向采样中比较动态命中并解决 Baked 无条件覆盖 Live 深度/粗偏移问题。统一写入 radiance、depth、sky visibility。移除发光或遮挡后，旧区和新区都要标记。避免一条射线被 Live、Baked 和动态层重复累加 |
| 3 | `ayionphos_baked_direct_light.glsl` | 在现有阴影测试中只对可能与动态砖相交的光线做遮挡，并同步对受影响区域的持久化 `bounce_history_buf` 做衰减/失效。对方向光，把变化范围沿光照传播方向投影至受影响接收面。点光按影响半径及遮挡锥筛选。避免仅更新门板附近却遗漏远端地板 |
| 4 | 动态表面重照 | 在可见面上计算直接光与发光，读取上一轮有效 RC 作有限反馈。保证自发光只注入一次，线性辐射度和相机曝光分开，黑色非发光代理仍可选择纯遮挡模式 |
| 5 | `ayionphos_temporal_denoise.glsl` | 传播变化代次、最近命中距离与遮挡释放信号。表面消失时局部降低历史，稳定后恢复。屏幕外物体通过命中身份或 RC 更新影响可见接收面，仅投影物体自身屏幕矩形不够 |

RC 现在按新分配或追踪不足两次优先、其余每八帧分批，稳态受约四分之三预算门槛限制，见 [调度代码 186–195](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_radiance_cache.glsl#L186)。建议新增三个桶：刚释放或新遮挡、低置信或发光改变、普通老化。最后一桶保留最低配额防止饥饿。只有物体 AABB 附近的探针入队会遗漏远处看向该物体的探针，可逐步加入近似受影响方向、命中砖 ID 或距离范围反馈。

**时序建议。** 先提交几何与占用，再处理直接光，随后用当前几何与上一轮有效光照更新 RC，最后交给屏幕追踪和时域。当前 [probe_placement.glsl 46–55、130–141](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_probe_placement.glsl#L46) 承担 RC 标记。改 Lite 或删掉部分探针时，必须先补上独立标记通路。

## 8. 回归、验收与回退

**现行流程见 [GI Lab 测试手册](../ayionphos_gi_testing.md)。** 画质与性能都只在 GI Lab 运行。以下数据保留当时的实验条件，旧输出用于追溯改动，不作为迁移后的自动对照基线。

### 8.1 保留当前可复验的画质基线

使用 [现有测试工具](../../tests/ayionphos_gi/README.md)。下表是固定轨迹、相同机位成对比较的 8 位亮度绝对差，越小越稳定。本工作树在 [ayionphos_temporal_denoise.glsl 339–379](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_temporal_denoise.glsl#L339) 对静止表面粗糙光泽过渡区（`roughness >= 0.32`）放松了邻域裁剪并加入稳态小抖动阻尼，这是旋转/横移均差下降近半的主要原因之一。画面稳定也可能来自变暗或模糊，因此还需检查亮度、边缘、曝光与运动恢复。

| 1920×1080 | 修订前 | 本次工程基线 |
|---|---:|---:|
| 旋转往返均差 / P95 | 1.806 / 6.630 | 0.832 / 2.701 |
| 横移往返均差 / P95 | 2.021 / 7.402 | 1.036 / 3.701 |
| 旋转测试静止段相邻帧差 | 0.104 | 0.104 |
| 切镜复位第 64 帧全图均差 | 0.461 | 0.461 |

[旧版 1080p](../../bin/aygi-results/beforeHD/index.html) · [修订版 1080p](../../bin/aygi-results/afterHD/index.html) · [960×540 完整视觉套件](../../bin/aygi-results/visual/index.html) · [动态代理结果](../../bin/aygi-results/dynamic/index.html)。这些链接指本机生成物。1080p 只跑了旋转、横移与切镜，不要把它作为完整 visual 套件基线。

现有 960×540 动态测试用不可见红色发光盒，遮挡均差 0.795，发光红绿差增量 9.44，左右迁移指标 19.55，清除后第 96 帧残差 1.27。它证明动态层会影响这张画面，未证明前几帧无拖影、遮挡物照明正确或 RC 已吸收动态变化。

### 8.2 建议新增用例和故障判据

| 用例 | 输入 | 预期与自动化指标 |
|---|---|---|
| 零动态对象 | 关闭与开启功能但空列表，冷启动、清空、重进关卡 | 无额外动态追踪或上传，图像在基线噪声内，无残留 RID |
| 纯变换 | 1、10、50 个相同刚体，分别静止、平移、旋转 | 捕获次数由唯一缓存键决定，纯变换没有三角形提取，单列 CPU 与 GPU P50/P95 |
| 重叠与删除 | A、B 两色相交，交换提交顺序，删除 A，再删除 B | 交换顺序不改结果。A 消失后 B 仍在，最终与空场一致 |
| 传送和越界 | 物体从体积一端跳至另一端，再移出，镜头转向旧区 | 旧砖在下一次发布时为空，中间走廊不因长 AABB 全量更新 |
| 门、窗和百叶 | 开合、停留、反向，分别使用屏内和屏外摄像机 | 追踪遮挡变化，比较窗下地板、对面墙和门缝，检测漏光与拖影 |
| 材质变化 | 仅切换自发光强度、颜色、覆盖材质和网格资源 | 变换不变也更新。采集第 1、2、4、8、16、32、96 帧，报告达到稳态变化量 90% 的帧数 |
| 非均匀缩放与薄面 | 负缩放、45° 门板、平行射线、相机贴墙 | 与 CPU 三角形参考比较，记录误遮挡和漏挡比例，法线与单侧发光方向正确 |
| 多实例与生命周期 | 两个体积共享同一数据，分别注入、隐藏、重新烘焙、释放 | 无串扰、无上一实例幽灵、资源数回到基线 |
| RC 与历史 | 单独切换 RC、短程 GI、光泽、动态层。移动物体后切镜 | 不重复注入发光，移除遮挡后无固定暗斑，未受影响区域历史不被全清 |
| 预算与平台 | 队列容量压低、奇数分辨率、质量切换、Vulkan 与 WebGPU | 无越界、NaN、旧像素、静默丢失。溢出计数和回退路径可见 |

**建议的首轮工程门槛，尚未达成也不是实测承诺。**

- CPU 单盒纯平移 P50 目标 ≤0.20 ms、P95 ≤0.35 ms。静止后零重新捕获、零几何上传。目标以相同机器与相同计时段复测。
- 第一轮 GPU 优化以同画质 Hybrid 的 1080p 中位数降低至少 0.20 ms、P95 不恶化超过 3% 为候选门槛。比较至少五轮配对 A/B，报告逐轮差和波动。若增益落在波动内，保留简单路径。
- 旋转和横移均差不得超过同规格基线的 1.2 倍加 0.15，P95 不超过 1.2 倍加 0.5。同步看 8×6 分区差、地板亮度及桌脚边缘，不能靠压暗、模糊和关闭反射过关。这里的门槛比当前脚本更严，需另行实现。
- 遮挡更新与最终光照收敛分开验收。旧位置占用在发布帧清除，建议直接可见的动态影响 2 帧内开始响应，RC 影响 8 帧内开始响应。用时间曲线验证，禁止只比最终截图。

### 8.3 分项交付与回退

执行顺序以第 1 节为准。每一行代表可独立撤销的改动，同一阶段的不同路径分别提交和测量。

| 变更 | 交付物 | 独立回退方式 |
|---|---|---|
| 01 观测 | 桌面分段计时、命中来源图、方向覆盖计数、单盒 CPU 采样 | 编译开关和运行时采样开关 |
| 首轮修复 · 反射 | Live 转回首帧命中与照明对照 | 单独撤销反射改动，保留镜面轨迹和半烘焙控制组 |
| 首轮修复 · 背墙 | 固定与移动对照，按证据拆分启动历史和跨层修复 | 启动初始化与 RC 接管分别回退，保留原始采样时刻 |
| 02 正确性 | 重叠、删除、材质变更、多实例、非均匀缩放测试与 CPU 参考 | 原全量路径保留作对照 |
| 03 刚体缓存 | 局部样本缓存、实例代次、脏砖重放与批量上传 | 单卷切回全量 CPU 网格 |
| 04 RC 分流 | 单独拆元数据阶段，再比较方向分流与覆盖写入 | 保留原 Live 后 Baked 顺序 |
| 05 光照闭环 | 动态遮挡、RC 定向失效、动态表面重照、局部历史响应 | 分别控制 RC、阴影和重照接入 |
| 06 前端与 Lite | 光泽 tile、选择性补射、Lite 独立资源与世界场插值 | 独立质量档，可回到现有屏幕探针 |

每次只改变一项调度或图像语义，保存当前工作树标识、场景与烘焙数据版本、驱动、质量档、分辨率和采样日志。固定基线只能在逐帧审阅后更新。若要在 Godot 中实现 UE 的调度思路，以本项目数据结构独立实现，保留来源索引，不直接搬运 UE 源代码。

### 8.4 桌脚近景的单帧闪斑

[独立 GI Lab](../../tests/ayionphos_gi/lab/README.md) 的 22 项用例不依赖美术资产。主房间 8 项及广角套件均已迁入 GI Lab 的固定快照。只看往返均差会稀释短时的小斑点，甚至错过两次采样之间的峰值。近景增加连续帧运动补偿，在平坦接收面上检查同一点是否突然变亮或变暗又反向变化。以较小一次的绝对变化作为反跳强度。表中占比指最差帧内反跳超过 3 个 8 位亮度码的像素比例。峰值覆盖整个检测序列。

| Hybrid 近景 | 最差帧占比，旧 → 新 | 反跳 P99.9，旧 → 新 | 单点峰值，旧 → 新 | 平均相邻差，旧 → 新 |
|---|---:|---:|---:|---:|
| 960×540 旋转 | 2.2093% → 0.0289% | 24.0 → 2.0 | 52 → 6 | 0.5316 → 0.3502 |
| 960×540 横移 | 2.5657% → 0.1144% | 30.0 → 3.0 | 49 → 17 | 0.6912 → 0.4205 |
| 960×540 静止 | 0.0000% → 0.0000% | 1.0 → 1.0 | 2 → 2 | 0.1384 → 0.1386 |
| 1920×1080 旋转 | 0.5270% → 0.0168% | 11.0 → 2.0 | 39 → 14 | 0.4577 → 0.3588 |
| 1920×1080 横移 | 0.7738% → 0.0429% | 10.0 → 2.0 | 57 → 17 | 0.4814 → 0.3833 |
| 1920×1080 静止 | 0.0000% → 0.0000% | 1.0 → 1.0 | 2 → 2 | 0.1193 → 0.1195 |

在 960×540 下，旧版旋转关闭光泽追踪后最差帧占比降到约 0.022%，只关 RC 仍有约 3.34%。这将排查重点指向粗糙光泽历史。相邻像素可能来自同一条半分辨率亮射线，3×3 邻域同时变亮不足以确认真实光照变化。旧版遇到较大反差直接加大裁剪，可能使亮斑突然进入历史，下一帧又反向裁剪。

[修改位置](../../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_temporal_denoise.glsl#L343) 仅在有效表面历史、屏幕坐标变化、低运动标记、光泽且粗糙度至少 0.32 的分支，使用漫反射变化和反射历史年龄调节突变裁剪，保留 GGX 权重下限。静止分支、近镜面和明显动态命中的逻辑保持原样。真实的纯镜面突变可能更慢收敛，应继续测试仅倒影可见的移动灯带。出现拖尾时先单独回退此处的 response 项。

本机 RTX 3080 Ti，Vulkan Forward+，固定 60 Hz 模拟。参考图机位为近似重建，屏蔽粒子。旋转按投影对齐，横移按地平面对齐，桌脚不满足平面假设。高反差边缘另行统计。该指标不代表所有位置或所有速度的感知结果。

[独立工程实测](../../bin/gi-lab/after/lab/index.html) · [近景 540p](../../bin/gi-lab/after/room/index.html) · [近景 1080p](../../bin/gi-lab/afterHD/room/index.html) · [1080p 横移前后三帧](../../bin/gi-lab/afterHD/room/slide-hybrid.pair.png)。本机输出不随工程分发。
