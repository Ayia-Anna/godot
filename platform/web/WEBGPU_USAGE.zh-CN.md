# Godot 4.8 Forward+ / WebGPU HTML5 导出使用指南

本分支（`4.8-webgpu-forward-plus`）在官方 Godot 4.8 基础上集成了 **WebGPU RenderingDevice 驱动、桌面端 WGSL Shader Baker、High-48 / Compact-16 自动双档 Forward+ 布局、按需分包下载、模板能力清单校验以及降级策略**，支持将桌面 Forward+ 3D 项目直接导出为浏览器原生 WebGPU 应用。

---

## 1. 一键安装 `.tpz` 导出模板

> **重要**：烘焙着色器的缓存键包含引擎提交哈希（`GODOT_VERSION_HASH`）。请务必使用**同一提交编译的自定义编辑器**（且同目录带有 `wgsl_convert_cli.exe`）配合对应的 `.tpz` 模板包，不要与官方 WebGL-only 编辑器或旧版模板混用。

1. 启动本分支编译的编辑器 `bin/godot.windows.editor.x86_64.exe`（需运行在 Vulkan / D3D12 等 RD 渲染器下，以便导出时启用 Shader Baker）。
2. 在菜单栏打开 **编辑器（Editor）→ 管理导出模板（Manage Export Templates...）**。
3. 点击右上角 **从文件安装（Install from File...）**，选择打包好的：
   ```text
   bin/Godot_v4.8.1-rc_webgpu_export_templates.tpz
   ```
4. 安装完成后，模板会自动解压到 `%APPDATA%\Godot\export_templates\4.8.1.rc\`（Windows）或 `~/.local/share/godot/export_templates/4.8.1.rc/`（Linux），包含以下完整 Debug + Release 组合：

| 模板组 | 内部文件 | 适用场景 | 需 COOP/COEP |
| --- | --- | --- | :---: |
| **Web Single-Threaded（默认推荐）** | `web_nothreads_debug.zip`、`web_nothreads_release.zip` | 绝大多数静态托管（GitHub Pages / CDN / 普通 HTTPS） | 否 |
| **Web（多线程 pthread）** | `web_debug.zip`、`web_release.zip` | 多线程物理/资源加载/高并发场景 | **是** |
| **Web with Extensions Single-Threaded** | `web_dlink_nothreads_debug.zip`、`web_dlink_nothreads_release.zip` | 需要加载 Web `.wasm` GDExtension 插件的项目 | 否 |

安装成功后，在任意 Godot 4.8 项目里新建 **Web** 导出预设时，**无需再手动填写 `custom_template/debug` 或 `custom_template/release`**，编辑器会根据 `variant/thread_support` 与 `variant/extensions_support` 自动匹配并校验对应的 WebGPU 模板。

---

## 2. 在任意 Godot 4.8 项目中配置 WebGPU 导出

### 2.1 项目设置（`project.godot`）

打开 **项目 → 项目设置**（开启“高级设置”），配置 Web 平台覆盖项：

```ini
[rendering]
renderer/rendering_method="forward_plus"
renderer/rendering_method.web="forward_plus"
rendering_device/driver.web="webgpu"
```

> 仍需保留 WebGL 2（Compatibility）的项目不需要改这两个 `.web` 覆盖项，默认行为与官方 4.8 完全一致。

### 2.2 Web 导出预设推荐选项

在 **项目 → 导出 → 添加 → Web** 中配置关键选项：

| 选项 | 推荐值 | 说明 |
| --- | --- | --- |
| `variant/thread_support` | `false`（普通托管）或 `true`（跨源隔离托管） | 开启后使用 pthread 线程池，需服务器返回 COOP/COEP 响应头 |
| `variant/extensions_support` | `false`（按需开启） | 开启后使用 `index.wasm` + `index.side.wasm` 动态链接模板以支持 GDExtension |
| `html/precompress_gzip` | 按需开启（**GitHub Pages 强烈推荐 `true`**） | 导出时自动将 `.wasm`/`.pck`/`.shaders*.pck`/`.shaders_extra.bin` 压为 `.gz` 并删除原文件（体积缩减 ~80%），由浏览器原生 `DecompressionStream('gzip')` 边下载边流式解压，无需服务器配置 `Content-Encoding` |
| `html/base_path` | 按需填写（如 `/` 或 `/仓库名/`） | SPA `/斜杠` 深层路由的资源根路径，自动在 `<head>` 注入 `<base href="...">` 并写入 `GODOT_CONFIG.basePath`，防止 `/a/b` 子路径下资源 404 |
| `html/generate_spa_404` | 按需开启（GitHub Pages `/斜杠` 路由填 `true`） | 在导出目录自动生成 GitHub Pages 兼容的 `404.html`，将直达深层路径重定向回 `index.html` 并在引擎启动前用 `history.replaceState` 无感还原原始 URL（保留查询参数） |
| `shader_baker/enabled` | **`true`** | 强烈建议开启；导出时将引擎与材质 SPIR-V 离线烘焙为 WGSL，避免浏览器首帧卡顿 |
| `shader_baker/separate_pack` | **`true`** | 将烘焙着色器拆出独立 `.shaders*.pck` 并自动做 WGSL 词法精简 + 64 MB 窗口 Zstd LDM 压缩（`GDSZ` 容器，常见项目着色器总下载仅 **0.35–0.5 MB**），大幅减小主包体积并支持按设备档位按需下载 |
| `shader_baker/variant_pruning` | **`Automatic`** | 自动裁剪当前项目未使用的引擎变体（如未启用 SDFGI / 纹理流送时跳过对应变体） |
| `shader_baker/webgpu_binding_profiles` | **`Auto (High 48 + Compact 16)`** | 同时烘焙 High-48 与 Compact-16 独立着色器包；浏览器按 GPU 限额只下载匹配的那一份 |
| `rendering/webgpu_fallback_policy` | **`Auto Compact Forward+ / Fallback`** | 三选一：自动选档、严格要求 High-48、或无 WebGPU 时自动跳转外部 WebGL 页面 |
| `rendering/webgl_fallback_url` | 按需填写 | 仅在回退策略选 `Redirect to External WebGL URL` 时必填 |

导出前，导出器会自动读取模板内嵌的 `godot.manifest.json`，校验：
- 模板是否含 WebGPU（防误用官方 WebGL 模板）；
- `threads` / `dlink` 与当前导出预设是否一致；
- `shaderContainerVersion` 是否与当前编辑器烘焙格式版本一致。

---

## 3. High-48 / Compact-16 自动双档与按需分包

WebGPU 核心默认限额仅保证每着色阶段 `16` 张采样纹理与 `8` 个 storage buffer，而传统桌面 Forward+ 布局需要 `48` 张采样纹理。本分支内置了双档自动适配机制：

- **High-48 档**（桌面独显 / Chrome 高限额设备，`maxSampledTexturesPerShaderStage >= 48` 且 `maxStorageBuffersPerShaderStage >= 10`）：
  - 完整保留原版 Forward+ 绑定布局与全部高阶特效（含 SDFGI、完整多 Lightmap/VoxelGI 槽位等）。
  - 浏览器只下载 `index.shaders.pck`（共享着色器）+ `index.shaders_high.pck`。
- **Compact-16 档**（移动端 / 核显 / WebGPU 核心默认限额设备，`tex >= 16` 且 `ssbo >= 8`）：
  - 仍然运行真正的 **`RenderForwardClustered`**（而非退化到 Mobile），通过 `WEBGPU_COMPACT_LAYOUT` 与顶点独占 Push Constant 布局将引擎场景着色器收紧至 `≤ 10` 张采样纹理与 `≤ 8` 个片元 SSBO，保留 **VoxelGI、SSAO、半分辨率 SSR、体积雾、贴花、反射探针、TAA、GPU 粒子与 4.8 Mip 纹理流送** 等核心 Forward+ 特性，并为材质留出纹理槽位。
  - 浏览器只下载 `index.shaders.pck` + `index.shaders_compact.pck`，不下载 `shaders_high.pck`。
- **单档裁剪**：若只面向高配 PC 或只面向轻量全端，可将 `shader_baker/webgpu_binding_profiles` 设为 `High Only` 或 `Compact Only`，只生成单个 `index.shaders.pck`，进一步减小服务端磁盘占用。
- **调试强制切档**：测试时可在页面 URL 追加 `?webgpu_profile=compact` 或 `?webgpu_profile=high`，强制按对应限额申请 `GPUDevice` 并验证渲染与分包加载。

---

## 4. 本地预览与线上部署

不要直接双击 `index.html`（WebGPU 需要安全上下文 `https://` 或 `http://127.0.0.1` / `http://localhost`）。

### 4.1 单线程 / DLink 导出（无需 COOP/COEP）

```powershell
python -m http.server 8060 --bind 127.0.0.1 --directory "E:\path\to\exported_web"
```

访问 `http://127.0.0.1:8060/` 即可。

### 4.2 多线程导出（`threads=yes`，必须开启跨源隔离）

服务器必须返回以下响应头，否则浏览器禁用 `SharedArrayBuffer`：

```http
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp
```

### 4.3 生产部署建议（含 GitHub Pages 静态托管与 `/斜杠` 路由）

- **GitHub Pages 一键最佳实践**：
  1. 模板选 **单线程（`variant/thread_support = false`）**（无需 COOP/COEP 响应头，且完整支持 4.8 Mip 纹理流送与 Compact-16）。
  2. 导出预设开启：`html/precompress_gzip = true`、`html/base_path = "/你的仓库名/"`（个人主页根仓库填 `"/"`）、`html/generate_spa_404 = true`。
  3. 将导出目录推送到 GitHub Pages 分支即可。访客下载体积可从 ~120 MB 降至 **~11.8 MB**（其中全套 Forward+ 烘焙着色器仅 ~0.35–0.50 MB），并可直接分享 `https://<user>.github.io/<repo>/camera/close` 这类深层路径链接。
- **GDScript 响应 `/斜杠` 路由示例**（读取初始路径 + 点击无刷新改地址栏 + 响应浏览器前进/后退）：
  ```gdscript
  var _base_path := "/"
  var _popstate_cb

  func _ready() -> void:
  	if OS.has_feature("web"):
  		_base_path = str(JavaScriptBridge.eval("(typeof GODOT_CONFIG !== 'undefined' && GODOT_CONFIG.basePath) ? GODOT_CONFIG.basePath : '/'"))
  		_popstate_cb = JavaScriptBridge.create_callback(func(_args): _apply_browser_route())
  		JavaScriptBridge.get_interface("window").addEventListener("popstate", _popstate_cb)
  		_apply_browser_route()

  func _apply_browser_route() -> void:
  	var raw := str(JavaScriptBridge.eval("window.location.pathname || '/'"))
  	var rel := ("/" + raw.substr(_base_path.length())) if (_base_path != "/" and raw.begins_with(_base_path)) else raw
  	# 按 rel（例如 "/camera/close"、"/state/night"）切换你的镜头或场景状态

  func navigate(rel_route: String) -> void:
  	if OS.has_feature("web"):
  		var target := _base_path + rel_route.trim_prefix("/") + str(JavaScriptBridge.eval("window.location.search || ''"))
  		JavaScriptBridge.eval("window.history.pushState({}, '', %s)" % [JSON.stringify(target)])
  	_apply_browser_route()
  ```
- **自建服务器（Nginx / Cloudflare 等）**：确保 `.wasm` 响应头为 `Content-Type: application/wasm`；如果未开 `html/precompress_gzip`，建议在服务端对 `.wasm`、`.pck`、`.shaders*.pck`、`.js` 开启 Brotli / Gzip 压缩。
- 每次升级引擎提交重新导出时，保证 `index.js`、`index.wasm`（或 `.gz`）、`index.pck`（或 `.gz`）、`index.shaders*.pck`（或 `.gz`）同步覆盖发布，避免浏览器缓存旧版着色器包导致缓存哈希失配。

---

## 5. 从源码重新构建与打包 `.tpz`

### 5.1 前置环境（Windows）

- Visual Studio 2022（含 C++ 桌面开发工具与 Clang/LLVM）
- Python 3.10+、SCons
- Emscripten SDK `6.0.12`（或 4.0.10+ 支持 `--use-port=emdawnwebgpu` 的版本）

### 5.2 构建顺序（确保全部产物来自同一 Git 提交）

```powershell
# 1. 编译支持 WebGPU Shader Baker 的桌面编辑器
scons platform=windows target=editor webgpu=yes d3d12=no accesskit=no angle=no

# 2. 编译主机端 WGSL 离线转换工具（在 Git Bash 中执行，产物输出到 bin/wgsl_convert_cli.exe）
bash drivers/webgpu/wgsl_cli/build.sh

# 3. 激活 Emscripten 环境后编译所需的 WebGPU 模板（按需选择组合）
scons platform=web target=template_debug   webgpu=yes opengl3=no threads=no  dlink_enabled=no
scons platform=web target=template_release webgpu=yes opengl3=no threads=no  dlink_enabled=no
scons platform=web target=template_debug   webgpu=yes opengl3=no threads=yes dlink_enabled=no
scons platform=web target=template_release webgpu=yes opengl3=no threads=yes dlink_enabled=no
scons platform=web target=template_debug   webgpu=yes opengl3=no threads=no  dlink_enabled=yes
scons platform=web target=template_release webgpu=yes opengl3=no threads=no  dlink_enabled=yes

# 4. 校验清单与提交哈希，并打包为官方格式 .tpz
python platform/web/package_webgpu_tpz.py
```

脚本会自动校验每个模板内的 `godot.manifest.json` 和内嵌 `GODOT_VERSION_HASH` 与当前 Git `HEAD` 一致，然后生成 `bin/Godot_v4.8.1-rc_webgpu_export_templates.tpz`。

---

## 6. 已知限制与实践建议

- **4.8 Mip 纹理流送（`StreamedTexture2D`）**：已完整适配 WebGPU 导出，**单线程（`threads=no`，主循环每帧预算分片）与多线程（`threads=yes`）模板、High-48 与 Compact-16 双档均可直接启用**（在项目设置中开启 `rendering/textures/streaming/enabled = true` 并将贴图导入为 `Texture2D Streamed` / `.stex`）。
- **GI 选型建议**：跨平台（尤其是移动端、集显及 macOS）优先选择 **VoxelGI / LightmapGI**。SDFGI 强依赖高 storage texture 上限，仅在 High-48 高限额设备上启用，Compact-16 档会自动跳过 SDFGI 以保障稳定渲染。
- **同步 GPU 读回**：浏览器不支持阻塞主线程等待 GPU 完成。请避免在渲染循环中高频调用同步 `get_image()` / `texture_get_data()` / `buffer_get_data()`，优先使用异步接口。
- **WebGPU 模板默认不含 WebGL（`opengl3=no`）**：这是为了显著减小 WASM 体积；如果需要兼容不支持 WebGPU 的旧浏览器，可另建一份 WebGL 2 导出并在 WebGPU 导出预设里配置 `rendering/webgpu_fallback_policy = Redirect to External WebGL URL`。
- 更多架构细节、绑定预算分析与移植背景见 [FORWARD_PLUS_WEBGPU.zh-CN.md](./FORWARD_PLUS_WEBGPU.zh-CN.md)。
