# WebGPU HTML5 导出体积与加载优化方案

> **适用范围**：本分支（`4.8-webgpu-forward-plus`）的 WebGPU HTML5 导出。聚焦**首屏网络下载量、二次访问缓存命中率、以及资产增长后的单文件上限约束**；下载完成后从 `callMain()` 到首帧之间的 CPU/着色器启动卡顿，见 [WEBGPU_STARTUP_STALL.zh-CN.md](./WEBGPU_STARTUP_STALL.zh-CN.md)。
>
> **基准快照与单位约定**：
> - 线上导出样本：`E:\Github\GodotProjects\Ayia-Anna.github.io`（由 `AyionphosGIWebGPUDemo` 于 **2026-12-15 10:04** 导出）。
> - 模块裁剪与压缩实测：在 Windows + Emscripten 6.0.12 上，基于同一批 `template_release`（`threads=no webgpu=yes opengl3=no`）目标文件重新链接并运行完 binaryen 测得。原始字节数见[附录 A](#附录-a原始字节数)。
> - 注：本仓库 `bin/godot.web.template_release.wasm32.nothreads.wasm` 与 `.tpz` 已于 2026-12-15 15:10 重建（当前原始 wasm 为 `39,880,252 B / 38.03 MiB`，md5 `f5db2755e7f5b57eed12169f80b4db0b`），下文实测相对收益仍具参考价值，重新落地时请以当前构建产物复测。
> - 除明确标注 GitHub 平台规则（MB）外，全文统一使用二进制单位 **MiB**（1 MiB = 1024² 字节），并严格区分 **wasm 传输体积** 与 **首屏总下载量**。

---

## 0. 结论与落地优先级总览

| 优先级 | 方向 | 措施 | wasm 传输体积 | 整页首屏下载（High 档） | 重复访问 | 风险 |
| :---: | --- | --- | --- | --- | --- | --- |
| 1 | 部署 | 开启 PWA / Service Worker 缓存（见 §3.2 缓存失效边界） | – | – | 同版本下接近 0 下载 | 极低 |
| 2 | 构建 | 维护精简版模板（`opengl3=no` + 按需关闭模块） | 11.11 → **约 7.7 MiB**（−31%） | 14.11 → **约 10.7 MiB** | – | 低（仅改 scons 参数） |
| 3 | 部署 | brotli 预压缩 + `preloader.js` / 导出器联动（或换原生 `br` 托管） | 再 **−28.6%**（7.7 → **约 5.5 MiB**） | 约 10.7 → **约 8.6 MiB** | – | 中低（需联动修改导出器与加载器） |
| 4 | 构建 | 开启 LTO（`lto=thin` / `lto=full`） | 待实测（预期 3–8%） | 待实测 | – | 中（需全量重编） |
| 5 | 资产 | 多 PCK 拆分（预载破单文件上限 / 懒加载降首屏） | – | 仅懒加载可降首屏 pck | IDBFS 可跨会话缓存 | 低（导出流程 + 少量脚本） |

> **组合预期**：仅优化 wasm 传输（精简模板 + brotli），wasm 传输量可从线上 **11.00 MiB**（Node gzip 基线 11.11 MiB）降至 **约 5.5 MiB（−50%）**，整页首屏总下载量（含 `index.pck.gz` 2.41 MiB、High 档着色器包 0.43 MiB、`index.js` 0.27 MiB）从 **14.11 MiB** 降至 **约 8.6 MiB（−39%）**；配合 PWA，同一版本的二次访问接近零下载。

---

## 1. 现状与体积构成

### 1.1 部署产物与首屏实际下载拆解

以 `AyionphosGIWebGPUDemo`（纯程序化几何体 + 少量 UI，无贴图/模型/音频/物理）在 `Ayia-Anna.github.io` 的 2026-12-15 10:04 导出为例：

| 文件 | 字节 | MiB | 首屏是否下载 | 说明 |
| --- | ---: | ---: | :---: | --- |
| `index.wasm.gz` | 11,536,486 | 11.00 | 是 | 原始 wasm `37,340,018 B`（35.61 MiB）；导出器 gzip 与 Node `zlib -9`（11.11 MiB）差约 0.11 MiB |
| `index.pck.gz` | 2,528,490 | 2.41 | 是 | 主体为 `gallery_gi_data.res`（2.47 MiB） |
| `index.shaders.pck` | 243,865 | 0.23 | 是 | 共享着色器包，已是 Zstd-LDM（`GDSZ`），不二次 gzip |
| `index.shaders_high.pck` | 206,771 | 0.20 | 仅 High-48 档 | `engine.js:229-238` 按设备能力二选一，不会同时拉 high 与 compact |
| `index.shaders_compact.pck` | 122,586 | 0.12 | 仅 Compact-16 档 | 同上（3 个包仓库合计 `573,222 B / 0.55 MiB`） |
| `index.js` | 279,945 | 0.27 | 是 | 引擎 JS 胶水 + 加载器（含 `preloader.js`、`engine.js`） |
| **首屏核心合计（High 档）** | **14,795,557** | **14.11** | — | 其中 `preloader` 进度条统计的 4 个二进制文件为 `14,515,612 B`（13.84 MiB） |

### 1.2 wasm 内部结构与构建基线事实

线上基线 wasm（35.61 MiB）的 section 构成：

| Section | 字节 | 占比 |
| --- | ---: | ---: |
| `CODE` | 30,760,893 | 82% |
| `DATA` | 6,245,691 | 17% |
| `ELEM` / `FUNCTION` / 其他 | 333,434 | 1% |

需要明确 4 个基线事实：

1. **基线模板已是纯 WebGPU（`opengl3=no`）**：`bin/obj/drivers/gles3` 下没有 Web 目标文件，依赖 `opengl3` 的 `webxr` 也未编译。因此后续任何裁剪命令都**必须显式保留 `opengl3=no`**，否则 `SConstruct:207` 默认开启 `opengl3=yes` 会把整个 GLES3/WebGL2 驱动和 `webxr` 重新编进去。
2. **基线模板未开启 LTO**：检查 `bin/obj` 下的 `.o` 文件头均为 wasm object（`\0asm`）而非 LLVM bitcode（注：`.scons_env.json` 只反映最近一次任意平台 `scons` 调用的环境，不可单独作为 Web 构建依据）。而 `platform/web/detect.py:173-174` 在 `lto=auto`（`production=yes`）下会自动启用 `thin` LTO，这部分收益目前尚未启用。
3. **非编辑器内置模块默认全开**：Web `template_release` 下，由 `config.py` 自动跳过的模块包括 `raycast`、`mono`、`text_server_fb`、`camera`、`openxr`、`visionos_xr`、`objectdb_profiler` 以及仅编辑器（或需显式开启）的 `betsy`、`cvtt`、`lightmapper_rd`、`xatlas_unwrap`。其余 47 个运行时模块/内置库均编入了最终模板，其中大量模块在纯展示类项目里是死代码。
4. **必须测量 binaryen 之后的最终产物**：`wasm-ld` 链接产出 168,474 个函数，经过 Emscripten 自动执行的 `wasm-metadce` 与 `wasm-opt -Os` 后仅剩 80,993 个函数。直接统计 `.o` / `.a` 大小会严重高估，下文所有裁剪收益均基于最终产物实测。

---

## 2. 方案 A：构建侧 —— 缩小 wasm 体积

收益最持久、对所有首次访问生效，建议优先落地。

### 2.1 实测：各模块组在最终 wasm 中的真实占比

测量方法：以 2026-12-15 10:04 同批次的 release 目标文件为基线，将对应模块的 `.a` 从链接输入移除，以等价参数重链并跑完 `wasm-metadce` + `wasm-opt`，测量最终 wasm 及 Node `zlib` gzip level 9 体积（详细复现步骤见[附录 B](#附录-b如何复现模块体积测量)）。

| 去掉的模块组（实际参与 Web release 链接的库） | wasm (MiB) | gzip (MiB) | Δ wasm | **Δ gzip** |
| --- | ---: | ---: | ---: | ---: |
| 基线（Node `zlib -9`） | 35.61 | 11.11 | – | – |
| 音频（`vorbis` / `ogg` / `mp3` / `interactive_music`） | 35.39 | 11.00 | −0.22 | **−0.11** |
| 网络（`mbedtls` / `enet` / `webrtc` / `websocket` / `upnp` / `jsonrpc` / `multiplayer`） | 34.79 | 10.71 | −0.82 | **−0.40** |
| `glslang`（运行时 GLSL→SPIR-V 编译） | 34.52 | 10.77 | −1.09 | **−0.34** |
| 杂项（`visual_shader` / `csg` / `gridmap` / `tilemap` / `navigation_2d` / `navigation_3d` / `noise` / `vhacd` / `mobile_vr` / `texture_streaming`） | 33.67 | 10.56 | −1.94 | **−0.55** |
| 高级文本栈（`text_server_adv` 及其内置 `harfbuzz` / `icu` / `graphite`） | 33.37 | 10.23 | −2.24 | **−0.88** |
| 物理（`jolt_physics` / `godot_physics_2d` / `godot_physics_3d`） | 33.24 | 10.50 | −2.37 | **−0.61** |
| 导入器与编解码器（`gltf` / `fbx` / `jpg` / `webp` / `svg` / `tinyexr` / `basis_universal` / `ktx` / `astcenc` / `dds` / `hdr` / `tga` / `bmp` / `etcpak` / `bcdec` / `meshoptimizer` / `zip` / `theora`） | 33.23 | 10.24 | −2.37 | **−0.88** |
| **以上全部（47 个 `.a` 库）** | **24.55** | **7.33** | **−11.06** | **−3.78（−34.0%）** |

> 说明：上述为“链接期移除”，比正式使用 `module_*_enabled=no` 重编**略保守**——正式重编还会同时移除 `#ifdef MODULE_*_ENABLED` 保护的注册与调用点，实际收益通常会更大。

### 2.2 A1：维护精简版 Web 模板（预计 −3.4 MiB gzip，保留 `glslang`）

建议维护两套导出模板，在项目的 `export_presets.cfg` 中用 `custom_template/release` 按需指定：

- **完整版**：`godot.web.template_release.wasm32.nothreads.zip`，面向需要联网 / 音频 / 物理 / 运行时加载原始资源的项目。
- **精简版**：`godot.web.slim.template_release.wasm32.nothreads.zip`，面向纯 3D 展示 / Showcase 类项目。

PowerShell 构建命令（PowerShell 使用反引号 `` ` `` 续行；cmd 请改为 `^`，bash 改为 `\`；`optimize=size` 在 `platform/web/detect.py:94` 已是默认值，显式写出便于核对）：

```powershell
scons platform=web target=template_release threads=no webgpu=yes opengl3=no optimize=size `
  module_text_server_adv_enabled=no module_text_server_fb_enabled=yes `
  module_jolt_physics_enabled=no module_godot_physics_2d_enabled=no module_godot_physics_3d_enabled=no `
  module_gltf_enabled=no module_fbx_enabled=no module_jpg_enabled=no module_webp_enabled=no `
  module_svg_enabled=no module_tinyexr_enabled=no module_basis_universal_enabled=no `
  module_ktx_enabled=no module_astcenc_enabled=no module_dds_enabled=no module_hdr_enabled=no `
  module_tga_enabled=no module_bmp_enabled=no module_etcpak_enabled=no module_bcdec_enabled=no `
  module_meshoptimizer_enabled=no module_zip_enabled=no module_theora_enabled=no `
  module_vorbis_enabled=no module_ogg_enabled=no module_mp3_enabled=no module_interactive_music_enabled=no `
  module_mbedtls_enabled=no module_enet_enabled=no module_webrtc_enabled=no `
  module_websocket_enabled=no module_upnp_enabled=no module_jsonrpc_enabled=no module_multiplayer_enabled=no `
  module_visual_shader_enabled=no module_csg_enabled=no module_gridmap_enabled=no module_tilemap_enabled=no `
  module_navigation_2d_enabled=no module_navigation_3d_enabled=no module_noise_enabled=no `
  module_vhacd_enabled=no module_mobile_vr_enabled=no module_texture_streaming_enabled=no
```

> 注：`betsy`、`cvtt`、`lightmapper_rd`、`xatlas_unwrap` 在 `template_release` 下由各模块 `config.py` 自动跳过，无需在命令中重复关闭；禁用 `module_text_server_adv_enabled=no` 时会自动停编其内置的 `harfbuzz` / `icu` / `graphite`。

按表 2.1 推算（总削减 3.78 MiB 扣除保留的 `glslang` 0.34 MiB），gzip 体积可从 **11.11 MiB → 约 7.7 MiB**。

#### 各模块组关闭后的行为与风险

| 模块组 | 关闭后行为 | 风险与保留条件 |
| --- | --- | --- |
| **高级文本栈** | 必须同时设 `module_text_server_fb_enabled=yes`，否则引擎无可用 `TextServer` | `TextServerFallback` 不支持复杂脚本整形（阿拉伯文、天城文等会异常）；拉丁文与中日韩 UI 正常 |
| **物理** | 注册 `PhysicsServer2D/3DDummy`（`servers/register_server_types.cpp:132-142`），不会崩溃 | 场景使用 `RigidBody` / `Area` / 射线检测时会静默无效 |
| **导入器与编解码器** | 导出包内资产已转为 `.import` 后格式，运行时**不走导入器** | 若运行时调用 `Image.load_from_buffer()` / `GLTFDocument` 加载外部原始图片或模型，需按需保留 `jpg` / `webp` / `gltf`，或改为预导入进 `.pck` |
| **网络** | Web 的 `HTTPClient` 走浏览器 `fetch`，不依赖 `mbedtls` | 使用 `Crypto` / `HashingContext` / `StreamPeerTLS` 时需保留 `mbedtls`；联机模块按需开关 |
| **音频** | 保留 Web Audio 驱动，移除音频格式解码器 | 需要播放背景音或音效时重新开启 `ogg` / `vorbis` / `mp3` |
| **杂项** | 各自对应独立功能模块 | 使用了 `VisualShader`（含静态开关节点）、`CSG`、`GridMap`、`TileMap`、`Noise` 或本分支 `texture_streaming` 时对应保留 |
| **`glslang`**（**默认保留**，单独 −0.34 MiB） | `SConstruct:1133-1135` 会跳过编译，`servers/rendering/rendering_device.cpp:280-310` 已有 `#ifdef MODULE_GLSLANG_ENABLED` 兜底，技术上可编过 | 运行时将**完全无法编译任何未烘焙着色器**。仅在**同时满足**以下 3 个条件时才安全：① `shader_baker/variant_pruning` 设为 `Disabled (0)`；② 项目不存在运行时新建未烘焙 `MaterialKey` / `Shader` 的路径（见 [WEBGPU_STARTUP_STALL.zh-CN.md](./WEBGPU_STARTUP_STALL.zh-CN.md)）；③ 控制台验证 `godotWebGPUShaderStats.translated === 0`（对自定义静态变体着色器配合 `ShaderVariantCollection` 与 `strict_shader_features`） |

### 2.3 A2：进一步引擎级裁剪开关（可选进阶）

除 `module_*_enabled=no` 外，`SConstruct` 还提供若干更彻底的顶层编译选项，适合高度特化的精简模板：

| SCons 参数 | 作用 | 注意事项 |
| --- | --- | --- |
| `disable_physics_2d=yes` `disable_physics_3d=yes` | 连同 `scene/` 和 `servers/` 里的物理节点与 `PhysicsServer` 壳代码一并剔除（比仅关物理模块更小） | 任何引用物理节点或类的脚本将无法解析；需确认项目完全无引用 |
| `disable_navigation_2d=yes` `disable_navigation_3d=yes` | 剔除导航服务器与节点壳代码 | 同上 |
| `disable_xr=yes` | 剔除 `XRServer` 与 XR 节点 | 同上 |
| `forward_mobile_renderer=no` | 关闭 Mobile RD 渲染器（`SConstruct:721`） | 仅使用 Forward+ 时可关，关闭后不支持自动降级到 Mobile RD |
| `use_closure_compiler=yes` | 压缩 `index.js`（`platform/web/detect.py:201-206`） | 需本机可用 Closure Compiler；收益主要在 0.27 MiB 的 `index.js` |

### 2.4 A3：开启 LTO（待实测）

```powershell
scons platform=web target=template_release threads=no webgpu=yes opengl3=no lto=full optimize=size
```

也可直接传 `production=yes`（在 `platform/web/detect.py:173-174` 等价于 `lto=thin`）。预期可进一步缩小 **3–8%**，代价是需要全量重编（`.o` 转为 LLVM bitcode，`bin/obj` 磁盘占用会增加数 GB，24 核约 30–60 分钟）。

> **TODO**：在当前最新代码上实测一次 `lto=thin` / `lto=full`（单独及叠加 A1），将实测字节数补入[附录 A](#附录-a原始字节数)。

---

## 3. 方案 B：部署侧 —— 压缩、缓存与传输

### 3.1 B1：brotli 预压缩（实测 −28.6%）

对同一个 35.61 MiB 的基线 wasm 实测压缩结果：

| 压缩方式 | 字节 | MiB | 相对 gzip |
| --- | ---: | ---: | ---: |
| Node `zlib` gzip -9 | 11,647,675 | 11.11 | – |
| **Node `zlib` brotli -11（window 24）** | **8,320,900** | **7.94** | **−28.6%** |

#### 路径一（最省维护）：托管到原生支持 `Content-Encoding: br` 的平台

如果后续不局限于 GitHub Pages，迁移到支持原生静态资源 Brotli 协商（如 Cloudflare Pages / 自建 CDN + Nginx）的托管平台，Chrome 会在 HTTP 网络层直接完成原生 Brotli 解码，**无需改动引擎导出器与 `preloader.js`，也无需引入 JS/Wasm 解码器**。

#### 路径二（继续留在 GitHub Pages）：导出后预压缩 + 加载器解码

1. **离线预压缩**：Godot 内置的 `thirdparty/brotli/` 只包含解码器（`common/`、`dec/`、`include/`），调用 `Compression::compress(..., MODE_BROTLI)` 会直接报错 `"Only brotli decompression is supported."`（`core/io/compression.cpp:81-83`）。因此需要在导出后通过脚本（如 Node 内置 `zlib.brotliCompressSync`）生成 `.br`：
   ```js
   const fs = require('fs');
   const zlib = require('zlib');
   const out = zlib.brotliCompressSync(fs.readFileSync('index.wasm'), {
       params: {
           [zlib.constants.BROTLI_PARAM_QUALITY]: 11,
           [zlib.constants.BROTLI_PARAM_LGWIN]: 24,
       },
   });
   fs.writeFileSync('index.wasm.br', out);
   ```
2. **关键浏览器限制**：截至当前，**Chromium（Chrome / Edge）仍不支持 JS 流式 API `new DecompressionStream('brotli')`**（跟踪单 [crbug 463397980](https://issues.chromium.org/issues/463397980)；Firefox 147+ 与 Safari 18.4+ 已支持），而 WebGPU 用户主体在 Chrome/Edge。因此有两条实现策略：
   - **推荐：内置 ~30 KB 的 wasm brotli 解码器兜底**（如 `brotli-dec-wasm`），所有浏览器统一只发 `.br`，Chrome 也能拿到 −28.6% 收益。注意尽量采用流式分块解压并构造带 `Content-Type: application/wasm` 的 `Response`（参考 `preloader.js:49-51`），以保留 `WebAssembly.instantiateStreaming()`，避免整包解压到内存产生峰值和额外编译延迟。
   - **备选：双发 `.br` + `.gz`**，按能力回退；实现简单但仓库体积多一份，且 Chrome 用户拿不到收益。
3. **需要同步联动的引擎位置（不可只改 `preloader.js`）**：
   - `platform/web/js/engine/preloader.js:29-59`：`loadFetch()` 的扩展名选择与解压管线；
   - `platform/web/js/engine/engine.js:256-278`：`loadShaderExtras()` 的压缩后缀处理；
   - `platform/web/export/export_plugin.cpp:1056-1115`：写入 `GODOT_CONFIG` 的 `fileSizes` 与压缩文件列表（否则加载进度条总字节数会错）；
   - `platform/web/export/export_plugin.cpp:673-677`：若启用 PWA，同步更新 `opt_cache_files` 中的后缀。

### 3.2 B2：开启 PWA / Service Worker 缓存

在导出预设 `export_presets.cfg` 中启用 `progressive_web_app/enabled=true` 即可。

#### 它真正解决什么、不能解决什么

- **GitHub Pages 的 HTTP 缓存短板**：GitHub Pages 对所有文件固定下发 `Cache-Control: max-age=600` 且无法自定义 `_headers`；ETag 也与部署时间绑定。
- **默认 PWA 能解决的场景**：注册 [misc/dist/html/service-worker.js](file:///e:/Github/godot-4.8/misc/dist/html/service-worker.js)（由 [engine.js:342-351](file:///e:/Github/godot-4.8/platform/web/js/engine/engine.js#L342-L351) 安装）后，`.wasm.gz` 与 `.pck.gz` 会缓存在 Cache Storage 中。**只要没有重新导出，访客超过 10 分钟后再次打开（或仓库仅修改了 README 等非导出文件重新部署），几乎零下载**。
- **默认 PWA 不能解决的场景**：[export_plugin.cpp:652](file:///e:/Github/godot-4.8/platform/web/export/export_plugin.cpp#L652) 每次导出都会把 `CACHE_VERSION` 写成导出时间戳，[service-worker.js:27-32](file:///e:/Github/godot-4.8/misc/dist/html/service-worker.js#L27-L32) 在新 SW 激活时会**删除整个旧 Cache Storage**。因此一旦重新导出并推送（即使只改了脚本或 pck、wasm 模板未变），老访客仍会重下 wasm。若希望“只更新 pck 不重下 wasm”，需要改造 SW 缓存策略，将引擎模板与项目资源拆分为独立缓存或按文件内容哈希命名。

#### 缓存着色器包与子路由（已实现）

本分支已对 [export_plugin.cpp](file:///e:/Github/godot-4.8/platform/web/export/export_plugin.cpp#L672-L702)、[service-worker.js](file:///e:/Github/godot-4.8/misc/dist/html/service-worker.js#L18-L25) 和 [engine.js](file:///e:/Github/godot-4.8/platform/web/js/engine/engine.js#L29-L33) 完成以下修复：

- **共享与按需着色器包分离缓存**：共享包 `.shaders.pck(.gz)` 写入 `opt_cache_files`（参与 `FULL_CACHE` 离线完整性校验）；按设备档位二选一的 `.shaders_high.pck(.gz)`、`.shaders_compact.pck(.gz)` 及延迟包 `.shaders_extra.bin(.gz)` 写入独立的 `OPTIONAL_CACHEABLE_FILES`（`___GODOT_OPTIONAL_CACHE___`），首次命中后同样缓存并优先走 Cache Storage，但**不参与** `FULL_CACHE` 完整性校验，避免因只下载其中一个档位包而破坏离线模式。
- **修复 SPA 子路由下的 SW 注册与缓存匹配**：`engine.js` 在 `Engine` 构造时捕获 `document.baseURI` 解析 `serviceWorker` 脚本 URL（避免 `callMain()` 内调用 `history.replaceState` 改写路径后相对路径注册 404）；`service-worker.js` 优先基于 `self.registration.scope` 匹配本地路径，兼容 `<base href="../">` 子路由页面。
- **导出预设建议**：`threads=no` 时可将 `progressive_web_app/ensure_cross_origin_isolation_headers` 设为 `false`，避免给单线程站点附加非必需的 COOP/COEP 响应头。

### 3.3 B3：（可选，需谨慎评估）Range 并行分块下载

GitHub Pages 背后使用 Fastly，支持 HTTP `Range` 请求。在跨境高延迟、单流带宽受限的网络下，把大文件分成 4–8 段并行拉取再按序拼接喂给解压流，理论上可提升首屏下载速度，但落地前必须处理 3 个限制：

1. **与 PWA Cache API 冲突**：Cache API 规范禁止 `cache.put()` 缓存 `206 Partial Content` 响应，不能直接交给默认 SW 缓存，需要自行在应用层合并为 `200 OK` 响应或绕过 Range。
2. **HTTP/2 收益不保证**：HTTP/2 在单 TCP 连接上多路复用，部分网络下并行 Range 反而会因队头阻塞或乱序分块占用更多缓冲内存（`DecompressionStream` 必须严格按序输入）。
3. **复杂度高于换 CDN**：若面向国内/跨境访问，通常优先考虑接入合适 CDN 或原生 `br` 托管，再考虑手写 Range 分块器。

---

## 4. 方案 C：资产侧 —— 规避 100 MB 上限与按需懒加载

### 硬约束

| 平台限制 | 规格 |
| --- | --- |
| GitHub 单文件上限 | **100 MB**（硬限制，push 直接被拒）；超过 **50 MB** 会给出警告 |
| GitHub Pages 站点建议 | 整站 < **1 GB** |
| Git LFS | **不要使用**（GitHub Pages 不解析 LFS 指针，只会把指针文本下发给浏览器） |

当前 `AyionphosGIWebGPUDemo` 整站约 15 MiB，远未触及上限；但后续若加入高分辨率贴图、模型或大型烘焙 GI 数据，应拆分为多个 `.pck`（建议单包控制在 50 MB 以内）。

Godot 没有通用的内置 Web PCK 自动拆分机制（`assets.sparsepck` 仅限 Android，`core/config/project_settings.cpp:847-850`），但可通过多个导出预设（配合 `export_filter` / `exclude_filter`）拆成主包 `index.pck` 与多个资产包，并按目标选择以下两条路径：

### 4.1 C1：规避单文件上限 —— 启动前预载（不减少首屏下载）

适合“所有资产启动即必需，只是单个 `.pck` 超过 50–100 MB”的场景。

在自定义 HTML shell 中调用 `engine.preloadFile()` 写入 MEMFS：

```js
await engine.preloadFile('assets_a.pck', '/assets_a.pck');
```

随后在 Autoload 脚本中挂载（`ProjectSettings::load_resource_pack` 已暴露给脚本，`core/config/project_settings.cpp:1752`）：

```gdscript
ProjectSettings.load_resource_pack("/assets_a.pck")
```

> 注意：`preloadFile()` 会在引擎启动前下载完成，因此**只解决单文件大小上限，不会降低首屏下载量**。

### 4.2 C2：降低首屏资产下载 —— 运行时按需懒加载

适合多关卡/多展厅/重贴图项目：首屏只随 `index.pck` 启动基础场景和 UI，运行后再按需通过 `HTTPRequest` 拉取分包 → 用 `FileAccess` 写入 `user://`（挂载在 IDBFS，由 `OS_Web::main_loop_iterate()` 在后续帧触发 `FS.syncfs` 持久化到 IndexedDB，`platform/web/os_web.cpp:84-88`）或临时写入 MEMFS（不跨会话持久化）→ 调用 `ProjectSettings.load_resource_pack()` 挂载。

> 注意：写入 `user://` 时需考虑浏览器 IndexedDB 存储配额，且下载瞬间内存里会短暂同时持有响应缓冲与文件系统写入副本，单个懒加载包不宜过大。

---

## 5. 已验证不建议的方案（避坑清单）

| 方案 | 实测 / 源码结论 | 不建议原因 |
| --- | --- | --- |
| **链接后再跑 `wasm-opt -Oz`** | 原始 35.61 → 34.80 MiB（−2.3%）；gzip 11.11 → **11.00 MiB（−1.0%）** | Emscripten 链接时已跑过 binaryen `-Os`，再跑 `-Oz` 压缩后几乎无收益，还可能损失运行性能 |
| **开启 `dlink_enabled=yes`** | 当前 `godot.side.*.wasm` 为 **42.39 MiB**（44,454,133 B） | 仅用于 GDExtension 动态链接，拆为主模块 + side wasm 后总体积更大，且与 `proxy_to_pthread` 冲突（`platform/web/detect.py:293-296`） |
| **用 binaryen `wasm-split` 拆代码** | 需改写 Emscripten 胶水与异步加载流程 | 维护成本与稳定性风险远高于模块裁剪 + brotli |
| **GitHub Pages + Git LFS** | Pages 不解析 LFS 指针 | 直接导致导出文件损坏不可用 |

---

## 6. 落地验证 Checklist

每次实施上述任一优化后，建议按以下清单验收：

- [ ] **构建核对**：确认 `scons` 命令包含 `webgpu=yes opengl3=no`；若启用精简模板，核对 `module_text_server_fb_enabled=yes` 且未误删项目运行期需要的模块（如 `jpg` / `webp` / `visual_shader`）。
- [ ] **编辑器与模板版本一致**：确认导出用编辑器与目标 Web 模板来自**同一 git commit**，避免 `GODOT_VERSION_HASH` 不匹配导致所有已烘焙着色器失效（见 [WEBGPU_STARTUP_STALL.zh-CN.md §7](./WEBGPU_STARTUP_STALL.zh-CN.md#7-复现与排查指南)）。
- [ ] **网络面板核对**：在 Chrome DevTools Network 勾选 *Disable cache*，验证 High 档仅下载 `index.wasm(.gz/.br)`、`index.pck.gz`、`index.shaders.pck`、`index.shaders_high.pck`、`index.js`，并记录真实首屏总传输字节。
- [ ] **二次访问核对**：取消勾选 *Disable cache* 刷新页面（以及关闭再重开标签页），确认 PWA Service Worker 命中 Cache Storage 且无离线回源循环。
- [ ] **着色器健康核对**：控制台读取 `godotWebGPUShaderStats`，若考虑关闭 `glslang`，必须确认 `translated === 0` 且 `translatedShaders` 为空。

---

## 附录 A：原始字节数记录

### A.1 2026-12-15 10:04 基线快照（`Ayia-Anna.github.io`）

| 项目 | 字节 | 换算（MiB） |
| --- | ---: | ---: |
| `index.wasm`（线上导出模板） | 37,340,018 | 35.61 |
| `index.wasm.gz`（线上导出器 gzip） | 11,536,486 | 11.00 |
| `index.pck.gz`（线上导出） | 2,528,490 | 2.41 |
| `index.shaders.pck` | 243,865 | 0.23 |
| `index.shaders_high.pck` | 206,771 | 0.20 |
| `index.shaders_compact.pck` | 122,586 | 0.12 |
| `index.js` | 279,945 | 0.27 |
| 复现链接得到的 wasm（与线上差 2,098 B） | 37,337,920 | 35.61 |
| 复现 wasm 的 Node `zlib` gzip -9 | 11,647,675 | 11.11 |
| 复现 wasm 的 Node `zlib` brotli -11（lgwin 24） | 8,320,900 | 7.94 |
| 对复现 wasm 追加 `wasm-opt -Oz` 后 | 36,491,873 | 34.80 |
| 链接后函数数（`wasm-ld` 产出） | 168,474 | — |
| 最终函数数（binaryen 之后） | 80,993 | — |

### A.2 仓库当前产物快照（供对照）

| 文件 | 字节 | 换算（MiB） | 修改时间 |
| --- | ---: | ---: | --- |
| `bin/godot.web.template_release.wasm32.nothreads.wasm` | 39,880,252 | 38.03 | 2026-12-15 15:10 |
| `bin/godot.side.web.template_release.wasm32.nothreads.dlink.wasm` | 44,454,133 | 42.39 | 2026-12-15 15:20 |

## 附录 B：如何复现模块体积测量

1. 使用与 `platform/web/detect.py` + `platform/web/SCsub` 等价的链接参数，将 `bin/obj` 下全部 `*.web.template_release.wasm32.nothreads.a` 与 `bin/obj/platform/web/*.web.template_release.wasm32.nothreads.o` 作为输入，`.a` 用 `-Wl,--start-group … -Wl,--end-group` 包裹。
2. 加上 `-Wl,-Map=<out>.map` 可输出每个符号与目标文件在最终产物中的精确归属与体积。
3. 测量“移除某组模块”的收益时，从链接输入中删去对应 `.a`，并临时添加 `-sWARN_ON_UNDEFINED_SYMBOLS=0` 使未定义符号退化为 wasm import（**仅用于体积估算，不可用于发布**）。
4. 必须等待 Emscripten 跑完 `wasm-metadce` 与 `wasm-opt` 后再量最终体积——中间未优化产物（约 48.5 MiB）不代表真实发布大小。

> 注：`scons -n`（dry-run）会覆写根目录 `.scons_env.json`，可能导致下次正式构建重新触发一次链接，不影响产物正确性。
