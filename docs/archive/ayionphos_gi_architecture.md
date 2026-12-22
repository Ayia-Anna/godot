> 历史资料，仅反映记录时的设计或测试条件。当前实现与验收状态见[技术评审](../ayionphos_gi_review.md)。

# AyionphosGI — Godot 4.8 类 Lumen 混合全局光照系统架构设计说明书

> **版本**：v1.0 Architecture Specification  
> **目标引擎**：Godot 4.8 (`Forward+` / `RenderingDevice`)  
> **目标平台**：Desktop (`Vulkan` / `D3D12` / `Metal`) + **HTML5 WebGPU (`drivers/webgpu` / `emdawnwebgpu`)**  
> **设计参考**：Unreal Engine 5.9 Lumen Software Ray Tracing (`ScreenProbeGather` / `ShortRangeAO` / `RadianceCache` / `Reflections`)  
> **核心定位**：全面超越 Godot 现有 `VoxelGI` 与 `SDFGI`，原生跑通 HTML5 WebGPU，提供 **Tier 1 全实时无烘焙**、**Tier 2 半烘焙高质** 与 **Hybrid 室内外无缝混合** 三种运行模式。

---

## 1. 设计目标与核心指标

### 1.1 要彻底解决的历史顽疾
| 现有系统 | 核心痛点（实证根因） | AyionphosGI 的根治方案 |
|---|---|---|
| **VoxelGI** | 1. 均匀稠密体素 + 无屏幕近场追踪 → 严重块状锯齿<br/>2. 无 6 方向各向异性 Mipmap → 墙角自遮挡发黑<br/>3. 体素内直接光靠 8-bit 粗 SDF Raymarch → 夹角体素自身判死黑<br/>4. `rgba8` 精度 + 固定 4/6 圆锥无降噪 → 色带、漏光、模糊反射 | **Screen Probe Gather + Hi-Z Screen Trace + 32-bit Short-Range Bent Normal** 接管近场与全屏重建；Tier 2 采用 **稀疏 4×4×4 砖块 + 6 方向独立表面 + 亚体素精确 SDF + 真实 Shadow Map 直接光**。 |
| **SDFGI** | 1. 固定低密度世界空间探针网格 → 薄墙漏光、角落发虚<br/>2. 高粗糙度/低粗糙度反射质量割裂且模糊<br/>3. 相机快速移动时级联滚动延迟明显 | **彻底抛弃固定粗探针网格直接着色**；仅保留并升级实时滚动 3D Clipmap SDF + 6 方向各向异性体素作为 Tier 1 世界场后端，由屏幕探针直接追踪并结合真实 CSM Shadow Map 与 Radiance Cache 无限反弹。 |

### 1.2 硬性工程指标
- **WebGPU 100% 原生合规**：无需硬件光追、无需 Image Atomics、无需动态纹理数组超槽、零同步 GPU Readback、通过 `wgsl_convert_cli` 零错误离线烘焙（导出后 `translated: 0`）。
- **性能目标**：
  - 桌面中端 GPU (1080p) / HTML5 WebGPU (720p~1080p + FSR2)：GI + 间接反射总耗时 **≤ 2.5 ~ 3.5 ms/frame**；低档 Web 预设 **≤ 1.5 ms/frame**。
  - 显存预算：前端 + Radiance Cache **≤ 50 MB**，后端世界场 **≤ 35 ~ 50 MB**（合计 ≤ 100 MB）。
  - 主线程 WebGPU API 开销：每帧 **14 ~ 18 个 Compute Dispatch**，合并在同一 Command Encoder，**0 额外 RenderPass 切换**。

---

## 2. 从 UE 5.9 Lumen 提炼的核心工程精华（必采纳的 8 大防坑设计）

基于对 UE 5.9 `Engine/Shaders/Private/Lumen/` 与 `HZBTracing.ush` 的源码研读，以下 8 项细节是决定“干净无噪、不漏光、不糊阴影”的关键，全部纳入 `AyionphosGI` 规格：

1. **Stackless Hi-Z Traversal + `LastAboveSurfaceTime` 精确接力**（源自 `HZBTracing.ush`）
   - 第一步强制 `bStepOutOfCurrentTile` 跳出当前像素，并沿法线做屏幕像素投影偏移 `ApplyScreenSpaceRayBias`，彻底杜绝自相交。
   - 追踪过程中实时记录 `LastAboveSurfaceTime`（最后一次确定在表面上方的射线时间 `t`）；若命中深度超出厚度阈值（`!bHit`）或薄物体厚度检测触发 `bUncertain`，立即回退到 `LastAboveSurfaceTime` 交棒给世界场。
2. **World Trace 接力回拉偏移（Pullback Bias）**（源自 `LumenScreenProbeTracing.usf:598`）
   - 世界场接力起点不是直接从 `ScreenHitDistance` 开始，而是 `t_start = max(MinTraceDistance, ScreenHitDistance - SurfaceBias * 2.0)`，防止屏幕深度离散误差导致光线跳过一层薄墙。
3. **Compacted Trace Texel 射线压缩队列（无 Wave Ops 纯 Shared Memory 版）**（源自 `LumenScreenProbeTracing.usf:373-501`）
   - Screen Trace 结束后，仅把 `!bHit && !bReachedRadianceCache` 的未命中射线打包成 32-bit `uint`（低 20 位 `ProbeIndex` + 5 位 `TexelX` + 5 位 `TexelY`）写入 SSBO，通过 `DispatchIndirect` 只对未命中射线启动 World Trace，消除线程空转。
   - 采用 `shared uint SharedTraceTexelAllocator` + `shared uint SharedTraceTexels[64]` 的纯 Workgroup Shared Memory 路径，**完全不依赖 Subgroup/Wave Ops**，完美兼容 Chrome / Firefox (Naga) / Safari WebGPU。
4. **32-bit `EncodeProbeRayDistance` 单字位压缩**（源自 `LumenScreenProbeCommon.ush:240-253`）
   - 单张 `R32UI` 同时存储 `HitDistance`（截断最低 2 位尾数）+ `bit0: bHit` + `bit1: bMoving` + `bit31: bReachedRadianceCache`，节省 50% 追踪带宽。
5. **接触阴影保护型 Spatial Filter（`min(NeighborHitDist, MyHitDist)` + Angle Clamp）**（源自 `LumenScreenProbeFiltering.usf:356-370`）
   - 空间滤波相邻探针同方向射线时，把邻居命中距离夹逼到自身命中距离以内再算视差夹角 `NeighborAngle`，超出 `SpatialFilterMaxRadianceHitAngle` 则权重归零——**既大幅降噪，又绝不把墙角接触阴影糊掉**。
   - 当检测到移动物体/光源（`TraceMoving > 0.01`）或 Disocclusion 时，自动切为 `bRelaxAngleWeight = true` + 12 邻域 `bStrongFilter`。
6. **Radiance Cache 防漏光最小步进距离 + Sphere Parallax + Stochastic Trilinear**（源自 `LumenRadianceCacheInterpolation.ush:200-202, 357-366, 461-484`）
   - `MinTraceDistanceBeforeInterpolation = ProbeTMin + CellSize * sqrt(3.0)`：强制光线先走过至少一个 Radiance Cell 对角线确认局部没撞墙，才允许采样 Radiance Cache，**根除 Radiance Cache 漏光**。
   - 采样时做球面视差校正（`RayIntersectSphere` + 立体角能量修正 `T^2 / (R * dot(ReprojDir, Dir))`），WebGPU 默认启用 **Stochastic Trilinear（随机 1~2 点采样）**，把 8 次三线性查表带宽直降 75%~87.5%。
7. **Sky Visibility 独立解耦**（源自 `LumenRadianceCacheInterpolation.ush:426-438`）
   - Radiance Cache 单独保存 `SkyVisibility`（`A` 通道），不把天空颜色死烘在缓存里，采样时实时乘当前动态天空辐射度，**昼夜交替/动态天空 0 延迟**。
8. **屏幕边缘 Vignette 抖动淡出 & Exposure Normalization**（源自 `LumenScreenProbeTracing.usf:296-303, 341`）
   - 命中点靠近当前帧或上一帧屏幕边缘时，按 `Vignette < IGN_Noise` 概率交棒给世界场，消除屏幕边缘黑框/色变。
   - 所有跨帧读取的 `PrevSceneColor` 与 `RadianceCache` 均乘以 `prev_exposure_to_current` 归一化，防止自动曝光变化引起 GI 能量呼吸或发散。

---

## 3. Godot 4.8 底层管线实证约束与对接策略

通过核查 Godot 4.8 源码，确立以下精确底层约定（**代码实现时必须严格遵守**）：

### 3.1 Godot 4.8 Forward+ 关键约定
| 约定项 | 源码实证位置 | 对 AyionphosGI 的精确影响 |
|---|---|---|
| **Reverse-Z 深度** | `screen_space_reflection_hiz.glsl` | 近平面 `depth = 1.0`，远平面/天空 `depth = 0.0`。<br/>→ `Closest Depth = max(...)`，`Furthest Depth = min(...)`；天空判定 `depth <= 0.0`；需处理奇数宽高 `MODE_ODD_WIDTH/HEIGHT` 3×3 降采样。 |
| **`normal_roughness_buffer` 内置动态物体标志** | `gi.glsl:617-636` | `normal_view = normalize(nr.xyz * 2.0 - 1.0)`；`bool is_dynamic = nr.w > 0.5`；若 `is_dynamic` 则 `roughness = (1.0 - nr.w) / (127.0/255.0)`，否则 `nr.w / (127.0/255.0)`。<br/>→ **免费获得逐像素动态物体标记**，零额外 G-Buffer 开销！ |
| **`_pre_opaque_render` 时序无本帧 Velocity** | `render_forward_clustered.cpp:199-211, 1719` | Forward+ 的 `velocity_buffer` 是在 Opaque Color Pass 才写入的，GI 运行时本帧 `velocity_buffer` 尚未生成。<br/>→ **重投影策略**：静态像素使用 `prev_view_proj * vec4(world_pos, 1.0)` 精确反算 `prev_uv` 与期望 `prev_depth`，并对比 `prev_depth_buffer` 做平面距离校验；对 `is_dynamic == true` 像素若深度校验失败或处于移动状态，自动激活 **Fast Update Mode**（低历史权重 + 12 邻域强空间滤波）。（可选 Phase 6 在 Depth Prepass 为动态网格追加 Velocity 写入。） |
| **Shadow Map 就绪时机** | `render_forward_clustered.cpp:1703-1725` | `_render_shadow_pass` 在 GI 之前执行。将 `_render_shadow_end()` 提前至 `ayionphos_gi->process()` 之前（或直接读取已提交的 `directional_shadow_get_texture()` / `shadow_atlas_get_texture()`），即可让世界场直接光 Pass 查真实 CSM/ShadowMap！ |
| **零侵入输出契约** | `scene_forward_clustered.glsl:2131-2141` | 最终结果直接写入 `RenderBuffersGI::ambient_buffer`（`RGBA16F`：漫反射间接光，已对齐 Godot `sky_irradiance` 单位）和 `reflection_buffer`（`RGBA16F`：间接镜面反射）。`alpha = 1.0` 表示全覆盖，主着色器几乎零改动。 |

### 3.2 WebGPU 10 条强制红线（对照 `drivers/webgpu/README.md`）
1. **禁止 `imageAtomic*`** → 全部原子操作走 `std430` SSBO（`atomicAdd`/`atomicOr`/`atomicMax`）。
2. **禁止非 `r32` 格式的 `read_write` 存储纹理** → 全部更新 Pass 走 Ping-Pong（只读 `texture2D` + `writeonly image2D`），避免触发驱动全纹理 shadow copy。
3. **禁止 `R11G11B10F` 做 Storage Texture、禁止 3 分量格式** → 浮点色彩存储一律用 **`RGBA16F`**，紧凑单通道/打包数据用 **`R32UI` / `R32F` / `RG32F` / `RG8` / `RGBA8`**。
4. **禁止动态索引大型纹理数组** → Screen Probe Atlas、Radiance Cache Atlas、Tier 2 Brick Atlas 全部使用**单张 2D 或单张 3D 纹理图集**；仅 Tier 1 复用 SDFGI 4 级联时使用已验证的 `WEBGPU_DECLARE_TEXTURE3D_ARRAY8` 宏。
5. **严禁使用 `binding = 120`** → 该编号被 `drivers/webgpu/spirv_preprocess.cpp` 硬编码保留给 Push Constant Ring Buffer。
6. **只使用 Set 0 和 Set 1（最多 Set 2）** → 绝不触碰 Set 3（与 Push Constant Ring Buffer 共享）。
7. **无同步 GPU Readback** → 绝不调用 `buffer_get_data()`，100% GPU-Driven（`DispatchIndirect` + 固定上限池）。
8. **不依赖 Subgroup/Wave Ops** → 所有归约、压缩队列、SH 投影均提供基于 `shared` 内存的标量实现。
9. **仅使用标量 Specialization Constants** → 禁止用 spec constant 定义局部数组长度，保证全部编译为 WGSL `override`。
10. **严格控制单帧 Dispatch 数与常量数组** → 合并轻量 Pass，避免 Shader 内每次循环重建大型 `const` 数组（防 SPIR-V→WGSL 退化）。

---

## 4. 总体系统架构与帧级执行流水线（Frame Graph）

### 4.1 全局架构图

```mermaid
flowchart TB
    subgraph Inputs["Forward+ Depth Prepass & 历史帧输入"]
        D["Depth (Reverse-Z D32F)"]
        NR["NormalRoughness (RGBA8/RGBA16F)<br/>含 is_dynamic 位"]
        PrevC["PrevSceneColor (RGBA16F)"]
        PrevD["PrevDepth (R32F)"]
        Shad["Directional CSM & Shadow Atlas"]
        Sky["Sky Radiance Octmap"]
    end

    subgraph P0["Pass 0: 双通道 Hi-Z 金字塔"]
        HiZ["ayionphos_hiz_downsample.glsl<br/>Closest(max) + Furthest(min) RG32F"]
    end

    subgraph P1["Pass 1: 近场微观细节"]
        SRAO["ayionphos_short_range_ao.glsl<br/>32-bit Bitmask Horizon Search<br/>输出 BentNormal+AO (R32UI) + ShortGI (RGBA16F)"]
    end

    subgraph P2["Pass 2: Screen Probe 布局 (GPU-Driven)"]
        P2A["Uniform Placement (16x16 / 8x8)"]
        P2B["Adaptive Mark & Spawn (SSBO Atomic)"]
        P2C["Radiance Cache Mark (SSBO Atomic)"]
    end

    subgraph P3["Pass 3: 分层混合追踪"]
        P3A["ayionphos_screen_trace.glsl<br/>Hi-Z Screen Trace + Vignette + PrevDepth校验"]
        P3B["ayionphos_compact_traces.glsl<br/>Shared Memory 压缩未命中射线 + IndirectArgs"]
        P3C["ayionphos_world_trace.glsl (DispatchIndirect)<br/>Tier1 LiveClipmap / Tier2 BakedBrick / Hybrid<br/>+ Radiance Cache 截断查表"]
    end

    subgraph P4["Pass 4: 滤波、上采样与时空降噪"]
        P4A["ayionphos_probe_filter.glsl<br/>角度保护 3x3/12 邻域空间滤波 + Probe时间滤波"]
        P4B["ayionphos_probe_to_sh.glsl<br/>8x8 Octa -> L2 SH + 1px Border Octa Atlas"]
        P4C["ayionphos_integrate.glsl<br/>Plane-Weighting + BentNormal调制 + Rough Specular"]
        P4D["ayionphos_glossy_reflect.glsl (可选)<br/>Roughness < 0.4 单射线镜面追踪 + 反射降噪"]
        P4E["ayionphos_temporal_denoise.glsl<br/>静态矩阵重投影 + 动态FastUpdate + 3x3夹逼"]
    end

    subgraph World["异步/分帧更新的世界场与无限反弹环"]
        RC["ayionphos_radiance_cache.glsl<br/>每帧更新 1024 活跃世界探针 (2D RGBA16F Atlas)"]
        WDL["ayionphos_world_direct_light.glsl<br/>真实 CSM ShadowMap + 精确SDF阴影 + RC回注(无限反弹)"]
        T1["Tier 1: Live 4-Cascade Clipmap<br/>(零烘焙增量体素化 + 6向各向异性)"]
        T2["Tier 2: Baked Sparse 4x4x4 Brick Atlas<br/>(离线静态几何 + 6向精确表面 + 窄带SDF)"]
    end

    D --> HiZ
    D --> SRAO
    NR --> SRAO
    PrevC --> SRAO
    PrevD --> SRAO

    D --> P2A --> P2B --> P2C
    NR --> P2A

    HiZ --> P3A
    PrevC --> P3A
    PrevD --> P3A
    P2B --> P3A --> P3B --> P3C

    P2C --> RC
    Shad --> WDL
    RC --> WDL
    WDL --> T1
    WDL --> T2
    T1 -. "Live / Hybrid外围" .-> P3C
    T2 -. "Baked / Hybrid室内" .-> P3C
    RC --> P3C
    Sky --> P3C

    P3C --> P4A --> P4B --> P4C --> P4E
    SRAO --> P4C
    P4C --> P4D --> P4E
    P4E --> Out["RenderBuffersGI::<br/>ambient_buffer & reflection_buffer"]
```

### 4.2 单帧精确执行时序（Render Forward Clustered 内）

在 `RenderForwardClustered::_pre_opaque_render()` 中：
1. **Shadow Pass 执行完毕并结束**（确保 `directional_shadow` 深度图已可读，不阻塞 WebGPU 单 Encoder 合并）。
2. **`AyionphosGI::update_world_scene()`**：
   - **Tier 1 / Hybrid**：推进 1 片实时 Clipmap 滚动体素化（若相机移动，复用升级后的 SDFGI 增量体素化器，严格限额 ≤ 1 级联/帧）。
   - **Tier 1 & Tier 2**：调度 `ayionphos_world_direct_light.glsl`（分帧更新局部活跃体素或 Brick 直接光 + 注入上一帧 Radiance Cache 实现无限反弹）。
   - 调度 `ayionphos_radiance_cache.glsl`（标记清理 + 分配 + 分帧追踪 1024 个世界探针 + 写入 1px Octa Border）。
3. **`AyionphosGI::process()`**（全在同一个 Compute Command List 内连续 Dispatch）：
   - `Dispatch 1~2`：生成 Closest/Furthest Hi-Z（Mip 0..5）。
   - `Dispatch 3`：`Short-Range Bent Normal + AO + Short-Range GI`（半分辨率）。
   - `Dispatch 4`：`Uniform Screen Probe Placement` + 清零 Adaptive 计数器与 Compact 计数器。
   - `Dispatch 5`：`Adaptive Screen Probe Mark & Spawn`（4×4 检测并原子写入 Adaptive 探针）。
   - `Dispatch 6`：`SetupIndirectArgs`（填充 Adaptive Trace 与 Radiance Cache Mark 参数）。
   - `Dispatch 7`：`Screen Probe Hi-Z Screen Trace`（所有活跃探针 × 64 射线）。
   - `Dispatch 8`：`Compact Unhit Traces + Setup World Trace IndirectArgs`。
   - `Dispatch 9`：`World Scene Trace`（`DispatchIndirect`，仅追踪未命中射线 + Radiance Cache 查表 + Sky 回退）。
   - `Dispatch 10`：`Screen Probe Spatial Filter`（1 Pass，可选高质量 2 Pass Ping-Pong）。
   - `Dispatch 11`：`Convert Probe Octa to L2 SH + Copy Border`（供漫反射与粗糙反射硬件双线性采样）。
   - `Dispatch 12`：`Full-Res Screen Probe Integrate`（Plane-Weighting + Bent Normal 调制 + Rough Specular）。
   - `Dispatch 13`（可选）：`Glossy Specular Trace & Resolve`（针对 `roughness < 0.4` 像素，半分辨率单射线混合追踪）。
   - `Dispatch 14`：`Temporal Reprojection Denoise`（Ping-Pong 写入新历史，同时输出到 `ambient_buffer` 和 `reflection_buffer`）。
4. **Opaque Color Pass 结束后**：
   - 将当前帧 Depth 拷贝/保存到 `prev_depth_buffer`，复用 `ss_effects` 已有的 `last_frame_buffer`（上一帧 HDR Color）供下一帧读取。

---

## 5. C++ 类架构与模块接口设计

### 5.1 目录与文件布局

```text
servers/rendering/renderer_rd/
├── environment/
│   ├── ayionphos_gi.h                  # 核心调度器 AyionphosGI + RenderBuffersAyionphosGI
│   ├── ayionphos_gi.cpp
│   ├── ayionphos_gi_radiance_cache.h   # World Radiance Cache 稀疏探针池管理
│   ├── ayionphos_gi_radiance_cache.cpp
│   ├── ayionphos_gi_world_live.h       # Tier 1: 全实时无烘焙 Live Clipmap 后端
│   ├── ayionphos_gi_world_live.cpp
│   ├── ayionphos_gi_world_baked.h      # Tier 2: 半烘焙 Sparse 6-Face Aniso-Brick 运行时后端
│   └── ayionphos_gi_world_baked.cpp
├── shaders/environment/ayionphos_gi/
│   ├── ayionphos_common_inc.glsl       # UBO 布局、位打包、Octahedron、SH、BlueNoise、坐标重建
│   ├── ayionphos_hiz_downsample.glsl   # Closest + Furthest 双通道 Hi-Z（含奇偶宽高处理）
│   ├── ayionphos_short_range_ao.glsl   # 32-bit Bitmask Horizon Bent Normal + AO + Short GI
│   ├── ayionphos_probe_placement.glsl  # Uniform + Adaptive Probe 放置与 IndirectArgs
│   ├── ayionphos_screen_trace.glsl     # Stackless Hi-Z 屏幕追踪 + Vignette + 历史深度验证
│   ├── ayionphos_compact_traces.glsl   # 纯 Shared Memory 未命中射线压缩队列
│   ├── ayionphos_world_trace.glsl      # Tier 1 / Tier 2 / Hybrid 世界场接力追踪 + RC 查表
│   ├── ayionphos_probe_filter.glsl     # 角度保护空间滤波 + 探针时间滤波
│   ├── ayionphos_probe_to_sh.glsl      # 8x8 Octa -> L2 SH 投影 + 带 1px Border 八面体复制
│   ├── ayionphos_integrate.glsl        # Plane-Weighting 上采样 + BentNormal + Rough Specular
│   ├── ayionphos_glossy_reflect.glsl   # 低粗糙度镜面单射线追踪 + 时空反射降噪
│   ├── ayionphos_temporal_denoise.glsl # 静态矩阵重投影 + 动态 Fast Update + 3x3 邻域夹逼
│   ├── ayionphos_radiance_cache.glsl   # RC 标记、池回收/分配、世界追踪、Mip/Border 更新
│   ├── ayionphos_world_direct_light.glsl # Tier 1/Tier 2 世界场实时直接光(CSM+SDF)与无限反弹注入
│   └── ayionphos_debug.glsl            # 编辑器多模式可视化调试
scene/
├── 3d/
│   ├── ayionphos_gi_volume.h           # Tier 2 半烘焙区域节点 (继承 VisualInstance3D)
│   └── ayionphos_gi_volume.cpp         # 离线保守体素化 + 精确欧氏窄带 SDF + Brick Atlas 打包烘焙器
└── resources/
    ├── ayionphos_gi_data.h             # Tier 2 序列化资源 (.res/.aygi)
    └── ayionphos_gi_data.cpp
```

### 5.2 核心 C++ 类图与关键职责

```mermaid
classDiagram
    class RendererSceneRenderRD {
        +GI gi
        +AyionphosGI ayionphos_gi
    }

    class AyionphosGI {
        -AyionphosGIShaders shaders
        -AyionphosGIWorldLive world_live
        -AyionphosGIWorldBaked world_baked
        -RID blue_noise_tex
        +init()
        +free()
        +volume_allocate() RID
        +volume_allocate_data(RID, AyionphosBrickBakeData)
        +update_world_scene(RenderDataRD*, Ref~RenderSceneBuffersRD~)
        +process(Ref~RenderSceneBuffersRD~, RenderDataRD*, RID ambient_out, RID refl_out)
        +debug_draw(RenderDataRD*, DebugMode)
    }

    class RenderBuffersAyionphosGI {
        <<RenderBufferCustomDataRD>>
        +Size2i internal_size
        +uint32_t frame_index
        +uint32_t ping_pong
        +Transform3D prev_cam_transform
        +Projection prev_cam_projection
        +float prev_exposure_normalization
        +RID hiz_texture
        +RID hiz_mip_views[8]
        +RID short_range_ao_tex
        +RID short_range_gi_tex
        +RID probe_depth_tex[2]
        +RID probe_normal_tex
        +RID probe_world_pos_tex[2]
        +RID probe_radiance_tex[2]
        +RID probe_hit_dist_tex
        +RID probe_sh_l0_tex
        +RID probe_sh_l1_tex[3]
        +RID probe_octa_border_tex
        +RID trace_radiance_tex
        +RID trace_hit_tex
        +RID diffuse_history_tex[2]
        +RID specular_history_tex[2]
        +RID history_meta_tex[2]
        +RID prev_depth_tex
        +RID adaptive_probe_buf
        +RID compacted_trace_buf
        +RID indirect_args_buf
        +RID frame_ubo
        +AyionphosRadianceCacheState rc_state
        +ensure_buffers(Size2i, QualityPreset)
        +reset_history()
        +free_data()
    }

    class AyionphosGIWorldLive {
        +uint32_t cascade_count
        +LiveCascade cascades[4]
        +update_scrolling(Vector3 cam_pos, RenderDataRD*)
        +voxelize_dirty_regions(RenderDataRD*)
        +compute_direct_lighting(RenderDataRD*, RID rc_atlas)
    }

    class AyionphosGIWorldBaked {
        +RID_Owner~BakedVolume~ volume_owner
        +struct BakedVolume
        +update_active_volumes(PagedArray~RID~)
        +compute_direct_lighting(RenderDataRD*, RID rc_atlas)
    }

    class AyionphosGIVolume {
        <<VisualInstance3D>>
        +Vector3 size
        +float target_voxel_size
        +uint32_t memory_budget_mb
        +Ref~AyionphosGIData~ data
        +bake(Node* root)
    }

    RendererSceneRenderRD --> AyionphosGI
    AyionphosGI --> RenderBuffersAyionphosGI : per-viewport state
    AyionphosGI --> AyionphosGIWorldLive : Tier 1
    AyionphosGI --> AyionphosGIWorldBaked : Tier 2
    AyionphosGIVolume --> AyionphosGIWorldBaked : uploads RID data
```

### 5.3 `Environment` 与 `RenderingServer` 暴露接口

在 `scene/resources/environment.h` 与 `servers/rendering/rendering_server.h` 中新增：

```cpp
enum AyionphosGIMode {
    AYIONPHOS_GI_MODE_LIVE = 0,       // Tier 1: 全实时无烘焙（Live Clipmap）
    AYIONPHOS_GI_MODE_SEMI_BAKED = 1, // Tier 2: 半烘焙高质（Sparse Aniso-Brick）
    AYIONPHOS_GI_MODE_HYBRID = 2,     // 混合: Volume 内走 Tier 2，外部无缝回退 Tier 1
};

enum AyionphosGIQuality {
    AYIONPHOS_GI_QUALITY_WEB_LOW = 0,     // 16x16 tile, 6x6 rays, half-res integrate
    AYIONPHOS_GI_QUALITY_WEB_MEDIUM = 1,  // 16x16 tile, 8x8 rays, full-res integrate
    AYIONPHOS_GI_QUALITY_HIGH = 2,        // 12x12 or 8x8 tile, 8x8 rays, glossy enabled
    AYIONPHOS_GI_QUALITY_EPIC = 3,        // 8x8 tile, 8x8 rays, 2-pass filter, full glossy
};

enum AyionphosGIDebugMode {
    AYIONPHOS_DEBUG_NONE = 0,
    AYIONPHOS_DEBUG_DIFFUSE_INDIRECT,
    AYIONPHOS_DEBUG_SPECULAR_INDIRECT,
    AYIONPHOS_DEBUG_SHORT_RANGE_BENT_NORMAL,
    AYIONPHOS_DEBUG_SCREEN_PROBES,
    AYIONPHOS_DEBUG_TRACE_SOURCES, // 红=ScreenTrace, 绿=Tier2 Brick, 蓝=Tier1 Live, 黄=RadianceCache, 青=Sky
    AYIONPHOS_DEBUG_WORLD_SURFACE,
    AYIONPHOS_DEBUG_RADIANCE_CACHE,
};
```

`Environment` 新增参数（全部支持实时调整，无需重启）：
- `bool ayionphos_gi_enabled = false`
- `AyionphosGIMode ayionphos_gi_mode = AYIONPHOS_GI_MODE_HYBRID`
- `float ayionphos_gi_energy = 1.0f`
- `float ayionphos_gi_bounce_feedback = 0.85f`（无限反弹阻尼系数，严格 `< 0.95` 防能量发散）
- `float ayionphos_gi_short_range_ao_strength = 1.0f`
- `float ayionphos_gi_short_range_gi_strength = 1.0f`
- `float ayionphos_gi_max_trace_distance = 64.0f`
- `float ayionphos_gi_sky_leaking = 0.0f`（微弱天空渗入保底，参考 UE `SkylightLeaking`）
- `float ayionphos_gi_max_roughness_glossy = 0.4f`
- `bool ayionphos_gi_use_radiance_cache = true`

---

## 6. GPU 资源规格总表（WebGPU 100% 合规）

> 所有纹理格式均已对照 `drivers/webgpu/pixel_formats_webgpu.h` 验证为 WebGPU Core 支持格式；所有可写纹理均标注 `STORAGE_BIT | SAMPLING_BIT`，严禁在同一 Dispatch 中同时读写同一张非 `r32` 纹理。

### 6.1 前端 Per-Viewport 纹理与缓冲（`1920×1080`，`16×16` Tile → Uniform 120×68 = 8,160 Probes，Adaptive 上限 4,096 Probes → Atlas 宽度 128 × 高度 96 = 12,288 Probes）

| 资源名称 | 类型 | 精确 Format | 尺寸 (1080p) | 双缓冲 | 用途与编码说明 | 显存 |
|---|---|---|---|---|---|---|
| `hiz_texture` | `Tex2D` (6 Mips) | `R32G32_SFLOAT` | `960×540` (+Mips) | 否 | `R = Closest(max)`, `G = Furthest(min)` | ~5.5 MB |
| `prev_depth_tex` | `Tex2D` | `R32_SFLOAT` | `1920×1080` | 否 | 上一帧完整深度，用于 Screen Trace 深度校验与静态重投影 | 8.3 MB |
| `short_range_ao_tex` | `Tex2D` | `R32_UINT` | `960×540` | 否 | 打包 `BentNormal (11+11+10 bit)`，模长即 `AO` | 2.1 MB |
| `short_range_gi_tex` | `Tex2D` | `R16G16B16A16_SFLOAT` | `960×540` | 否 | 近场 32-bit Horizon 直接一次反弹 RGB | 4.1 MB |
| `probe_depth_tex[2]` | `Tex2D` ×2 | `R32_SFLOAT` | `128×96` | Ping-Pong | 探针线性深度（负值表示无效天空像素） | 0.1 MB |
| `probe_normal_tex` | `Tex2D` | `R8G8_UNORM` | `128×96` | 否 | 八面体编码世界法线 | 0.02 MB |
| `probe_world_pos_tex[2]` | `Tex2D` ×2 | `R32G32B32A32_SFLOAT` | `128×96` | Ping-Pong | `xyz = WorldPos`, `w = packed(speed, is_dynamic)` | 0.4 MB |
| `trace_radiance_tex` | `Tex2D` | `R16G16B16A16_SFLOAT` | `1024×768` (`128*8 × 96*8`) | 否 | 每探针 8×8 射线追踪辐射度 `rgb` + `a=valid` | 6.3 MB |
| `trace_hit_tex` | `Tex2D` | `R32_UINT` | `1024×768` | 否 | `EncodeProbeRayDistance(dist, bHit, bMoving, bRC)` | 3.1 MB |
| `probe_radiance_tex[2]` | `Tex2D` ×2 | `R16G16B16A16_SFLOAT` | `1024×768` | Ping-Pong | 滤波后探针八面体辐射度（`[0]/[1]` 跨帧与空间滤波乒乓） | 12.6 MB |
| `probe_sh_l0_tex` | `Tex2D` | `R16G16B16A16_SFLOAT` | `128×96` | 否 | L2 SH 常数项 `L00.rgb` + `a = avg_moving` | 0.1 MB |
| `probe_sh_l1_tex[3]` | `Tex2D` ×3 | `R16G16B16A16_SFLOAT` | `128×96` | 否 | 紧凑 L1/L2 方向系数（`R/G/B` 各 4 系数） | 0.3 MB |
| `probe_octa_border_tex` | `Tex2D` | `R16G16B16A16_SFLOAT` | `1280×960` (`128*10 × 96*10`) | 否 | 带 1px Octahedral Wrap Border 的辐射度，供 Rough Specular 硬件双线性采样 | 9.8 MB |
| `diffuse_history_tex[2]` | `Tex2D` ×2 | `R16G16B16A16_SFLOAT` | `1920×1080` | Ping-Pong | 全屏漫反射间接光历史（`a = history_frames_norm`） | 33.2 MB * |
| `specular_history_tex[2]` | `Tex2D` ×2 | `R16G16B16A16_SFLOAT` | `1920×1080` | Ping-Pong | 全屏间接镜面反射历史（`a = fast_update_factor`） | 33.2 MB * |
| `adaptive_probe_buf` | `SSBO` | `uint[]` | 4,096 × 4B + TileHeader | 否 | `AdaptiveCount` + `AdaptiveScreenPos[]` + 每 Tile 列表 | 0.3 MB |
| `compacted_trace_buf` | `SSBO` | `uint[]` | 12,288 × 64 × 4B | 否 | 未命中射线压缩队列（`CompactedCount` + `PackedRay[]`） | 3.1 MB |
| `indirect_args_buf` | `SSBO` (`INDIRECT_BIT`) | `uint[16]` | 64 Bytes | 否 | 4 组 `(gx, gy, gz, pad)` 供 Adaptive / WorldTrace / RC 使用 | <1 KB |

> \* **WebGPU 显存瘦身选项**：在 `WEB_LOW` / `WEB_MEDIUM` 预设下，`diffuse_history_tex` 与 `specular_history_tex` 可降为半分辨率（`960×540`），前端显存直接从 ~118 MB 暴降到 **~46 MB**，同时带宽减半！

### 6.2 World Radiance Cache 资源（单张 2D Atlas + 单张 Indirection 3D Texture）

| 资源名称 | 类型 | Format | 尺寸 | 说明 | 显存 |
|---|---|---|---|---|---|
| `rc_indirection_tex` | `Tex3D` | `R32_UINT` | `(16 * 4) × 16 × 16` | 4 级 Clipmap 横向拼在 X 轴（单张 Tex3D！），存 `ProbePoolIndex` (`0xFFFFFFFF` = 未分配) | 64 KB |
| `rc_radiance_atlas[2]` | `Tex2D` ×2 | `R16G16B16A16_SFLOAT` | `1280×1280` (128×128 探针 × 10×10 带边界) | `rgb = Radiance`, `a = SkyVisibility`，支持 **16,384 个活跃世界探针** | 26.2 MB (Web 预设 1024×512 = 5,120 探针仅 **8 MB**) |
| `rc_depth_atlas` | `Tex2D` | `R16_UINT` | `1024×1024` (8×8 无边界) | `EncodeProbeDepth(hit_dist, bFrontface, bTwoSided)` | 2.1 MB |
| `rc_probe_meta_buf` | `SSBO` | `struct RCProbeMeta[]` | 16,384 × 32B | `world_pos_offset`, `clipmap_coord`, `last_used_frame`, `last_updated_frame` | 0.5 MB |
| `rc_free_list_buf` | `SSBO` | `uint[]` | 16,384 × 4B + counters | GPU-Driven 探针分配队列与每帧待更新列表（`UpdateQueue[2048]`） | 0.1 MB |

---

## 7. Shader 统一内存布局与 Pass 级精确规格

### 7.1 核心 UBO：`AyionphosFrameData`（`ayionphos_common_inc.glsl`，`std140` 严格 16 字节对齐）

所有 `ayionphos_*.glsl` 均固定将此 UBO 绑定在 **`set = 0, binding = 0`**：

```glsl
layout(set = 0, binding = 0, std140) uniform AyionphosFrameData {
	mat4 view_to_world;             // 当前帧相机 View -> World (cam_transform)
	mat4 world_to_view;             // 当前帧 World -> View
	mat4 inv_projection;            // 当前帧 Clip -> View (兼容 Reverse-Z & 正交/透视)
	mat4 projection;                // 当前帧 View -> Clip
	mat4 world_to_clip;             // 当前帧 World -> Clip
	mat4 prev_world_to_clip;        // 上一帧 World -> Clip (用于无 Velocity 静态精确重投影)

	vec4 camera_position;           // xyz = WorldPos, w = exposure_normalization
	vec4 prev_camera_position;      // xyz = PrevWorldPos, w = prev_exposure_to_current

	ivec2 screen_size;              // 全屏像素尺寸
	ivec2 hiz_size;                 // Hi-Z Mip 0 尺寸 (ceil(screen_size / 2))

	vec2 inv_screen_size;           // 1.0 / screen_size
	vec2 inv_hiz_size;              // 1.0 / hiz_size

	vec2 hiz_uv_scale;              // screen_size / (hiz_size * 2.0) —— 精确处理非 2 次幂对齐
	ivec2 probe_grid_size;          // Uniform Screen Probe 网格数 (ceil(screen_size / downsample_factor))

	ivec2 probe_atlas_size;         // Probe Atlas 总尺寸 (width = probe_grid_size.x, height = grid.y + adaptive_rows)
	uint probe_downsample_factor;   // 16 (Web) 或 8 (Desktop High)
	uint probe_trace_res;           // 8 (8x8=64 rays) 或 6 (6x6=36 rays)

	uint num_uniform_probes;        // probe_grid_size.x * probe_grid_size.y
	uint max_adaptive_probes;       // Adaptive 区域最大容量
	uint frame_index;               // 递增帧号 (用于 BlueNoise / Halton 抖动)
	uint gi_mode;                   // 0=Live, 1=SemiBaked, 2=Hybrid

	float energy;                   // GI 强度乘数
	float bounce_feedback;          // 无限反弹衰减系数 (0.85)
	float short_range_ao_strength;
	float short_range_gi_strength;

	float max_screen_trace_dist;    // 默认 8.0m
	float max_world_trace_dist;     // 默认 64.0m
	float relative_depth_thickness; // 默认 0.05
	float sky_leaking;              // 默认 0.0

	float max_roughness_glossy;     // 默认 0.4
	float z_near;
	float z_far;
	uint flags;                     // bit0: use_rc, bit1: orthogonal, bit2: reset_history, bit3: half_res_integrate
}
ay_frame;
```

### 7.2 全部 12 个 Compute Shader 的 Binding 分配与算法规格

> **安全红线自检**：以下所有 Shader 仅使用 `set = 0`（binding 0..19）和 `set = 1`（binding 0..7），**全部远离 `binding 120` 和 `set = 3`**。

#### 1. `ayionphos_hiz_downsample.glsl`
- **Workgroup**：`8×8×1`
- **Bindings (`set = 0`)**：`b1` `texture2D src_depth`、`b2` `sampler point_sampler`、`b3` `writeonly image2D dst_hiz` (`rg32f`)
- **Specialization Constants**：`sc_is_mip0 (bool)`、`sc_odd_width (bool)`、`sc_odd_height (bool)`
- **逻辑**：Mip 0 从全分辨率 `depth_buffer` 读 2×2（奇宽高补读第 3 行/列），输出 `vec2(max_d, min_d)`；后续 Mip 读上一级 `rg32f`，输出 `vec2(max(r), min(g))`。

#### 2. `ayionphos_short_range_ao.glsl`
- **Workgroup**：`8×8×1`（半分辨率 `hiz_size`）
- **Bindings (`set = 0`)**：`b0` UBO、`b1` `depth_buffer`、`b2` `normal_roughness_buffer`、`b3` `hiz_texture`、`b4` `prev_scene_color`、`b5` `prev_depth_tex`、`b6` `linear_sampler`、`b7` `point_sampler`、`b8` `writeonly uimage2D dst_bent_ao` (`r32ui`)、`b9` `writeonly image2D dst_short_gi` (`rgba16f`)
- **核心算法**（复刻 UE 5.9 `LumenScreenSpaceBentNormal.usf`）：
  - 用 Blue Noise 生成 2~3 个随机屏幕切片方向 `slice_dir`，每方向正反 4~6 步沿平方递增半径步进。
  - 利用 `Furthest Depth` 构造 `min_horizon` / `max_horizon`（含物理厚度上限，防前景薄物体错误遮挡背景），置位 32-bit `uint occluded_mask`。
  - 遍历 32 个扇区积分得出未遮挡平均方向 **`bent_normal`** 与 **`ao = 1.0 - bitCount(occluded_mask) / 32.0`**，用 `11-11-10 bit` 打包写入 `dst_bent_ao`。
  - 对首次产生新遮挡的扇区采样 `prev_scene_color`（经 `prev_world_to_clip` + `prev_depth_tex` 校验 + `max_ray_intensity` 防 Firefly 钳制），累积写入 `dst_short_gi`。

#### 3. `ayionphos_probe_placement.glsl`（3 个 Entry Mode：`MODE_UNIFORM` / `MODE_ADAPTIVE_MARK_SPAWN` / `MODE_SETUP_INDIRECT`）
- **Workgroup**：`8×8×1`
- **Bindings (`set = 0`)**：`b0` UBO、`b1` `depth_buffer`、`b2` `normal_roughness_buffer`、`b3` `point_sampler`、`b4` `writeonly image2D dst_probe_depth`、`b5` `writeonly image2D dst_probe_normal`、`b6` `writeonly image2D dst_probe_world_pos`、`b7` `std430 buffer AdaptiveProbeBuf`、`b8` `std430 buffer IndirectArgsBuf`、`b9` `std430 buffer RCMarkBuf`
- **关键细节**：
  - `MODE_UNIFORM`：按 `Hammersley(frame_index % 8)` 抖动取 Tile 内像素；若抖动点命中天空，在 Tile 内按 2×2 十字快速 fallback 找一个有效几何像素（避免建筑边缘整个 Tile 报废）。同时将有效探针所在的 Radiance Cache 槽位在 `RCMarkBuf` 中 `atomicMax(last_used_frame, frame_index)`。
  - `MODE_ADAPTIVE_MARK_SPAWN`：按 `downsample_factor / 2`（例如每 8×8 或 4×4 像素）检测切平面权重 `sum(plane_weight)`，低于 `0.05` 时调用 `atomicAdd(adaptive_count, 1)` 分配 Adaptive 探针（上限 `max_adaptive_probes`），写入 Atlas 下半部并登记到对应 Tile 的固定 4 槽链表中。

#### 4. `ayionphos_screen_trace.glsl`
- **Workgroup**：`8×8×1`（每个 Workgroup 恰好负责 1 个 Screen Probe 的 8×8 条射线！）
- **Bindings (`set = 0`)**：`b0` UBO、`b1` `depth_buffer`、`b2` `hiz_texture`、`b3` `prev_scene_color`、`b4` `prev_depth_tex`、`b5` `probe_depth`、`b6` `probe_normal`、`b7` `probe_world_pos`、`b8` `point_sampler`、`b9` `linear_sampler`、`b10` `writeonly image2D dst_trace_radiance`、`b11` `writeonly uimage2D dst_trace_hit`、`b12` `std430 readonly AdaptiveProbeBuf`、`b13` `std140 RCClipmapUBO`
- **核心逻辑**：
  - 按 `EquiAreaSphericalMapping` + 逐帧 Blue Noise 抖动生成世界方向 `ray_dir`；剔除探针背面方向（`dot(ray_dir, probe_normal) <= -0.05` 直接标记无效跳过）。
  - 若开启 Radiance Cache，先算 `trace_dist = min(max_screen_trace_dist, rc_min_trace_dist_before_interp)`。
  - 执行 Reverse-Z **Stackless Hi-Z Traversal**（`ApplyScreenSpaceRayBias` + `StepOutOfCurrentTile` + `LastAboveSurfaceTime` + `2-step Thickness Certainty Check`）。
  - 命中后校验 **屏幕 Vignette 抖动** 与 **上一帧深度一致性**，通过则读取 `prev_scene_color * prev_exposure_to_current` 并钳制 Firefly（`MaxRayIntensity`），编码写入 `dst_trace_radiance` 和 `dst_trace_hit`。

#### 5. `ayionphos_compact_traces.glsl`
- **Workgroup**：`8×8×1`
- **纯 Shared Memory 压缩**（无 Subgroup 依赖）：读取 `trace_hit`，将 `!bHit && !bReachedRadianceCache` 的射线压入 `shared uint local_rays[64]`，线程 0 做一次全局 `atomicAdd(compacted_count, local_count)`，再批量写入 `CompactedTraceBuf`。随后单线程写入 `IndirectArgsBuf` 供 World Trace 调用。

#### 6. `ayionphos_world_trace.glsl`（`DispatchIndirect`，Workgroup `64×1×1`）
- **Specialization / Mode Defines**：`TIER_LIVE_CLIPMAP` / `TIER_BAKED_BRICK` / `TIER_HYBRID`
- **核心逻辑**：
  - 从 `CompactedTraceBuf` 解包 `(probe_idx, texel_xy)`，读取屏幕追踪遗留的 `last_visible_t`。
  - 计算 **Pullback 起点**：`t_start = max(min_world_t, last_visible_t - surface_bias * 2.0)`，原点沿 `probe_normal * normal_bias` 微移。
  - **追踪路径**：
    - `TIER_HYBRID`：若射线在活跃 `AyionphosGIVolume` AABB 内，优先步进 **Tier 2 Sparse 4×4×4 Brick SDF**，命中即采样 **6 方向精确 Brick 辐射度**；离开 Volume 后无缝切换 **Tier 1 Live Clipmap SDF** 并采样 **6 方向各向异性体素**。
    - 超出 `rc_min_trace_dist` 仍未命中 → 直接调用 `sample_radiance_cache_stochastic_parallax(...)` 获取远场多反弹辐射度 + 独立 `SkyVisibility` 实时混合当前 `sky_irradiance`！
    - 彻底未命中且超出世界场范围 → 采样 `sky_irradiance` 八面体贴图。

#### 7. `ayionphos_probe_filter.glsl` & `ayionphos_probe_to_sh.glsl`
- **Spatial Filter**：对每个探针的 8×8 八面体逐 texel 收集 4 邻域（当 `moving` 或 `disoccluded` 时扩为 12 邻域），权重 `w = plane_weight * angle_weight(min(neighbor_hit_dist, my_hit_dist))`。
- **Probe Temporal Filter**：用 `prev_world_to_clip` 找上一帧相邻 2×2 Screen Probe，按平面距离校验后做轻度历史混合（权重 `0.4 ~ 0.6`）。
- **SH & Border Conversion**：每个 Workgroup (`8×8×1`) 处理 1 个探针，用纯 Shared Memory 归约计算 **L2 球谐系数**（写入 `probe_sh_l0_tex` + `probe_sh_l1_tex[0..2]`），并同步将 8×8 八面体复制并执行 **Octahedral Border Wrapping** 写入 `10×10` 的 `probe_octa_border_tex`。

#### 8. `ayionphos_integrate.glsl`（全屏上采样 + Rough Specular）
- **Workgroup**：`8×8×1`（全分辨率，Web Low 模式支持半分辨率）
- **核心公式**：
  1. 读取当前像素的 `depth`、`normal`、`roughness`、`is_dynamic`，以及半分辨率双边上采样后的 **`bent_normal`、`short_ao`、`short_gi`**。
  2. 收集周围 4 个 Uniform Probe（加当前 Tile 最多 4 个 Adaptive Probe），计算 **Plane-Weighting** 权重 `w_i = bilinear_i * exp2(-k * (plane_dist_i / linear_depth)^2) * max(0.01, dot(normal, probe_normal_i))`（附带 Fallback 权重防极端孤立像素权重全为 0）。
  3. **漫反射间接光**：
     ```glsl
     vec3 diffuse_sh = evaluate_sh_l2(interp_sh, bent_normal);
     // 用 bent_normal 方向评估 + short_ao 能量调制，再叠加近场像素级色溢 short_gi
     vec3 diffuse_indirect = diffuse_sh * mix(1.0, short_ao, ay_frame.short_range_ao_strength)
                           + short_gi * ay_frame.short_range_gi_strength;
     ```
  4. **粗糙间接反射（`roughness >= max_roughness_glossy`）**：按反射向量 `R = reflect(-V, normal)` 采样插值后的 `probe_octa_border_tex`（带 roughness 对应的模糊权重）。

#### 9. `ayionphos_glossy_reflect.glsl`（中低粗糙度 `roughness < 0.4` 镜面反射）
- **Workgroup**：`8×8×1`（半分辨率，按 Tile 跳过全粗糙区域）
- 发射 1 条按 **VNDF GGX 重要性采样**（Blue Noise 抖动 + UE 5.9 `ApplyLumenReflectionsSmoothBias`）的反射射线，直接复用 `ayionphos_screen_trace` 与 `ayionphos_world_trace` 同一套函数库！
- 与 `ayionphos_integrate` 的 Rough Specular 按 `LumenCombineReflectionsAlpha(roughness)` 平滑混合，彻底告别马赛克方块反射。

#### 10. `ayionphos_temporal_denoise.glsl`（全屏最终时空降噪与输出）
- **Workgroup**：`8×8×1`
- **重投影与防拖影逻辑**：
  1. 用 `prev_world_to_clip * vec4(world_pos, 1.0)` 计算 `prev_uv` 与期望深度 `expected_prev_depth`。
  2. 读取 `prev_depth_tex`，检查相对平面距离；若越界、`reset_history` 置位或深度突变 → `history_valid = false`。
  3. 计算当前帧 3×3 邻域的均值 `mu` 与标准差 `sigma`，将历史颜色做 **Variance Clipping**（`[mu - gamma*sigma, mu + gamma*sigma]`）。
  4. **自适应混合权重**：
     - 静态稳定区域：`alpha = max(1.0 / 16.0, 1.0 / (history_frames + 1.0))`（`~0.06` 新帧权重，画面如丝般顺滑）。
     - `is_dynamic == true` 或 `probe_moving > 0.05`：**Fast Update Mode**，`alpha` 自动抬升至 `0.25 ~ 0.45`，杜绝动态物体拖影。
  5. 最终写入 `diffuse_history_tex[curr]` / `specular_history_tex[curr]`，并乘以 `ay_frame.energy` 直接写入 **`RenderBuffersGI::ambient_buffer`** 和 **`reflection_buffer`**！

---

## 8. 双档次世界场后端精确数据结构设计

### 8.1 Tier 1：全实时无烘焙档（`AyionphosGIWorldLive`）

直接继承并进化 Godot 4.8 现有的 SDFGI Clipmap 底层（已在 WebGPU 上跑通），做出 **4 项决定性改造**：

1. **级联瘦身与精度重配**：
   - WebGPU 默认 **4 级 Clipmap**（`64×64×64` 或 `96×96×96` 每级，Cascade 0 单元尺寸 ~10~12 cm，覆盖近场 6~10m；Cascade 3 覆盖 ~80~120m）。
   - 沿用 `WEBGPU_DECLARE_TEXTURE3D_ARRAY8` 宏（仅占 4 槽，严格避开 binding 120）。
2. **彻底删除低精度 8×8×8 世界探针插值管线**：
   - 省下原 SDFGI `sdfgi_integrate` 和 `occlusion_texture` 的全部显存与算力，全部转投给 `Screen Probe Gather` 和 `World Radiance Cache`。
3. **真实 CSM Shadow Map 直接光注入（消灭夹角死黑的核心！）**：
   - 在 `ayionphos_world_direct_light.glsl` 中，对每个活跃体素（`ProcessVoxel`）：
     - 先将体素世界坐标投影进 **Directional Light CSM Shadow Map**（`LightStorage::directional_shadow_get_texture()`）采样精确阴影！
     - 只有超出 CSM 最大阴影距离的远级联，才退回 SDF Raymarch 算阴影。
     - 这样墙角体素自身直接光 100% 准确，彻底根治原 VoxelGI/SDFGI 夹角体素“先把自己判黑”的顽疾。
4. **6 方向各向异性体素 + Radiance Cache 无限反弹**：
   - 直接光 + 上一帧 `World Radiance Cache` 采样结果按 6 个法线朝向写入 `light_cascades` + `aniso0/aniso1`。
   - `ayionphos_world_trace.glsl` 命中体素时，按 **`-ray_dir` 权重混合 6 个方向分量**，彻底解决薄墙正反面串光！

---

### 8.2 Tier 2：半烘焙高质档（`AyionphosGIWorldBaked` — Sparse 6-Face Aniso-Brick）

为室内建筑、精品关卡和 HTML5 WebGPU 性能极致优化而设计的**两级稀疏砖块表面缓存**：

#### 二进制数据结构（仅烘焙静态几何与材质，不烘焙任何光照！）

```text
Level 0: Indirection Grid (Texture3D, R32_UINT, 典型尺寸 64×32×64)
  ├─ 值 = 0xFFFFFFFF  → 空区域（空气），附带粗网格安全跳步距离（存在独立 R8_UNORM Coarse SDF Tex3D）
  └─ 值 = brick_id    → 映射到 Level 1 Brick Atlas 中的 3D 坐标 (bx, by, bz)

Level 1: Sparse Brick Atlas (每 Brick 内部 4×4×4 体素 + 可选 1-voxel 共享边界 = 5×5×5 或 4×4×4)
  假设显存预算 40 MB → 可容纳约 16,384 个有效表面 Brick (= 1,048,576 个精细表面体素！)
  等效稠密分辨率：256×128×256（仅占原 VoxelGI 同等分辨率显存的 1/6！）

  Atlas A — 精确窄带 SDF (`Texture3D`, R8_SNORM 或 R16_SFLOAT, 线性过滤)
    • 存储离线计算的精确有符号欧氏距离（单位：体素，范围 [-2.0, +4.0] 归一化）
    • Sphere Tracing 命中精度达亚体素级（~1 cm），零楼梯锯齿！

  Atlas B — 6 方向表面静态属性（离线烘焙一次，运行时只读 SSBO 或 2D/3D Atlas）
    struct BrickFaceData {  // 每有效表面体素按 ±X, ±Y, ±Z 存 6 个面（紧凑稀疏列表，仅对表面体素分配！）
        uint albedo_cov;    // RGB565 Albedo + 8-bit 覆盖度/粗糙度 + 8-bit 有效标志
        uint emission_rgbe; // RGB9E5 静态自发光（支持实时调节乘数）
    };
    • 通过 `BrickVoxelToSurfaceIdx` (R32_UINT) 指向紧凑表面数组，空气体素 0 开销！

  Atlas C — 6 方向运行时辐射度（实时更新，每帧仅跑 1 次纯 Compute）
    • `brick_radiance_atlas` (`Texture3D`, RGBA16F，存 3 轴合成主辐射度 + `a=coverage`)
    • `brick_dir_aniso_atlas` (`Texture3D`, RGBA8 + RG8，存 6 方向能量占比权重)
    • 运行时由 `ayionphos_world_direct_light.glsl` 遍历紧凑表面数组：
        1. 查真实 CSM / Omni / Spot Shadow Map（精准阴影，超出范围查离线精确 SDF）
        2. 乘以对应朝向的 `albedo` + `emission`
        3. 采样 `World Radiance Cache` 乘 `bounce_feedback` 叠加（实现无限次反弹！）
        4. 写入 Atlas C 供 `ayionphos_world_trace.glsl` 硬件三线性插值读取！
```

#### 离线烘焙器算法（`AyionphosGIVolume::bake()`）
1. 收集 Volume 内所有 `GI_MODE_STATIC` 静态网格（复用 `VoxelGI::_find_meshes` 模式）。
2. **GPU/CPU 保守光栅化体素化**：沿 X/Y/Z 三正交轴对每个三角形做保守体素化，将片元按其三角形法线投影权重累加到对应体素的 **6 个方向槽（`+X, -X, +Y, -Y, +Z, -Z`）**，保留各自独立的 Albedo、Emission、粗糙度和面覆盖率（彻底解决薄墙正反面不同颜色互串！）。
3. **亚体素精确窄带 SDF 计算**：仅对有几何的 Brick 及其周围 1 圈邻域 Brick 计算点到三角形的精确带符号欧氏距离（用 BVH 加速，10 万三角面在多核 CPU / Compute 上仅需 1~3 秒），空旷区域填入 Coarse SDF 加速大步跳过。
4. **显存预算自动控制**：若有效 Brick 数量超过 `memory_budget_mb` 上限，自动轻微增大 `voxel_size` 重排或给出编辑器提示，确保 WebGPU 端绝不 OOM。

### 8.3 `HYBRID` 模式无缝过渡公式
当处于 `AYIONPHOS_GI_MODE_HYBRID` 时：
- 在 `AyionphosGIVolume` 边界内部 2 个体素以内，`world_trace` 优先走 Tier 2 Brick；
- 射线走出 Volume AABB 时，从离开边界的交点 `t_exit` 处直接接力给 Tier 1 Live Clipmap，过渡权重按边界距做 `smoothstep`，**室内享 4cm 电影级画质、窗外看大世界无断层**！

---

## 9. 关键边界场景与画质保护机制

| 边界场景 | 潜在问题 | AyionphosGI 精确处理方案 |
|---|---|---|
| **双面植被 / 草叶 / 树叶** | 屏幕追踪容易立即自相交，形成暗斑或反馈死循环 | 检测薄叶/双面特征或降低其屏幕追踪厚度系数；背面射线允许穿透并从世界场/Radiance Cache 获取透射间接光（参考 UE 5.9 `bBackfaceRay` 处理）。 |
| **半透明物体（玻璃/水面/粒子）** | Forward+ 中半透明在 Opaque Pass 之后渲染，不写 Depth Prepass | 半透明物体在 `scene_forward_clustered.glsl` 中可直接采样 **World Radiance Cache**（低成本 3D 查表）或回退采样相邻 Screen Probe SH，告别“半透明物体全黑/无 GI”。 |
| **高光萤火虫（Fireflies）** | 极小极亮的自发光灯丝被个别射线命中，导致画面爆闪白点 | 1. 追踪采样 `PrevSceneColor` 与世界场命中时强制施加亮度上限 `MaxRayIntensity`（默认 `16.0`~`32.0` 曝光归一化单位）；<br/>2. Temporal Denoise 采用 Reinhard 感知色调空间进行 3×3 邻域夹逼（参考 Godot `taa_resolve.glsl`）。 |
| **自动曝光变化（Auto Exposure）** | 进出室内外曝光剧变导致 GI 历史缓冲过曝/欠曝闪烁 | UBO 每帧传入 `prev_exposure_to_current = curr_exposure_norm / prev_exposure_norm`，所有读取 `PrevSceneColor`、`Diffuse/Specular History` 与 `RadianceCache` 处统一乘此校正系数。 |
| **相机瞬移 / 切换镜头** | 历史缓冲残留上一镜头残影 | 检测 `length(cam_pos - prev_cam_pos) > teleport_threshold` 或 `dot(cam_fwd, prev_cam_fwd) < 0.2`，自动置位 `FLAG_RESET_HISTORY`，一帧清空历史并启用 Strong Spatial Filter。 |
| **窗口 Resize & 非 2 次幂分辨率** | Hi-Z 边缘错位导致屏幕追踪系统性偏移 | 严格维护 `hiz_uv_scale = screen_size / (hiz_size * 2.0)`（复刻 UE 5.9 `HZBUvFactorAndInvFactor`），且 Hi-Z 降采样包含 `MODE_ODD_WIDTH/HEIGHT` 3×3 覆盖。 |
| **与现有效果的协同/互斥** | 同时开 SSAO/SSIL/VoxelGI/SDFGI 导致能量重复叠加或性能浪费 | • 开启 `AyionphosGI` 时，自动替代 `VoxelGI`/`SDFGI` 写入 `ambient_buffer`/`reflection_buffer`；<br/>• 已内置 Short-Range AO/GI，默认提示/自动抑制重复的 `SSIL`（保留用户显式开关 `SSAO` 叠乘能力）；<br/>• 现有 `ReflectionProbe` 仍可作为极低粗糙度远景天空盒/定制反射叠加层。 |

---

## 10. WebGPU 集成、质量预设与构建验证

### 10.1 4 档开箱质量预设

| 预设档位 | Tile 尺寸 | Probe 射线 | Short-Range AO | Integrate 分辨率 | Glossy Reflection | Radiance Cache Atlas | 目标平台与预算 |
|---|---|---|---|---|---|---|---|
| **`WEB_LOW`** | `16×16` | `6×6` (36) | 半分辨率 (2×4 步) | 半分辨率 (双边上采样) | 关闭（全靠 Probe 八面体） | `1024×512` (5k 探针) | 核显/移动端 WebGPU (**~1.4 ms**) |
| **`WEB_MEDIUM`** (Web 默认) | `16×16` | `8×8` (64) | 半分辨率 (2×5 步) | 全分辨率 | 半分辨率 (`rough < 0.35`) | `1024×1024` (10k 探针) | 主流桌面浏览器 WebGPU (**~2.6 ms**) |
| **`HIGH`** (桌面默认) | `12×12` | `8×8` (64) | 半分辨率 (3×5 步) | 全分辨率 | 半分辨率 (`rough < 0.45`) | `1280×1280` (16k 探针) | 桌面独显 (**~2.8 ms @ 1080p**) |
| **`EPIC`** | `8×8` | `8×8` (64) | 全分辨率 (3×6 步) | 全分辨率 + 2-Pass Filter | 半/全分辨率 (`rough < 0.5`) | `2048×1024` (20k 探针) | 中高端桌面独显 (**~4.5 ms @ 1440p**) |

### 10.2 WebGPU Shader 烘焙与自动化门禁
1. 在 `servers/rendering/renderer_rd/shaders/SCsub` 注册 `environment/ayionphos_gi/*.glsl`。
2. 在 `drivers/webgpu/wgsl_precompile.py` 中补充 `ayionphos_*.glsl` 的所有合法变体宏组合（遵循 `ShaderRD` 组机制，避免在导出烘焙时受编辑器 Vulkan 特性污染）。
3. **每个 Phase 必须过 3 道门禁**：
   - `wgsl_convert_cli --validate` 对全部新增 `.spv` 转换 WGSL **0 Error**；
   - Chrome + Firefox WebGPU 实机加载验证 `godotWebGPUShaderStats.translated == 0` 且 **0 GPUValidationError**；
   - `webgpu_tests/perf_guard/gpu_time.mjs --passes` 逐 Pass 检查无异常耗时暴涨（防止 SPIR-V→WGSL 退化）。

---

## 11. 分阶段工程实施路线图（Phase 1 ~ Phase 6）

### Phase 1：骨架搭建与纯屏幕级原型（前端 100% 跑通）
- **目标**：建立 `AyionphosGI` 模块与 `Environment` 接口，跑通双通道 Hi-Z、Short-Range Bent Normal、Screen Probe Uniform/Adaptive Placement、Hi-Z Screen Trace、Spatial Filter、L2 SH Integrate、Temporal Denoise（未命中暂回退 Sky）。
- **核心代码交付**：
  - `ayionphos_gi.h/.cpp`、`ayionphos_common_inc.glsl`
  - `ayionphos_hiz_downsample.glsl`、`ayionphos_short_range_ao.glsl`、`ayionphos_probe_placement.glsl`、`ayionphos_screen_trace.glsl`、`ayionphos_probe_filter.glsl`、`ayionphos_probe_to_sh.glsl`、`ayionphos_integrate.glsl`、`ayionphos_temporal_denoise.glsl`、`ayionphos_debug.glsl`
- **验收**：Cornell Box / Sponza 室内近场无块感、无夹角黑、动态物体间接阴影清晰；WebGPU 实机 0 Validation Error。

### Phase 2：射线压缩队列 + Tier 1 无烘焙后端（Live Clipmap + CSM 直接光）
- **目标**：打通未命中射线压缩与接力，实现零烘焙全实时 GI，效果全面超越原 SDFGI / VoxelGI。
- **核心代码交付**：
  - `ayionphos_gi_world_live.h/.cpp`
  - `ayionphos_compact_traces.glsl`、`ayionphos_world_direct_light.glsl`、`ayionphos_world_trace.glsl`（Live 分支）
- **验收**：背对亮墙/窗户时屏幕外间接光完整稳定；CSM 直接光彻底消灭夹角体素死黑；全动态光照与昼夜实时生效。

### Phase 3：World Radiance Cache & 无限次反弹
- **目标**：大幅降低远场世界追踪步数，并打通无限次反弹反馈环。
- **核心代码交付**：
  - `ayionphos_gi_radiance_cache.h/.cpp`、`ayionphos_radiance_cache.glsl`
  - 在 `ayionphos_world_trace.glsl` 接入 Sphere Parallax + Stochastic Trilinear 查表与独立 Sky Visibility；在 `ayionphos_world_direct_light.glsl` 注入上一帧 RC 实现无限反弹。
- **验收**：仅靠单侧小窗进光的深封闭室内经 3+ 次反弹通透明亮；World Trace 耗时降低 ≥ 40%。

### Phase 4：Tier 2 半烘焙高质后端（Sparse 6-Face Aniso-Brick）与 Hybrid 模式
- **目标**：实现接近 UE5 Software Lumen 的精细室内画质，并在 HTML5 WebGPU 上实现 0 运行时体素化 Draw Call。
- **核心代码交付**：
  - `ayionphos_gi_volume.h/.cpp`、`ayionphos_gi_data.h/.cpp`、`ayionphos_gi_world_baked.h/.cpp`
  - `ayionphos_world_trace.glsl` & `ayionphos_world_direct_light.glsl` 的 Baked Brick 分支及 Hybrid 边界无缝混合。
- **验收**：5cm 薄墙、90° 阴角、复杂栏杆零漏光零块感零发黑；WebGPU 帧时间比 Tier 1 更稳且显存可控。

### Phase 5：中低粗糙度高质量镜面反射（Glossy Reflections）
- **目标**：补齐完整 Lumen 级漫反射 + 镜面反射体验。
- **核心代码交付**：
  - `ayionphos_glossy_reflect.glsl`（VNDF GGX 单射线混合追踪 + 反射专用时空降噪 + 与 Probe 粗糙反射无缝融合）。
- **验收**：金属、湿地面、大理石在屏幕内外均呈现平滑连贯、无马赛克的高精度反射。

### Phase 6：WebGPU 极限优化、WGSL 离线烘焙集成与发布打磨
- **目标**：达到生产级稳定性与浏览器多端兼容。
- **核心代码交付**：
  - `wgsl_precompile.py` 完整集成、4 档预设调优、`gpu_time.mjs` 热点消除、半透明物体 Radiance Cache 采样对接、编辑器 Debug 视图与文档完善。
- **验收**：Chrome / Firefox / Safari WebGPU 全绿通过，`translated: 0`，720p/1080p 稳定达标。
