# WebGPU HTML5 导出：加载进度条满后卡顿的原因分析与优化方案

> **适用范围**：本分支（`4.8-webgpu-forward-plus`）的 WebGPU HTML5 导出。本文分析**下载完成（进度条到 100%）到首帧呈现之间**的启动卡顿；网络下载体积与缓存优化见 [WEB_EXPORT_SIZE.zh-CN.md](./WEB_EXPORT_SIZE.zh-CN.md)。
>
> **实测样本与环境**：
> - 导出快照：`E:\Github\GodotProjects\Ayia-Anna.github.io`（由 `AyionphosGIWebGPUDemo` 于 **2026-12-15 10:04** 导出，测试时未重新导出）。
> - 运行环境：Windows + 应用内 Chrome 152，本地 `python -m http.server`，WebGPU High-48 档（`maxSampledTexturesPerShaderStage >= 48`、`maxStorageBuffersPerShaderStage >= 10`，且支持 `readonly-and-readwrite-storage-textures`）。
> - 代码引用已对齐至最新代码（截至提交 `7251226b2c`）。
> - **适用边界**：结论适用于所有在运行时生成了**导出期不存在的新材质组合（`MaterialKey` 或自定义 `Shader` 变体）**的 WebGPU 导出项目；本例约 9.6 s 的卡顿主因与 GI、贴图和 `.pck` 大小无关（但绝对耗时随项目开启的着色器 group 数量而变）。

---

## 0. 核心结论

进度条满后长达 10 秒的卡顿 **不是下载、不是 wasm 编译、也不是浏览器 GPU 管线编译**，而是：

> 引擎在 `callMain()` 中同步地对 **2 个未被 Shader Baker 覆盖的 Forward+ 材质 `ShaderRD` version** 展开了 56 个变体 / 112 个阶段（stage）；其中 20 个深度阶段命中进程内内存缓存，剩余 **92 个 stage 在主线程完成了运行时翻译**（GLSL → glslang → SPIR-V → 24–25 个 SPIR-V 预处理 pass → SPIRV-Cross → WGSL → WGSL 文本扫描），仅这一部分就占去 **`callMain()` 总耗时（10.76 s）中的约 9.6 s（~89%）**。

Shader Baker 本身工作正常：已烘焙的 743 个 stage 创建容器总共仅耗时 **约 0.4 s**。“开了 Shader Baker 仍然卡顿”的根本原因是 **Shader Baker 只能烘焙导出期存在于场景/资源树（或编辑器当前存活版本）中的 `ShaderRD` version**，而该示例的所有 `StandardMaterial3D` 都是在运行时由脚本 `StandardMaterial3D.new()` 动态创建的，导出时并不存在。

---

## 1. 实测时间线与性能计数器

### 1.1 启动全过程时间线

| 时刻 (ms) | 事件 | 耗时 |
| --- | --- | ---: |
| 107 → 274 | wasm 流式编译 + 实例化（35.61 MiB 原始 wasm） | 0.17 s |
| 274 | **HTML 进度条到达 100%**（preloader 统计的 4 个二进制文件 13.84 MiB / 14.52 MB 下载完成） | — |
| 315 | `index.pck` / `index.shaders.pck` / `index.shaders_high.pck` 写入 MEMFS | 0.04 s |
| 315 → 11079 | **`callMain()` —— 单次同步长任务**（`PerformanceObserver('longtask')` 实测 10.76 s） | **10.76 s** |
| 11079 | `startGame()` resolve，移除加载遮罩 | — |

### 1.2 `callMain()` 内部 10.76 s 拆解

通过拦截 `globalThis.godotWebGPUShaderStats` 的每次更新记录逐条时间戳，可将 `callMain()` 内部拆解为：

| 阶段 | 对应路径 / 说明 | 耗时 |
| --- | --- | ---: |
| 引擎初始化 + `GDSZ`（Zstd-LDM）解压 38 MB 着色器包 | `core/config/project_settings.cpp:704-765` | ~0.13 s |
| 前 455 个已烘焙 stage 创建容器 | `shader_create_from_container()` | **~0.09 s** |
| 后 288 个已烘焙 stage（含 38 个约 1 MB 级的场景着色器变体） | 同上 | ~0.30 s |
| **2 个未烘焙材质 version（共 56 个变体 / 112 个 stage：92 翻译 + 20 内存命中）** | 详见 §2 | **~9.68 s** |
| 其余（场景构建、GI 数据解压上传、首帧绘制） | 详见 §5 | ~0.56 s |

> 合计 `shader_create_from_container()` 累计耗时为 `10,074 ms`（即 `0.09 + 0.30 + 9.68 ≈ 10.07 s`），直接证明绝大多数耗时都落在容器创建与 SPIR-V→WGSL 翻译阶段。

### 1.3 启动结束时的运行时统计

```text
godotWebGPUShaderStats:
  baked: 743, precompiled: 0, cached: 20, translated: 92, specialized: 0
  containerCreateCalls: 526, containerCreateMs: 10074, containerStageLoopMs: 10041
  containersParsed: 527, spirvBytes: 12,654,368, wgslBytes: 17,193,738
  translatedShaders: ["SceneForwardClusteredShaderRD:0 x4", "…:1 x4", … 共 28 个变体索引]

godotWebGPUPipelineStats:
  { deferred: 233, compiledOnFirstUse: 35 }
```

从逐条时序可以直接看出已烘焙与运行时翻译的单价差距：
- **已烘焙 stage**：前 55 个 stage 仅 19 ms（0.35 ms/个），223 个 stage 143 ms（0.64 ms/个）；
- **运行时翻译 stage**：前 44 个 stage 约 34 ms/个；后续重型片元/着色器变体每对（顶点 + 片元）需 **250–330 ms**。

---

## 2. 根因一：为什么会触发 92 个 stage 的运行时翻译

### 2.1 运行时创建材质产生了 2 个未烘焙的 `MaterialKey`

在 `AyionphosGIWebGPUDemo/main.gd` 中：
- `_make_mat()` 定义于 `main.gd:204-213`，在 `main.gd:258-280` 被调用 **19 次**，创建了 15 个非自发光和 4 个开启 `emission_enabled = true` 的 `StandardMaterial3D`（另 `main.gd:159` 创建了 1 个 `ProceduralSkyMaterial`，走的是 `SkyShaderRD`）。
- 仅改变 `albedo_color` / `roughness` / `metallic` 属于着色器 uniform，不会改变 `BaseMaterial3D::MaterialKey`；因此 15 个普通材质共享 **1 个** `SceneForwardClustered` `ShaderRD` version，4 个自发光材质共享第 **2 个** `ShaderRD` version（`scene/resources/material.cpp` → `servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.cpp:189`、`:234`）。
- **变体数如何从 2 个材质 Key 放大到 92 个翻译 stage**：
  按 `servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.cpp:745-808`，一个 Forward+ 材质 version 在 High-48 档下默认启用 `SHADER_GROUP_DEPTH_BASE`（6 个）+ `SHADER_GROUP_BASE`（2 个）= **8 个**变体；当项目启用了 TAA（`project.godot` 中 `use_taa=true`，需要运动矢量等高级特性）等高级组后，还会启用 `SHADER_GROUP_DEPTH_ADVANCED`（4 个）+ `SHADER_GROUP_ADVANCED`（14 个颜色变体 + 2 个 SDF 变体 = 16 个），单个 version 共展开 **28 个变体**（含 multiview 最多 50 个，总表 66 个）。
  - 2 个未烘焙 version × 28 个变体 × 2 个 stage（顶点 + 片元）= **112 个 stage**；
  - 其中第 2 个 version（开启 emission）的 10 个深度 pass 变体（6 个 `DEPTH_BASE` + 4 个 `DEPTH_ADVANCED` = **20 个 stage**）不涉及自发光代码，产出的 SPIR-V 与第 1 个 version 完全一致，在驱动层命中了进程内内存缓存（即统计里的 `cached: 20`）；
  - 其余 **`112 − 20 = 92` 个 stage** 只能现场翻译（即统计里的 `translated: 92`）。

### 2.2 Shader Baker 为什么没覆盖它们

1. **只枚举导出期存在的版本**：`editor/export/shader_baker/shader_baker_export_plugin.cpp:102-275` 依次收集：① 内嵌 `ShaderRD` version；② 内嵌材质 version；③ 导出时的资源树与场景树遍历到的材质；④ 在未开启 `rendering/shader_compiler/strict_shader_features` 时，对 WebGPU 额外执行一次 `all-versions sweep`（`:241-272`），兜底烘焙编辑器进程里当前已创建的所有 version。运行时脚本才新建的 `MaterialKey` 在导出期不存在，因此不在上述任何集合内（`drivers/webgpu/README.md:187-190` 已写明）。
   > 注：最新代码已新增静态着色器变体机制（`#pragma shader_feature` / `multi_compile`、`VisualShaderNodeStaticSwitch`）与 `ShaderVariantCollection`（`scene/resources/shader_variant_collection.h`）。如果开启 `rendering/shader_compiler/strict_shader_features`，上述第 ④ 步 `all-versions sweep` 会被跳过，项目必须显式通过场景资源或 `ShaderVariantCollection` 声明所需组合（`ShaderVariantCollection` 目前面向 `ShaderMaterial`，不含 `StandardMaterial3D`）。
2. **构建期预编译表不覆盖场景着色器**：`drivers/webgpu/wgsl_precompiled.gen.h` 仅嵌入引擎固定着色器的 ubershader 形状，而 `scene_forward_clustered.glsl` 因体积过大（约 3.7 MB WGSL）被显式标记为 `EMBED_NONE` 排除在表外（`drivers/webgpu/wgsl_precompile.py:309-324`）。

### 2.3 运行时回退路径为什么这么慢

`_load_from_cache()` 依次查找 `res://.godot/shader_cache` → 延迟 extras 包 → `user://` 缓存（`servers/rendering/renderer_rd/shader_rd.cpp:730-894`）。全部未命中后，每个未覆盖 stage 都必须走完完整链路：

1. glslang 编译 GLSL → SPIR-V + SPIRV-Reflect + 容器序列化；
2. `spirv_preprocess::run_pipeline()`（`drivers/webgpu/spirv_preprocess.cpp:5523-5561`）：顺序执行 **24–25 个 SPIR-V 改写 pass**（24 个固定 pass + 条件执行的 `freeze_spec_constant_ops`，其中含若干基于 SPIRV-Tools Optimizer 的重型 pass）；
3. SPIRV-Cross 生成 WGSL（`drivers/webgpu/spirv_to_wgsl.cpp:46-91`）；
4. 驱动 `shader_create_from_container()` stage 循环（`drivers/webgpu/rendering_device_driver_webgpu.cpp:4799-5156`）：在支持 `readonly-and-readwrite-storage-textures` 的 Chrome High-48 档下，每个 stage 还要经过 4 次整段文本拷贝 + 5 次全文扫描 + BindGroupLayout 构建。

---

## 3. 根因二：为什么第二次访问没有变快

在同一浏览器 profile（保留 IndexedDB）连续运行两次，启动长任务几乎无变化：**10.69 s → 10.68 s**，`translated` 依然是 **92**。

原因在于 **运行时写入 `user://shader_cache` 的容器不保存 WGSL**：

1. 查看 `drivers/webgpu/rendering_shader_container_webgpu.cpp:242-268`：只有编译了 `WEBGPU_SHADER_BAKER_ENABLED` 的编辑器导出侧才会烘焙并写入 WGSL；Web 运行时走 `#else` 分支（`:265-267`），`wgsl_code` 恒为空，容器里只存 SPIR-V。
2. 即使首次运行结束后 `ShaderRD::_save_to_cache()` 写出的 `user://shader_cache` 被 `OS_Web::main_loop_iterate()` 的 `godot_js_os_fs_sync()`（`platform/web/os_web.cpp:84-88`）同步到了 IndexedDB，并在第二次访问命中了 SPIR-V（省掉了 glslang 编译），驱动层 `shader_create_from_container()` 依然拿不到 WGSL，只能再次落入 `_spv_to_wgsl_cached()` 的三级查找（`drivers/webgpu/rendering_device_driver_webgpu.cpp:387-469`）：
   - ① 进程内内存缓存（新页面必然为空）→ ② 构建期预编译表（不含 `scene_forward_clustered`）→ ③ **现场执行 SPIR-V→WGSL 翻译**。
3. 结合 §1.2 中 `containerCreateMs = 10,074 ms`（占 `callMain` 10.76 s 的 93.6%）可知：**9.6 s 几乎全部花在 SPIR-V→WGSL，而不是 glslang**，因此仅缓存 SPIR-V 对二次访问几乎没有任何提速效果。

---

## 4. 放大机制：为什么表现为“进度条满后整页卡死 10 秒”

即使需要做 9.6 s 的翻译，用户看到“进度条满到 100%、画面冻结 10 秒”还叠加了 4 个架构原因：

1. **启动与首帧全部塞在一次 `callMain()` 里**：`platform/web/web_main.cpp:162-195` 依次同步执行 `Main::setup()` → `Main::start()` → `emscripten_set_main_loop()` → **立刻手动调用一次 `main_loop_callback()` 完成首帧绘制**，整个过程在同一次 JS 调用栈里完成。
2. **启动期无任何主线程让出**：Web 构建未启用 Asyncify，也没有 `emscripten_sleep()`；非 `PROXY_TO_PTHREAD` 下 `OS_Web::add_frame_delay()` 为空实现（`platform/web/os_web.cpp:206-210`）。
3. **WebGPU 驱动强制同步串行编译**：由于 WebGPU 对象句柄位于每线程 JS 查找表中，`drivers/webgpu/rendering_device_driver_webgpu.cpp:11545-11546` 将 `API_TRAIT_REQUIRES_SYNCHRONOUS_PIPELINE_COMPILATION` 固定返回 `1`，`ShaderRD` 的缓存加载与编译分支均在调用线程同步循环执行（`servers/rendering/renderer_rd/shader_rd.cpp:882-889`、`:947-954`），不会分发给 `WorkerThreadPool`。
4. **HTML 壳在 `startGame()` resolve 时才撤掉遮罩**：`misc/dist/html/full-size.html:261-274` 仅在下载进度阶段更新 `<progress>`，进入 `callMain()` 后主线程被完全占满无法重绘，直到 10.76 s 后 `callMain()` 返回、`startGame()` resolve，才突然移除 `#status` 遮罩。

---

## 5. 次要开销（不是主因，约 1.1 s）

| 开销项 | 约耗时 | 机制与代码位置 |
| --- | ---: | --- |
| **已烘焙容器的 WGSL 拷贝与全文扫描** | ~0.40 s | 743 个已烘焙 stage（17.2 MB WGSL）在 Chrome High-48 下仍逐个执行 4 次整段拷贝 + 5 次全文扫描（`_remap_unsupported_wgsl_storage_formats`、`reclassify_single_component_depth_textures`、`scan_resource_vars`、`scan_texture_sampler_pairs`、`scan_overrides`）。在不支持 `readonly-and-readwrite-storage-textures` 的浏览器上还会额外触发 `split_read_write_storage` / `convert_read_storage_to_sampled`（`rendering_device_driver_webgpu.cpp:4927-4973`）。容器已烘焙 `image_decls` 与 spec-constant 标志（`rendering_shader_container_webgpu.cpp:258-263`），说明元数据预烘焙路线可行 |
| **`GDSZ` 着色器包解压** | ~0.13 s | `core/config/project_settings.cpp:736-760` 在主线程用 Zstd-LDM 解压 38 MB 着色器包并原位写回 MEMFS，期间同时持有压缩与解压两份缓冲 |
| **GI 烘焙数据加载与显存分配** | ~0.56 s（含场景与首帧） | `gallery_gi_data.res`（2.47 MiB）加载时执行 4 次 Zstd 解压 + 体素奇偶相位重排 + 约 30 MB 3D 纹理分配（`scene/3d/ayionphos_gi_volume.cpp:324-343`、`servers/rendering/renderer_rd/environment/ayionphos_gi_world_baked.cpp:123-247`），加首帧约 80–100 MB 缓冲/纹理分配；无同步 GPU 读回 |
| **首帧管线编译** | 极低 | compute pipeline 默认延迟创建，233 个中仅 35 个在首帧同步编译；render pipeline 按需创建，不是本次卡顿主因 |

---

## 6. 优化方案（按投入产出比与架构分层）

### A. 项目侧立即止血（零引擎改动，预计 10.76 s → 约 1.2 s）

1. **为运行时材质提供导出期代表资源**：
   - 对于 `AyionphosGIWebGPUDemo`，**不需要把 19 个程序化材质全改成 `.tres`**——只需在项目中保存 **2 个代表性的 `StandardMaterial3D` `.tres`**（1 个普通材质 + 1 个开启 `emission_enabled = true` 的材质，并确保被场景引用或包含在导出过滤器内），即可让 Shader Baker 在导出期覆盖全部 19 个材质共享的 2 个 `MaterialKey`。
   - 通用原则：运行时脚本只修改 uniform 参数是零开销的；只要避免在运行时产生导出期从未出现过的 `MaterialKey` 组合，即可做到 `translated: 0`。
2. **自定义 `ShaderMaterial` 使用 `ShaderVariantCollection`**：
   - 对于使用 `#pragma shader_feature` / `VisualShaderNodeStaticSwitch` 的自定义材质，将运行时会切换到的代表 `ShaderMaterial` 加入 `ShaderVariantCollection` 资源并随包导出（详见 [doc/SHADER_VARIANTS.zh-CN.md](../../doc/SHADER_VARIANTS.zh-CN.md)），Shader Baker 会自动展开并烘焙所有可达变体。

### B. 引擎侧治本（解决运行时翻译持久化与次要扫描开销）

3. **持久化运行时翻译出的 WGSL（已实现）**：
   - 已在 `drivers/webgpu/rendering_device_driver_webgpu.cpp` 的 `_spv_to_wgsl_cached()` 中加入基于 `user://webgpu_wgsl_cache/v1-<GODOT_VERSION_HASH[:16]>/<sha256>.wgslbin` 的持久化磁盘缓存（Web 端由 Emscripten IDBFS 自动同步至 IndexedDB），采用 Zstd 压缩 + Murmur3 校验和（损坏自动清理重建）、按 `GODOT_VERSION_HASH` 自动清理旧版本目录，并设有单文件 4 MiB 与总条目 512 上限。
   - **实测效果**：对 `AyionphosGIWebGPUDemo` 同 profile 再次加载，冷启动后二次/三次进入时间从约 **10.76 s 降至约 1.2–1.6 s**。
   - **边界条件**：依赖浏览器允许 IndexedDB（`OS_Web::is_userfs_persistent()`），且由 `OS_Web::main_loop_iterate()` 在首帧后异步刷盘。
4. **（可选）将 BGL / 文本扫描元数据一并烘焙进容器**：
   - 将 `scan_resource_vars`、`scan_texture_sampler_pairs`、`scan_overrides` 等纯函数扫描结果写入容器（延续 `FLAG_IMAGE_DECLS_BAKED` 的思路），可进一步消减 §5 中约 0.4 s 的已烘焙加载耗时。

### C. 非阻塞架构与加载 UI 体验（注意单线程约束）

5. **避免主线程单次 10 秒长任务（未做架构级异步化，风险高）**：
   - **方案一（拆帧 / 懒创建）**：将未烘焙着色器的翻译拆到多帧或按需推迟，在帧间让出事件循环；
   - **方案二（多线程 / Worker）**：注意**仅开 `threads=yes` 不会把 `callMain()` 移出主线程，也不会让 `ShaderRD` 使用 `WorkerThreadPool`**（受 `API_TRAIT_REQUIRES_SYNCHRONOUS_PIPELINE_COMPILATION = 1` 限制）。要让浏览器 UI 线程不卡死，必须启用 `threads=yes proxy_to_pthread=yes`（需 COOP/COEP 响应头，且与 `dlink_enabled` 不兼容，`platform/web/detect.py:293-296`），或在驱动内把纯 CPU 的 SPIR-V→WGSL 翻译单独卸载到 Worker 线程。
   - **关于 `godot-webgpu-shader-compile` 事件**：驱动已在 `rendering_device_driver_webgpu.cpp:340-343` 派发该事件，`full-size.html` 现已监听该事件更新状态文本；但**只有在拆帧让出主循环或多线程模式下**，浏览器才能在翻译中途重绘该文本。
6. **修正进度条阶段映射、让出绘制帧与首帧遮罩移除时机（已实现）**：
   - `misc/dist/html/full-size.html` 现将网络下载映射到 **0–85%**（避免下载完即假性 100%），下载完成时切换文案为 `"Initializing WebGPU & shaders..."`，并在 `startGame()` 前预先注册 `godot-webgpu-first-frame` 与 `godot-webgpu-shader-compile` 监听（用标志位记录，避免单线程下 `callMain()` 内同步触发导致错过事件，同时保留 5 s 超时兜底）；
   - `platform/web/js/engine/engine.js` 在调用 `callMain()` 前让出 1 帧（`requestAnimationFrame` + 50 ms 超时兜底），确保浏览器先将 85% 进度与初始化文案绘制到屏幕上再进入同步启动流程。

---

## 7. 复现与排查指南

1. 启动本地静态服务：
   ```powershell
   python -m http.server 8060 --bind 127.0.0.1 --directory "<导出目录>"
   ```
   浏览器打开 `http://127.0.0.1:8060/`。
2. 在 DevTools 控制台读取 `godotWebGPUShaderStats`：
   - **健康状态**：`translated === 0`、`translatedShaders` 为空数组 `[]`。
   - **若 `baked === 0` 且大量 `translated > 0`**：首要检查**导出用编辑器与导出模板是否由同一 git commit 构建**——着色器缓存路径混入了 `GODOT_VERSION_HASH`（`servers/rendering/renderer_rd/shader_rd.cpp:758-780`、`drivers/webgpu/README.md:192-199`），commit 不一致会导致整包缓存静默全部失效。
   - **若 `baked > 0` 但仍有部分 `translated > 0`**：直接查看 `translatedShaders` 定位未覆盖的着色器名称及变体索引，并检查是否来自运行时新建材质或 `shader_baker/variant_pruning=Automatic` 裁剪了某组变体。
3. **拆分已烘焙与运行时翻译耗时**：在页面加载脚本执行前（如 DevTools Snippets 或自定义 HTML `<head>`）hook `globalThis.godotWebGPUShaderStats` 的 setter（驱动每创建或翻译一个 stage 都会发布一次），记录 `[performance.now(), baked, translated, containerCreateMs, containerCreateCalls]`，即可把两类耗时精确分开。
4. **量化主线程冻结**：在页面启动前注册 `new PerformanceObserver(list => console.log(list.getEntries())).observe({ entryTypes: ['longtask'] })`，即可直接读取 `callMain()` 长任务的起止与持续时间。
