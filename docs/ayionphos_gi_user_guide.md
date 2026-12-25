# AyionphosGI 使用指南

AyionphosGI 提供实时漫反射间接光和间接反射。这份指南适用于带有 AyionphosGI 的 Godot 分支。桌面项目请选用 Forward+，网页项目请使用同一提交构建的 Forward+ WebGPU 导出模板。可以用[演示展厅](https://ayia-anna.github.io/gi-on/)观察彩色反弹光和镜面反射。

## 快速启用

1. 在 3D 场景中添加 `WorldEnvironment`，给它的 **Environment** 属性创建或指定一个 `Environment` 资源。
2. 展开资源的 **AyionphosGI** 分组，打开 **Enabled**。第一次使用可以选择 **Live (No Bake)**，添加方向光或自发光材质，先确认能看到间接光。
3. 初次调整时，关闭同一场景中已有的 SDFGI、VoxelGI、LightmapGI、SSIL 和 SSAO，方便判断亮度、色溢和接触阴影来自哪一路。按项目需求逐项加回，并重新检查亮度与性能。
4. 固定曝光和灯光。室内对照可以把 **Ambient Light → Source** 和 **Reflected Light → Source** 设为 **Disabled**，分别观察 AyionphosGI 的间接光和反射。具有天空的环境仍可能通过 GI 射线的天空回退获得天光。

### 选择模式

| Mode | 工作方式 | 适用场景 |
| --- | --- | --- |
| **Live (No Bake)** | 由摄像机附近的实时距离场分层提供世界追踪。 | 快速迭代、宽广场景、希望省去区域烘焙。 |
| **Semi-Baked (High Quality)** | 从 `AyionphosGIVolume` 的稀疏距离场和表面数据追踪，运行时刷新光照。 | 静态几何占主导的室内。有薄隔断或镜面时，可优先检查这种模式的几何细节。 |
| **Hybrid (Auto)** | 先追踪活动 Volume，未命中的射线再交给 Live 路径。场景里没有可用 Volume 时走 Live。 | 希望兼顾室内几何细节与 Volume 外的场景。 |

## 烘焙一个 Volume

1. 添加 `AyionphosGIVolume`，调整 **Size** 和位置，使它包住参与间接光的墙、地面、天花板、主要遮挡物及静态发光体。用 **Size** 改范围，节点缩放保持 `(1, 1, 1)`。
2. 将参与烘焙且可见的网格的 **Global Illumination → Mode** 设为 **Static**。移动门、角色、活动道具等需要从静态烘焙数据排除的网格可选 **Dynamic** 或 **Disabled**。这些物体依然能接收场景中的光照。运行时的屏幕追踪可以利用相机看得到的几何。
3. 选中 Volume，点击 3D 编辑器工具栏的 **Bake AyionphosGI**。首次烘焙保存 `.res`，再保存场景。Volume 的 **Data** 应指向生成的 `AyionphosGIData`。提交和导出项目时把该资源带上。
4. 回到 `WorldEnvironment` 的 **AyionphosGI**，选择 **Semi-Baked (High Quality)**。检查正视和镜中倒影，再走到窗边、门口和房间边缘复查。

烘焙保存静态网格的距离场、表面反照率和自发光。方向光、点光和聚光的间接贡献、反弹光及反射在运行时计算。移动静态网格、修改其反照率、金属度或自发光、调整 Volume 范围或体素大小后，重新烘焙。调整实时灯的颜色、强度、方向以及下面这些环境参数，可以直接查看结果。

| Volume 属性 | 默认值 | 调整方式 |
| --- | --- | --- |
| **Size** | `16 × 8 × 16 m` | 先覆盖一个完整的房间或连通区域，为墙厚、楼板和开口留出体素空间。范围增大会增加烘焙网格的尺寸。 |
| **Voxel Size** | `0.08 m` | 室内可以从 `0.08–0.12 m` 开始。薄隔断、窄缝或镜里轮廓损失明显时，先缩小 Volume 范围，再尝试更小体素。可设范围为 `0.03–0.50 m`。 |
| **Memory Budget MB** | `32` | 用于限制烘焙阶段的砖块数量。超预算时烘焙器会尝试增大实际体素尺寸。运行时还要分配光照图集、表面历史、探针和屏幕缓冲，应在目标设备上测量完整显存用量。 |
| **Data** | 空 | 保存生效的 `AyionphosGIData`。不同区域使用各自的烘焙资源。 |

每次渲染选择一个活动 Volume。优先选择包含相机的有效 Volume，否则选择距相机最近的有效 Volume。相互重叠的 Volume 会发生选择切换，布置时把需要共同遮挡和反弹光的同一区域尽量放在一个 Volume 内。

## WorldEnvironment 参数

下表的默认值来自新建的 `Environment` 资源。建议以当前灯光和曝光为基准，每次只改一个参数。

| 参数 | 默认值 | 含义和调法 |
| --- | --- | --- |
| **Enabled** | 关 | 开关 AyionphosGI。可用它做同机位对照。 |
| **Mode** | **Hybrid (Auto)** | 选择世界追踪路径。按上面的模式表选择，比较性能时固定其他参数。 |
| **Energy** | `1.0` | 同时缩放最终的漫反射间接光与间接反射。先从 `1.0` 开始，每次增减约 `0.1–0.2`。用灯光能量或曝光调整整个画面，用这个参数调整 GI 在画面中的比重。 |
| **Bounce Feedback** | `0.85` | 控制世界辐射缓存中的光回注到表面的比例，影响后续反弹。明亮室内可先试 `0.60–0.75`；彩色光照在阴面过浓时先降低它。界面上限为 `0.95`，当前世界光照计算把有效反馈封顶在 `0.88`。这一回注需要启用 **Use Radiance Cache**。 |
| **Short Range AO Strength** | `1.0` | 控制间接光在接触处的遮蔽和弯曲法线的影响。建议从 `0.7–1.0` 开始，阴角发黑时降低。界面允许到 `2`，当前相关混合权重在着色器中限制为 `0–1`。 |
| **Short Range GI Strength** | `1.0` | 缩放来自屏幕空间的短程反弹光，影响贴近物体的色溢。室内可先试 `0.4–0.8`，设为 `0` 可单独检查这个分量。 |
| **Max Trace Distance** | `64 m` | 世界射线的距离上限。室内可先试 `16–32 m`，确保重要光源、遮挡体和镜面里的物体在有效追踪范围内。屏幕射线和有效缓存接管还有各自的距离限制。 |
| **Sky Leaking** | `0` | 给部分命中射线补入天空辐射。封闭室内用 `0`，需要抬亮室外阴影时从小值试起。墙角出现不合预期的天光时先检查这一项以及墙和门洞的覆盖。 |
| **Max Roughness Glossy** | `0.4` | 低于此粗糙度的表面有机会使用专用的光滑反射追踪。镜面和金属可先用 `0.35–0.45`。调高会让更多像素走专用反射，需检查 GPU 开销。设为 `0` 会关闭该专用路径，较粗糙的间接反射仍可来自屏幕探针。 |
| **Use Radiance Cache** | 开 | 启用世界辐射缓存，为部分远程射线提供辐射度并支持多次反弹回注。日常建议打开。排查漏光、发光斑或光照随相机移动时，可暂时关闭做对照。关闭后部分射线会继续追踪世界，因此速度要实测。 |

### 调整顺序

1. **先定几何覆盖和曝光。** 用两个相隔几米的机位观察同一块墙，并查看镜中物体。薄墙出现串光时检查两侧几何、体素尺寸和 Volume 边界。静态自发光尽量用带面积的网格，极小而强的灯条更容易产生采样噪声。
2. **再定整体能量和反弹。** 用 **Energy** 定整体间接光，用 **Bounce Feedback** 定后续反弹的强度。然后用近景检查 **Short Range AO Strength** 和 **Short Range GI Strength**。
3. **最后定反射范围和设备档位。** 从需要清晰倒影的表面粗糙度出发设置 **Max Roughness Glossy**。在目标分辨率和设备上测量固定镜头和移动镜头的 GPU 帧时间。

如果半烘焙灯光缺少反弹贡献，检查灯光是否把 **Bake Mode** 设为 **Disabled**，以及 **Indirect Energy** 是否为零。自发光材质在场景中会先显示出来，半烘焙世界中的材质变化需要重新烘焙才会反映到 Volume 数据。

### 金属材质需要重新烘焙

静态表面保存的漫反射颜色为线性 `ALBEDO × (1 − METALLIC)`。StandardMaterial3D 使用金属度和所选贴图通道，ORMMaterial3D 读取蓝通道，自定义 Shader 使用 UV2 材质输出中的金属度。遮挡与自发光独立保留。直接光照的高光与屏幕光泽追踪仍由实时材质控制。该近似不模拟金属将光定向反射到附近墙面的光路。

旧版烘焙资源只有已合成的颜色，加载时无法还原金属度。用新版编辑器重新 Bake 并保存数据后才会生效。动态代理另走动态注入路径。

### 透明材质的静态烘焙

修改透明模式、Alpha 或透明贴图后请重新 Bake。已经保存的体素没有原始 Alpha，加载时无法补算。

- StandardMaterial3D 和 ORMMaterial3D 关闭透明时忽略 Alpha。Alpha Scissor 按材质阈值裁剪，保留的部分按不透明处理。
- 普通 Alpha 混合和透明深度预通过使用颜色 Alpha 与反照率贴图 Alpha 的乘积。自定义 Shader 使用材质捕获输出的 Alpha，显式裁剪在捕获时已经转成 0 或 1。
- 静态距离场仍使用二值覆盖。Alpha 低于 0.5 时跳过样本，达到 0.5 后遮挡完整，漫反射和 HDR 自发光各乘一次 Alpha。例如 Alpha 为 0.75、蓝色自发光为 8 时，写入的蓝色自发光为 6。此规则不模拟连续透光，也不会识别用自发光模拟的反射。内置 Alpha Hash 使用相同的静态覆盖近似。
- 动态注入使用独立路径，不应用这里的能量权重。透明材质的实时显示不变。

### 自定义 Shader 的静态烘焙

在 Forward+ 中，把体积内可见的 MeshInstance3D 设为 **GI Mode → Static**，使用 spatial ShaderMaterial，再点击 **Bake**。烘焙器会在 GPU 上执行材质，读取线性 `ALBEDO`、HDR `EMISSION` 和 `ALPHA`。纹理和普通材质 uniform 可直接使用，不要求特定参数名。修改后需要重新烘焙。内置 StandardMaterial3D 和 ORMMaterial3D 沿用原有提取方式。

- 无需为网格展开 UV2。烘焙会临时用 UV2 定位每个三角形，保留原始 UV、顶点色和局部坐标。依赖原始 UV2、实例参数、世界变换、相机、屏幕纹理或时间的效果可能与场景不同。体素位置与朝向仍来自原始网格，顶点位移不会改变遮挡形状。
- 体素只记录有无覆盖。丢弃的片元和输出透明度低于 0.5 的采样点不写入遮挡、颜色或自发光。半透明透射无法连续表达。若全部采样都被裁掉，Volume 会解除旧数据的关联。
- GPU 回读会增加烘焙时间。大网格按批采样，细小纹理可能丢失。无法使用 RenderingDevice 时会警告并采用默认灰色、无自发光材质。动态注入的刷新方式见下文。

## 项目设置和 WebGPU 导出

在 **Project Settings → Rendering → Global Illumination → AyionphosGI** 中选择 **Quality** 和 **Debug Mode**。这两个设置作用于渲染器。

| Quality | 设置值 | 使用建议 |
| --- | --- | --- |
| **Web Low (Fastest)** | `0` | 使用较少的探针方向和半分辨率积分，专用光滑反射关闭。适合先建立低性能设备的基准。 |
| **Web Medium (Balanced)** | `1`，默认 | 网页和桌面性能对照的起点。使用全分辨率积分，并支持专用光滑反射。 |
| **High (Desktop)** | `2` | 提高屏幕探针密度与更新预算。先在目标场景上测量。 |
| **Epic (Ultra)** | `3` | 探针最密，更新预算最高。适合质量对照和高性能设备。 |

使用 **Diffuse Indirect** 查看漫反射间接光，使用 **Specular Indirect** 查看间接反射。**Trace Sources** 可帮助定位一个区域主要在使用屏幕追踪、世界追踪还是辐射缓存。排查结束后切回 **None**。

网页项目使用此分支构建的编辑器与同一提交的 WebGPU 导出模板。导出预设中建议启用 **Shader Baker**，按目标浏览器选择绑定配置，通常从 **Auto (High 48 + Compact 16)** 开始。部署时一起上传 HTML、JS、WASM、资源包以及导出生成的着色器包。浏览器实测时确认日志显示 **WebGPU** 和 **Forward+**。

## 动态体素



把 [dynamic_volume.gd](../tests/ayionphos_gi/dynamic_volume.gd) 复制到项目，挂到已烘焙的 AyionphosGIVolume，将少量低模 MeshInstance3D 拖进 proxies。烘焙前把动态对象设为 GI_MODE_DYNAMIC，已经烘进静态层的物体需要先移出静态烘焙再重新烘焙。也可自行在几何或发光变化时调用 volume.inject_dynamic_meshes(meshes)，参数是 Array[MeshInstance3D]。每次替换全部动态数据，传空数组清除。脚本监听刚体变换、可见性、网格替换和常量发光，原地修改顶点或重新烘焙后应主动重提。

以当前活动体积的局部包围盒划分 48³ 格。BaseMaterial3D 沿用 CPU 常量材质路径。首次全量上传 442376 字节，后续可只传脏区，完全不变时可跳过上传。Semi-Baked 与 Hybrid 中，从屏幕追踪交给烘焙场的漫反射和光泽射线用 DDA 在最近静态命中前测试动态层。空层不分配体素缓冲。动态层不会序列化，每个体积实例独立持有动态状态。

### 动态 ShaderMaterial

Forward+ 下提交使用 spatial ShaderMaterial 的刚体即可启用。默认模式会跟踪普通 uniform、替换的纹理以及发出 `changed` 的纹理内容更新。材质变化后不必重复提交。移动、旋转、更换网格或材质、增删对象时，仍要提交完整列表，可使用上面的脚本。

~~~gdscript
var meshes: Array[MeshInstance3D] = [lamp]
var mat := lamp.get_active_material(0) as ShaderMaterial
volume.inject_dynamic_meshes(meshes)
# 使用 TIME 或连续变化的纹理时，限制每秒采集次数。
volume.set_dynamic_material_update(mat, AyionphosGIVolume.DYNAMIC_MATERIAL_REALTIME, 15)
~~~

| 更新模式 | 使用方式 |
|---|---|
| `DYNAMIC_MATERIAL_AUTO` | 默认。首次采集，随后按材质变化异步刷新。 |
| `DYNAMIC_MATERIAL_CACHED` | 首次采集后复用。需要更新时调用 `volume.refresh_dynamic_material(mat)`。 |
| `DYNAMIC_MATERIAL_REALTIME` | 按指定频率请求更新，范围 1～120 Hz，默认 15 Hz。适合动画纹理、时间或全局参数驱动的效果。 |
| `DYNAMIC_MATERIAL_MANUAL` | 在首次提交前设置。提交后由脚本调用 `volume.refresh_dynamic_material(mat)` 触发首次及后续采集。 |

模式按 Volume 和材质资源设置。相同网格、表面、材质和采样密度的实例共享缓存。移动和旋转复用局部采样，缩放跨越采样密度档位时会重建。所有 Volume 共用队列，每个渲染帧最多发起一批 512×512 的异步采集，读回两张图共最多 3 MiB。大型网格分批排队，整轮完成后一起替换。首次结果返回前使用默认材质，刷新期间保留旧结果。实际频率受帧率、队列和回读延迟限制。用 `volume.get_dynamic_material_stats()` 查看当前缓存表面数 `surfaces`、这些表面的累计提交批数 `captures` 和待完成表面数 `pending`。移除对应缓存后统计随之移除。

每个采样点读取线性反照率、HDR 自发光与透明度。透明度低于 0.5 或被丢弃的采样点不写入体素。发光优先，非发光体素保留漫反射率和投影标志。动态自发光不会写入静态 RC。仍只支持刚体，原始 UV2、世界或实例相关参数、视角相关效果、连续透射和顶点变形有与静态烘焙相同的限制。大网格的首次采样和移动时重新体素化仍需 CPU 时间。参见[动态反弹实验与带宽口径](ayionphos_gi_bounce.md)。


### 额外一次动态反弹

项目设置 `rendering/global_illumination/ayionphos_gi/dynamic_bounce` 默认关闭，修改后重启。关闭时仍可使用动态注入。开启后，动态发光体照亮的烘焙表面可以再向周围反射一次光。当前仅支持 Semi-Baked 和 Hybrid 的烘焙表面命中，最多选取四组发光格，四灯运动与 GPU 开销仍有风险。

## 性能怎么选

先按场景对动态几何和烘焙细节的需求选择模式。体积不会保证帧率提高，静态重照、追踪和缓存更新都需要 GPU 时间。在 [GI Lab](ayionphos_gi_testing.md) 使用 `--suite perf`，同时比较关 GI、Live、Semi-Baked、Hybrid 的静止中位数和移动 P95。桌面 Vulkan 数据不能直接推算网页或移动端耗时。

[文档目录](README.md) · [实现和路线图](ayionphos_gi_review.md)
