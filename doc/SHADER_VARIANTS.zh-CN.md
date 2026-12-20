# Godot 材质静态变体设计 · shader_feature 与 multi_compile

**状态**　文本 spatial Shader 和 VisualShader 已接入静态变体。C3 的验证范围见下文，D 已有首版实现。所有 `: pass(...)` 和 `GD_PASS_*` 示例均留到最后的 E 阶段。

**基线**　Godot 4.8.1 RC，分支 `4.8-webgpu-forward-plus`，提交 `413653a036`。首个完整交付目标是文本 `spatial` Shader、Forward+ 和本分支的 WebGPU 导出。分阶段交付见 [实施顺序](#delivery)。

## 路线图

| 里程碑 | 当前交付 | 后续验收 |
|---|---|---|
| A · 材质静态选择 | 已接入 spatial 文本 Shader、多选一、OFF 开关、Inspector、脚本及资源保存 | 大场景加载和并发编辑压测 |
| B1 · 阶段约束 | 支持无后缀、`_vertex`、`_fragment`，对比备选展开 | 扩充复杂宏和重载回归 |
| B2 · 导出与阶段复用 | Baker 展开 multi_compile，复用阶段产物，支持预留集合与严格清单 | 验证浏览器产物 |
| C1 · 正确性与导出 | 首版已实现。统一严格校验、迁移兼容选项、语义失败回退、更新清单身份、传递导出错误 | 复测条件依赖、增量导出及冷启动 |
| C2 · 编译和编辑器 | 首版已实现。调用图检查、异步切换、预热、缓存淘汰、预算、报告和编辑器工具 | 补齐来源追踪、性能数据和交互验收 |
| C3 · 跨平台验收 | 已验证 Windows 独立调试模板三条路径、Chrome WebGPU High / Compact 与并发切换 | 补充移动实体设备、发布模板和长时间内存追踪 |
| D · VisualShader 静态开关节点 | 已接入二选一、枚举多选一、嵌套选择、共享依赖和材质预留 | 扩展组函数、参数引用和节点预览 |
| D1 · 按组查询静态选择 | 已接入 `feature(GROUP, OPTION)`、参数补全和 VisualShader 代码生成。无歧义旧宏继续可用 | E 复用同一查询语法 |
| E · 分 Pass 变体及各后端适配（最后） | 待实现。当前解析器拒绝 Pass 限定 | 先接入 Forward+，再验证 Mobile、GLES3 及各导出目标 |

### C1、C2 实现边界

- [材质选择](../scene/resources/material.cpp)的脚本接口和存储属性共用严格检查。替换 Shader 时迁移同名兼容值，失效覆盖可用 `has_invalid_shader_features()` 检查。语义校验失败保留可用程序，驱动编译和管线创建仍可能在后续失败。
- [清单](../scene/resources/shader.cpp)使用外部 .gdshader 路径、有效源码摘要、已跟踪的 include 路径与摘要、按名称排序的 shader_feature 选择。内嵌资源忽略转换后可能变化的子资源路径。未激活分支独有的依赖仍需单独回归。严格导出跳过历史缓存导入及编辑器存活版本扫描。
- [阶段检查](../servers/rendering/shader_preprocessor.cpp)利用 ShaderLanguage 的函数调用图判断可达性，比较展开后的声明和函数。无法获得解析信息时回退到文本检查。备选预处理失败报告 SF001，跨阶段影响报告 SF002。尚不能逐层定位宏、include 与调用来源。
- 同一 Shader 的相同组合并发构建通过分组锁复用，版本变化时丢弃旧结果。材质缓存按条目数淘汰，活跃引用可能使其暂时超限。[RD 阶段缓存](../servers/rendering/rendering_device.cpp)在进程内复用符合条件的 SPIR-V，尚无统一的 GPU 内存预算或 PSO 统计。
- [Shader 编辑器](../editor/shader/shader_text_editor.cpp)提供逐组预览、From Material、Validate All 和 Reserve。读取材质时在 Inspector 中选中使用同一 Shader 的材质。预留时可选中已有集合，或检查新建的集合并手动保存。全组合检查同步执行，大组合数可能阻塞编辑器。

### D1 · 按组查询静态选择

在 `#if` 和 `#elif` 中用 `feature(组名, 选项名)` 查询当前选择。两个参数都是声明中的标识符，不加引号，也不按下划线拆分。它在预处理阶段返回布尔值，可与 `!`、`&&`、`||` 和括号组合。两种声明策略及其阶段后缀共用该语法。

```glsl
shader_type spatial;
#pragma shader_feature A_B C D
#pragma multi_compile A B_C D

void fragment() {
#if feature(A_B, C) && feature(A, B_C)
    ALBEDO = vec3(1.0, 1.0, 0.0);
#elif feature(A_B, C)
    ALBEDO = vec3(1.0, 0.0, 0.0);
#elif !feature(A, D)
    ALBEDO = vec3(0.0, 1.0, 0.0);
#else
    ALBEDO = vec3(0.0);
#endif
}
```

默认选择为 C 和 B_C，输出黄色。调用 `mat.set_shader_features({"A_B": "D", "A": "B_C"})` 后输出绿色。将第二个声明换成 `shader_feature` 后查询写法不变，严格导出须按完整组合预留。

- `A_B + C` 和 `A + B_C` 都能拼成 `A_B_C`。两个声明可以共存，但引用 `#ifdef A_B_C`、`#ifndef A_B_C`、`defined(A_B_C)` 或直接使用该宏会报歧义错误。即使只选中其中一个，拼写仍有歧义。旧宏 `A_B_D` 和 `A_D` 仍然可用。
- 查询未知组、未知选项或参数数量错误会在条件处报错。编辑器在第一个参数提示已声明组，在逗号后只提示该组的选项。已有自定义宏 `feature` 时保留宏行为，使用内建查询前请将该宏改名。
- VisualShader 主图的静态开关和上游分支裁剪均生成这种查询。材质 API、存储格式和预留规则不变。旧引擎无法解析新条件，导出前请同步重编模板。

**D1 验证记录**　ShaderPreprocessor、ShaderMaterial 和 VisualShader 共 19 个原生用例、187 个断言通过。将上例两个组都声明为 shader_feature，在 Vulkan Forward+ 的 unshaded 材质上依次读到黄、红、绿、黑。可视化图的两个四选一组通过全部 16 个组合检查。另用带拼写冲突的嵌套图导出 Windows 和单线程 WebGPU 调试包，Windows Forward+、Chrome High 和 Compact 各通过 10 次颜色采样，未预留项按预期触发 SF005。

### D · VisualShader 静态开关节点

在 spatial 主图的 Conditional / Functions 中添加 `StaticSwitch`。默认组为 FEATURE，选项为 OFF、ON。将 Feature Group 改为 STYLE，Options 改为 RED、GREEN、BLUE，Port Type 设为 Vector3，然后按顺序接入颜色并连接到 Albedo。在 ShaderMaterial 的 Shader Features 中切换，或调用 `mat.set_shader_feature("STYLE", "BLUE")`。端口按索引连接，重排选项时一并检查连线。

Policy 选 Shader Feature 或 Multi Compile，Stage 选 All、Vertex 或 Fragment。名称规则与文本指令相同。相同组只生成一条声明，策略、阶段或选项顺序冲突时报告节点编号。首项为默认，单节点缩略图也使用首项，完整材质预览反映实际选择。

[图生成器](../modules/visual_shader/visual_shader.cpp)按消费者到输入的顺序传播条件。任一已选路径需要某输入时保留该输入，并只生成一次。节点局部计算与直接生成的 uniform 一起裁剪。独立的全局表达式、ParameterRef 提前生成的声明和共享函数定义仍可能保留。首版只支持主图，端口允许标量、向量、布尔和变换，采样器可在上游采样后接入。预留和导出沿用 ShaderMaterial 与 ShaderVariantCollection。

使用调试编辑器在空工程运行 `godot --headless --path <工程目录> --script <仓库>/modules/visual_shader/tests/test_static_switch.gd --quit-after 10`。成功时输出 `PASS static switch`。脚本检查嵌套开关、同名组复用、参数裁剪、共享分支和材质重载。

**范围说明**　当前支持 spatial 文本和可视化 Shader。其他 Shader 类型、全局关键字覆盖和自由定义绘制任务仍在范围外。E 只负责既有渲染任务的变体选择。

### 现版本可直接使用的例子

```glsl
shader_type spatial;
#pragma shader_feature_vertex WIND OFF ON
#pragma shader_feature_fragment STYLE PLAIN TINT DETAIL
#pragma multi_compile_fragment QUALITY LOW HIGH

#ifdef STYLE_DETAIL
uniform sampler2D detail_tex : source_color;
#endif
void vertex() {
#ifdef WIND_ON
    VERTEX.x += sin(TIME) * 0.05;
#endif
}
void fragment() {
    ALBEDO = vec3(1.0);
#ifdef STYLE_TINT
    ALBEDO *= vec3(0.6, 0.8, 1.0);
#elif defined(STYLE_DETAIL)
    ALBEDO *= texture(detail_tex, UV).rgb;
#endif
#ifdef QUALITY_HIGH
    ROUGHNESS = 0.3;
#endif
}
```

在 ShaderMaterial 的 Shader Features 中选择，或同步调用 `mat.set_shader_features({"WIND": "ON", "STYLE": "DETAIL"})`。隐藏属性 `shader_feature_values` 保存非默认值。阶段检查会读取备选项中的 include，应保证文件存在。

```gdscript
func select_detail(mat: ShaderMaterial) -> void:
    var id := mat.request_shader_features({"STYLE": "DETAIL"})
    if id < 0:
        push_error(error_string(-id))
```

请求前连接 `shader_features_applied(id)` 和 `shader_features_failed(id, error)`。正数表示已接收，只有最新请求在主线程发布，过期请求报告 `ERR_SKIP`。准备期间继续使用原选择。`ShaderVariantCollection.warm_up(index)` 预热单项，省略参数预热全部，返回准备数量和失败索引。`clear_warmup()` 释放预热持有的引用。预热不保证具体几何和附件对应的 PSO 已创建。

**导出**　将预留材质放入 ShaderVariantCollection 的 `materials` 并确保集合随包导出。开启 Shader Baker 展开每个可达元组的 multi_compile 轴。严格模式需主动开启 `rendering/shader_compiler/strict_shader_features`。带 RD 模块的编辑器写入 `res://.godot/shader_features.list`。multi_compile 不参与清单拒绝判定。请重编同版本模板并重新导出。编辑器允许自由预览，严格包内脚本请求未预留组合返回 ERR_UNAVAILABLE。

**预算与诊断**　以下设置均位于 `rendering/shader_compiler/`。

| 设置 | 默认值 | 用途 |
|---|---:|---|
| variant_budget | 65536 | 导出限制每个元组的 multi_compile 展开数量。validate_shader_variants() 按全部轴的乘积先检查预算，再验证允许的组合 |
| variant_warning_threshold | 256 | 展开数量警告阈值 |
| variant_cache_limit | 64 | 每个 Shader 非默认组合的缓存软上限 |

`shader.get_variant_stats()` 返回组合数、缓存条目、命中、未命中、淘汰和最近错误。Baker 在导出缓存目录 `shader_baker/<平台>/<驱动>/variant_report.txt` 记录保留元组、阶段复用、去重后请求和生成的缓存字节。字节数为压缩前统计，阶段请求数也不能直接当作驱动编译次数。

### A、B 首版验证记录

- 用 `tests=yes` 编译 Windows 编辑器，执行 `godot --headless --test "--test-case=*ShaderPreprocessor*,*ShaderMaterial*"`。本次 12 个用例、49 个断言通过。覆盖 [预处理器](../tests/servers/rendering/test_shader_preprocessor.cpp) 及 [共享变体和独立材质参数](../tests/scene/test_shader_features.cpp)。
- 在 RTX 3080 Ti 上分别以 Vulkan Forward+、Vulkan Mobile、OpenGL Compatibility 绘制 unshaded 立方体。连续切换片元三选一、顶点开关和 multi_compile 选项，中心像素按预期依次为红、绿、蓝、白、红。这里只验证普通绘制，不涉及阶段 E 的独立 Pass。
- 验证文本及二进制资源往返、材质复制、热重载与隐藏参数恢复。使用 Windows Desktop 预设成功生成 Vulkan Shader Baker 缓存。用编辑器的 `--main-pack` 运行严格清单 ZIP，验证允许 multi_compile 切换、拒绝未预留的 shader_feature 元组以及恢复默认组合。未在独立导出模板或浏览器上运行。

### C1、C2 首版验证记录

- Windows x86_64 编辑器使用上述原生测试过滤器，14 个用例、59 个断言全部通过。随后关闭 tests 重新编译，并用常规编辑器执行以下检查。
- 连续请求 TINT 和 DETAIL，仅 DETAIL 发布，前一个请求收到 ERR_SKIP。逐项预热成功，语义错误未改变原选择。12 个组合全部通过，缓存软上限设为 2 时发生 10 次淘汰。将校验预算降至 3 后正确报告超限。
- 在 RTX 3080 Ti 上复测 Vulkan Forward+、Vulkan Mobile、OpenGL Compatibility，三条路径的中心像素均依次为红、绿、蓝、白、红。
- Windows Vulkan 严格导出成功。本次 variant_report.txt 记录 5 个保留元组、65 次阶段命中、752 个去重后请求和 6,028,576 字节缓存。编辑器加载 ZIP 后，公开接口和存储属性均拒绝未预留选项，保留 DETAIL。另用预算 1 导出包含两个 QUALITY 选项的项目，收到 SF006，进程按预期返回 1。
- 以上未覆盖独立模板、浏览器、长时间并发压力或编辑器按钮的人工交互验收。

### C3、D 验证矩阵

用同一份 spatial 主图测试嵌套组合。STYLE 为片元四选一，WHITE 为 multi_compile 二选一。编辑器检查 8 个组合，严格包只预留 RED、GREEN、BLUE，仍允许两种 WHITE 值。每条路径重载绿色材质，连续两轮读取红、绿、蓝、白、红，再请求未预留的 EXTRA，预期返回 ERR_UNAVAILABLE 并报告 SF005。

| 调试模板与设备 | 观测 |
|---|---|
| Windows x86_64 · RTX 3080 Ti · Vulkan Forward+ | 10 次中心像素正确。首轮 359 ms，第二轮 331 ms |
| 同机 Vulkan Mobile | 10 次正确。首轮 702 ms，第二轮 331 ms |
| 同机 OpenGL Compatibility | 10 次正确。首轮 1166 ms，第二轮 333 ms |
| Chrome 159 · WebGPU High | 协商 48 个采样纹理、16 个存储缓冲、8 个存储纹理。下载共享包和 High 包，10 次截图采样正确 |
| Chrome 159 · WebGPU Compact | 强制 compact 后协商 16、8、4。下载共享包和 Compact 包，10 次截图采样正确 |

Windows 每轮执行 5 次切换，每次等待 4 帧并读回像素。计时包含呈现和读回，首轮未清空驱动缓存，不能视为纯编译时间。Forward+ 首轮程序缓存未命中 3 次、命中 1 次，第二轮新增 3 次命中、未命中数不变。默认选择不占用额外缓存条目。并发脚本向共享同一张图的 128 个材质各提交 4 次请求，128 个最新请求生效，384 个返回 ERR_SKIP。

Web 使用单线程、无扩展的调试模板与双档导出，在同一台 Windows 机器上通过 `?webgpu_profile=high` 和 `?webgpu_profile=compact` 验证。另有共用的延迟加载资源文件。Compact 测试暴露出 AyionphosGI 降噪管线需要 5 个存储纹理的问题。设备上限不足时跳过初始化和绘制，主动请求该效果时输出一次警告。尚未测试低端实体设备、发布模板、长时间内存增长与完整编辑器撤销流程。

WebGPU 退出回归覆盖异步预热和队列完成回调。单线程模板销毁驱动前等待在途回调，最长 5 秒，清理阶段不再启动预热或注册新的帧完成回调。同步对象按未完成回调数释放。两档各重跑两次，每次在测试完成后继续观察 6.2 秒，未再出现 WebGPU 校验异常或 WASM 退出断言。退出等待使用当前 Emscripten 的 runtimeKeepaliveCounter，升级工具链后需复验。

## 1. 设计结论

材质作者声明互斥选项，每个 ShaderMaterial 独立选择一项。引擎在编译 Godot Shader 语言之前消除未选分支。渲染器按已有绘制任务选用相应程序。一个材质仍然只有一个对外的 Material RID。

| 作者要表达的意图 | 拟议写法 | 直接影响 |
|---|---|---|
| 三选一，随材质使用情况导出 | `#pragma shader_feature STYLE PBR TOON FLAT` | Inspector 一个下拉框 |
| 只改变顶点逻辑 | `#pragma shader_feature_vertex WIND OFF BEND GUST` | 只允许影响顶点入口及其专用依赖 |
| 只给颜色阶段增加片元资源 | `#pragma shader_feature_fragment RIM OFF ON : pass(color)` | 阴影和深度不含该轴，也不声明对应贴图 |
| 运行时要在阴影的三档算法之间切换 | `#pragma multi_compile_fragment MASK HARD SOFT DITHER : pass(shadow)` | 保留适用阴影组合，仍受目标能力和有效性约束 |
| 给深度和阴影共用一个选项 | `#pragma multi_compile_vertex LOD FULL CHEAP : pass(depth, shadow)` | 两个 Pass 读同一个值。用于形变时须满足第 4 节的一致性规则 |
| 再画一次外轮廓 | 引用另一个 `Material.next_pass` | 新增绘制，第二个材质可有自己的静态选项 |

**三个独立维度**　`shader_feature` / `multi_compile` 决定导出保留集合，`_vertex` / `_fragment` 约束代码依赖，`pass(...)` 决定在哪些既有绘制任务中生效。各维度可以组合。阶段后缀不承诺让 GPU 管线数按比例下降。

**本期边界**　不增加自由命名的渲染任务、任意附件或渲染图调度，不开放全局关键字覆盖，不改变 `ShaderMaterial.set_shader_parameter()` 的动态语义。多选一用一个枚举表达，不把 N 个互斥选项展开成 N 个布尔量。

## 2. 作者视角

### 2.1 一个完整的植被材质

以下是目标语法。树叶随风摆动，颜色可选三档，阴影可独立切换更便宜的裁剪贴图。关闭颜色细节后，`detail_tex` 从所有生效的接口移除。

```glsl
shader_type spatial;
#pragma shader_feature_vertex WIND OFF BEND
#pragma shader_feature_fragment SURFACE PLAIN TINT DETAIL : pass(color)
#pragma multi_compile_fragment SHADOW_MASK BASE PROXY : pass(shadow)

uniform sampler2D base_tex : source_color, hint_default_white;
uniform float cutoff : hint_range(0.0, 1.0) = 0.5;

#ifdef WIND_BEND
uniform float strength = 0.05;
#endif
#ifdef SURFACE_TINT
uniform vec4 tint : source_color = vec4(1.0);
#endif
#ifdef SURFACE_DETAIL
uniform sampler2D detail_tex : source_color, hint_default_white;
#endif
#ifdef SHADOW_MASK_PROXY
uniform sampler2D shadow_tex : hint_default_white;
#endif

void vertex() {
#ifdef WIND_BEND
    VERTEX.x += sin(TIME + VERTEX.y) * strength * UV.y;
#endif
}

void fragment() {
#ifdef SHADOW_MASK_PROXY
    float coverage = texture(shadow_tex, UV).r;
#else
    vec4 base = texture(base_tex, UV);
    float coverage = base.a;
#endif
    ALPHA = coverage;
    ALPHA_SCISSOR_THRESHOLD = cutoff;

#ifdef GD_PASS_COLOR
    ALBEDO = base.rgb;
    #ifdef SURFACE_TINT
        ALBEDO *= tint.rgb;
    #elif defined(SURFACE_DETAIL)
        ALBEDO *= texture(detail_tex, UV * 4.0).rgb;
    #endif
#else
    // 烘焙材质和 SDF 等路径仍可使用基础色。
    #if defined(GD_PASS_MATERIAL) || defined(GD_PASS_SDF)
        ALBEDO = base.rgb;
    #endif
#endif
}
```

`SHADOW_MASK_PROXY` 仅在 `shadow` 生效，故颜色路径总能访问 `base`。例子刻意把 `base_tex` 声明放在所有 Pass，方便展示“裁掉采样”和“裁掉绑定”的差别。若要连代理阴影的基础贴图声明一起移除，将该声明包进 `#ifndef SHADOW_MASK_PROXY`。代理贴图需要作者赋值，默认白色会产生完整轮廓。风使用顶点时间，必须覆盖所有顶点位置相关路径。

| 实际选择为 BEND / DETAIL / PROXY | 选中的宏，不含内置宏 | 活跃的材质参数 |
|---|---|---|
| color | `WIND_BEND`、`SURFACE_DETAIL` | base_tex、cutoff、strength、detail_tex |
| shadow | `WIND_BEND`、`SHADOW_MASK_PROXY` | base_tex、cutoff、strength、shadow_tex |
| depth、depth_normal、material、sdf、motion 各自适用时 | `WIND_BEND` | base_tex、cutoff、strength |

### 2.2 Inspector 和脚本

```text
ShaderMaterial
  Shader                   foliage.gdshader
  Shader Features
    Wind                    [x]           Vertex · All
    Surface                 [Detail ▾]    Fragment · Color
    Shadow Mask             [Proxy ▾]     Fragment · Shadow · Keep all
  Shader Parameters
    Base Tex                [Texture2D]
    Cutoff                  0.5
    Strength                0.05
    Detail Tex              [Texture2D]    Color
    Shadow Tex              [Texture2D]    Shadow
```

```gdscript
var status := mat.set_shader_features({
    &"WIND": &"BEND",
    &"SURFACE": &"DETAIL",
    &"SHADOW_MASK": &"PROXY",
})
if status != OK:
    push_error("Static shader selection rejected")
mat.set_shader_parameter(&"cutoff", 0.42)
```

静态选择会引发程序重绑定和可能的首次编译，适合材质编辑、装备切换或画质档位变更。逐帧数值仍走 uniform。共享同一个 ShaderMaterial 的物体共同变化，独立选择要使用不同材质资源。实例 uniform 不能选择静态变体。

## 3. 语法与精确定义

```ebnf
declaration = "#pragma" directive group option option { option } [ scope ] EOL
directive   = "shader_feature" | "shader_feature_vertex" | "shader_feature_fragment"
            | "multi_compile"  | "multi_compile_vertex"  | "multi_compile_fragment"
scope       = ":" "pass" "(" pass_id { "," pass_id } ")"
pass_id     = "color" | "depth" | "depth_normal" | "shadow" | "material" | "sdf" | "motion"
group       = identifier
option      = identifier
identifier  = [A-Z][A-Z0-9_]*
```

1. 声明区位于主文件 `shader_type spatial;` 之后、首个其他语句或其他预处理指令之前。允许空行和注释。每行一个声明，沿用预处理器的逻辑行规则。禁止在条件区、函数和 include 内声明，避免选择改变选项表。include 内可以读取已声明的宏。`disable_preprocessor` 与静态声明互斥。无新指令的 Shader 完整保留旧路径。
2. 组名和选项区分大小写，第一项为默认。每组至少两项，选项不能重复，组名在整个文件中唯一。限定为大写 ASCII，禁止保留前缀 `GD_`。两项且首项为 `OFF` 时用复选框，勾选代表第二项，其余用下拉框。脚本和磁盘始终使用符号名。
3. 每个有效组恰好选中一项，`OFF` 也是明确的选项。优先使用 `#if feature(RIM, OFF)`。仅当选中项的 `GROUP_OPTION` 拼写唯一时，才额外定义值为 `1` 的兼容宏。禁止以 `#define` / `#undef` 覆盖任何生成名，包括未选项和歧义名。
4. 省略 `pass(...)` 表示所有适用 Pass。列表取并集，空集、重复项和未知名字报错。同一组跨 Pass 的值一致。若需要独立选值，声明两个不同组，例如 `COLOR_QUALITY` 和 `SHADOW_QUALITY`。不把无关组的默认值带进目标 Pass。
5. 每次按逻辑 Pass 预处理时仅定义一个 `GD_PASS_<大写名>`，值为 `1`。在有静态声明或显式使用保留 Pass 宏的新路径中启用。旧文件若已自行定义同名宏且无新 pragma，保持原解释并提示迁移。裸 `GD_PASS_*` 的新用法通过词法扫描识别，包含 include 依赖。未知保留名在新路径中报错。
6. 无后缀允许顶点、片元及共享代码使用。`_vertex` 限定 `vertex()`。`_fragment` 限定 `fragment()` 和 `light()`，可经专用辅助函数间接调用。阶段限定是前端静态检查，不把同一个文件按两个不一致的接口分别解析。具体限制见第 5 节。
7. 两类 pragma 都是材质局部组。与 Unity 的差异包括显式组名、显式默认项、无隐式空选项、无 `_` 占位符、无 `_local` 或全局覆盖。Unity 的 `#pragma shader_feature_fragment RED GREEN BLUE` 应迁移为 `#pragma shader_feature_fragment COLOR RED GREEN BLUE` 并引用 `COLOR_RED` 等。迁移工具不能直接照搬无组名列表。

> **可移植性**　Unity 的 [阶段后缀文档](https://docs.unity3d.com/6000.0/Documentation/Manual/shader-variant-stripping.html) 说明其后缀在 OpenGL、OpenGL ES、Vulkan 上不产生相同的优化。本方案把阶段使用规则放在 Godot 前端，各后端可共享验证结果。实际编译复用由最终阶段源码和接口决定。

## 4. Pass 的含义与渲染边界

### 4.1 逻辑 Pass 映射

新增渲染器共享的 `ShaderPassKind` 枚举和 `get_supported_passes(target)`。下表是目标映射，列名表示渲染方法，WebGPU Forward+ 走第一列。真实任务是否发生仍由场景和渲染器决定。

| 逻辑 Pass | Forward+ | Mobile | Compatibility |
|---|---|---|---|
| `color` | `PASS_MODE_COLOR`，含透明、反射探针颜色及写速度的颜色变体 | `COLOR`、`COLOR_TRANSPARENT` | `COLOR`、`COLOR_TRANSPARENT`，含额外灯光循环 |
| `depth` | 普通 `DEPTH`，包括使用该模式的探针深度 | 无独立对应模式 | `DEPTH` |
| `depth_normal` | `DEPTH_NORMAL_ROUGHNESS` 及其 `VOXEL_GI` 版本 | 无 | 无 |
| `shadow` | `SHADOW`、`SHADOW_DP` | `SHADOW`、`SHADOW_DP` | `SHADOW` |
| `material` | `DEPTH_MATERIAL` | `DEPTH_MATERIAL` | `MATERIAL` |
| `sdf` | `SDF` | 无 | 无 |
| `motion` | 无独立任务，速度输出随 `color` | `MOTION_VECTORS` | `MOTION_VECTORS` |

表中缩写省略 `PASS_MODE_`。`depth` 不包含 `depth_normal`。覆盖所有相机深度预通过要写 `pass(depth, depth_normal)`。多视图、双抛物面、光照贴图、VoxelGI、ubershader、紧凑绑定等仍是引擎内部维度。`pass(color)` 不会排除透明或探针。Forward+ 想仅修改速度输出，需要另行设计输出能力标志，不能用 `pass(motion)` 代替。

**能力规则**　已适配的后端中，某组与目标 Pass 集合交集为空时保留序列化值、在 Inspector 标灰并警告，该目标不展开这一组。存在部分交集时只取交集。尚未实现 Pass 路由的后端遇到需要分 Pass 的文件，预览及导出明确报错，禁止静默退化成颜色程序。无线性对应关系的渲染任务不自动映射。Dummy 可验证所有逻辑输入，不宣称有真实绘制能力。

### 4.2 谁决定是否绘制

以 `color` 的编译反射及现有渲染规则决定队列、深度参与和投影资格。对象投影开关、材质覆盖、深度测试和透明规则继续生效。`pass(shadow)` 只改变**已经允许投影**的绘制。不能让原本不投影的透明物体凭此加入阴影列表。反过来，阴影程序写 `ALPHA` 不得把颜色程序误分到透明队列。自定义强制投影或禁用某个 Pass 需另设调度 API。

- `shader_type` 必须固定。`render_mode`、模板测试配置、实例 uniform 布局在同一材质选择的所有 Pass 中一致。可用无后缀且覆盖全部 Pass 的组切换渲染状态。禁止阶段限定组及 Pass 条件改变这些声明。实例参数显式索引、类型和数组长度需跨选择稳定。
- 默认要求 `color`、`depth`、`depth_normal`、独立 `motion` 使用相同的顶点位置和可见性计算。包括 `VERTEX`、`POSITION`、矩阵写入、`DEPTH`、`discard`、Alpha Scissor/Hash、裁剪所读的函数和资源。相关选项应无 Pass 限定，切勿把风动画仅放到颜色任务。
- 在编译器记录上述写入的依赖闭包，包括控制条件、函数调用和 varying 的生产者。按源位置归一化表达式和依赖后比较，不比较整段片元源码。无法证明一致时给出差异位置并拒绝构建。初版可保守禁止这些写入直接或间接受相机各 Pass 可见性不同的条件控制。`ALPHA` 仅用于混合且不参加深度覆盖时，按颜色规则单独处理。
- `shadow` 允许显式不同的形变和遮罩，例如代理剪影。差异给出预览提示，禁止未经证明沿用默认材质和简化 shadow mesh。`material`、`sdf` 独立验证需要的输出，颜色专用特效不会自动进入烘焙。示例中代理阴影与颜色不同，但几个相机路径的覆盖率相同。
- 引擎每次查询某 Pass 的顶点输入、动画标志、资源读取、法线和切线需求时使用该 Pass 的分析结果。场景级 `is_animated` 等保守取相关 Pass 并集。阴影共享资格从真正的阴影程序求得，普通深度单独求值。写顶点、丢弃像素、修改覆盖率或需要特有输入时，不走不兼容的简化路径。

### 4.3 能否像 ShaderLab 那样写多个 Pass

本方案的 `: pass(...)` 可以给一个内置任务指定专用逻辑和资源。它不会添加 draw call。Unity [ShaderLab Pass](https://docs.unity3d.com/6000.0/Documentation/Manual/SL-Pass.html) 还可分别指定程序和渲染状态。Godot 如需描边、壳层等额外绘制，现有 [Material.next_pass](classes/Material.xml#L53) 可连接另一份 ShaderMaterial。每份材质独立收集变体，遵循现有排序，不能依赖两次绘制紧邻。

未来若确需单文件多 Pass，建议独立设计 `MaterialPass` 子资源，显式记录入口、状态、插入点、附件读写、排序和覆盖规则。先将同一颜色目标上的额外绘制编译成材质链。要求固定先后、读写中间目标或新增阴影阶段时，需在渲染器登记任务、做资源依赖和同步验证。保留逻辑 Pass 枚举的含义，不把任意字符串当作可执行任务。

## 5. 编译器架构

### 5.1 为什么选“每个逻辑 Pass 一份完整源码”

现有 [Shader::set_code](../scene/resources/shader.cpp#L83) 在资源层展开 include，之后才交给 RenderingServer。[ShaderCompiler](../servers/rendering/shader_compiler.cpp#L704) 在同一次分析中建立顶点和片元 varying、共享 uniform 布局以及函数依赖。[Forward+ 的 set_code](../servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.cpp#L125) 会记录 `ALPHA`、`DISCARD`、法线、时间等用法，随后组装 ShaderRD 版本。

因此按 Pass 在语义分析**之前**展开静态分支，保留一次完整的前端解析。仅向底层 GLSL 注入宏会让队列、贴图布局和使用标志看到错误分支。把两个独立预处理结果的 vertex 和 fragment 直接拼接也可能破坏共享接口。

```mermaid
flowchart TD
    A["Shader 源文件与 include"] --> B["声明表和依赖快照"]
    B --> C["材质选择与目标能力"]
    C --> D["按逻辑 Pass 过滤选项"]
    D --> E["预处理完整源码并保留条件来源"]
    E --> F["语言检查、阶段验证、接口反射"]
    F --> G["各 Pass 程序与材质参数并集"]
    G --> H["绑定到同一 Material RID"]
    H --> I["Surface 选择程序、几何和绑定"]
    I --> J["引擎内部变体与 Pipeline"]
    G --> K["导出清单及 Shader Baker"]
```

### 5.2 预处理器和语言检查

**声明与展开分开。** 在 [ShaderPreprocessor](../servers/rendering/shader_preprocessor.cpp#L786) 增加共享声明读取器，供加载、编辑器、导出使用。不要用正则扫描注释和 disabled 区域。声明经处理后保留原始换行。对没有相关语法的旧 Shader 保留原有入口和开销特征。

| 过程 | 输入与输出 | 必须保留的约束 |
|---|---|---|
| `collect_features` | 主文件 → 有序组选项、默认值、阶段掩码、Pass 掩码、源位置 | 类型固定、重名检测、生成宏名冲突检测 |
| `resolve` | 声明表、材质覆盖、目标能力 → 完整选择 | 只接受已知名，不按字典迭代顺序生成键 |
| `project` | 完整选择、逻辑 Pass → 有效组选项及只读宏 | 过滤后再缓存，不展开无关组 |
| `preprocess` | 原文、文件路径、目标上下文、宏表 → 完整源码、行映射、依赖、条件来源 | 与现有 include 相对路径、循环检查、渲染器宏一致 |
| `analyze` | 完整源码与条件来源 → AST、阶段依赖、Pass 输出、反射 | 前端使用与实际编译相同的语言和目标选项 |
| `link_passes` | 一组分析结果 → 逻辑材质接口、各 Pass 参数映射、调度标志 | 校验同名参数和可见性，所有检查通过才发布 |

`ShaderPreprocessor::State` 增加只读上下文，`preprocess_for_editor` 和普通 `preprocess` 使用同一入口。沿用 [process_include](../servers/rendering/shader_preprocessor.cpp#L685) 的依赖追踪。记录条件选中的 include，依赖索引为所有存活变体的并集并按使用者增减引用。编辑器还扫描潜在 include 路径供补全和文件变更提示。不因未选分支缺少文件破坏有效变体。导出须携带所有保留组合实际读取的 include，允许运行时自由编译时还要收集所有可能路径或要求显式登记。

### 5.3 后缀怎样做到可验证

采用**源码级依赖限制**。同一 Pass 有一份预处理结果，不能通过阶段限定组修改另一阶段的可达用户代码。它不保证另一阶段原生源码逐字不变。例如片元新增法线贴图可能要求顶点输出切线。

1. 预处理器给输出 token 范围附上控制它的组集合和原文件行号。追踪 `#ifdef`、`#ifndef`、`defined`、`#elif`、`#else`、嵌套 include、宏替换和条件定义。即使测试的宏没有定义，仍按声明表记录依赖。`#else` 必须继承前面所有谓词。禁止通过局部宏别名绕过检查。
2. 在 [ShaderLanguage](../servers/rendering/shader_language.h) 的函数与符号信息上，从 `vertex` 传播 V，从 `fragment`、`light` 传播 F。沿调用、常量、类型、uniform 使用和表达式传播直到稳定。共享 helper 的使用掩码为 V|F。条件控制的声明、初始化和实际读写都要参与。阶段限定组不得改变入口签名、跨阶段 varying、全局或实例 uniform、渲染状态。
3. 对每处依赖检查 `used_stages ⊆ allowed_stages`。允许只被片元读的条件 sampler 和只被顶点读的条件标量。共享 helper 中直接读取 `_fragment` 组报错，建议拆分 helper 或去掉后缀。对没有输出 token 的删除分支，记录条件边界与所属函数，避免空分支漏检。无法可靠追踪的 token 拼接或跨声明条件先拒绝并给出修复建议。
4. 每个被请求或导出保留的组合均检查。编辑器“验证全部”可预算内枚举未用组合。未检查组合不能标为通过。保留后缀时若仅原生接口发生变化，允许重新编译关联阶段，报告中解释原因。

### 5.4 实际可以复用什么

```text
PassInputKey = (Shader identity, generation, target context, pass, active choices)
ProgramKey   = (expanded source, target compilation environment, schema version)
StageKey     = (stage, final native stage source, compiler + flags, target ABI, layout signature)
PipelineKey  = (program identity, engine variant, specialization, vertex format,
                framebuffer, primitive, raster/depth/blend state, other existing fields)
```

- `PassInputKey` 供快速查找。若没有 Pass 条件及受限选项，走单程序快速路径。`ProgramKey` 允许相同展开结果在同一 Shader 内复用，前提是后端环境和允许的物理变体集合兼容。源码位置及诊断映射留在逻辑记录中。持久化使用规范化内容、依赖摘要、模板与编译器版本，不能把 RID、进程哈希或 generation 写进磁盘身份。
- 逻辑阶段投影可用于估算。**只能凭最终源码、接口及目标环境相等复用本机阶段产物。** [ShaderRD::_build_variant_stage_sources](../servers/rendering/renderer_rd/shader_rd.cpp#L357) 之后才有足够信息。`ShaderRD::_compile_variant` 目前仍打包完整程序。先做阶段编译任务去重，再考虑跨进程缓存。整程序链接、WGSL 容器和 PSO 数量另计。
- [ShaderRD 的版本摘要](../servers/rendering/renderer_rd/shader_rd.cpp#L631) 已覆盖 uniforms、各阶段 globals、代码段及自定义定义。保留原有分组哈希和 API 区分。若增加稀疏版本掩码，必须纳入缓存身份并更新兼容协议。只对新格式升版，旧缓存缺少关键字段时拒绝命中。
- 所有内存映射都比较完整键。磁盘用稳定排序、带长度的编码和内容摘要，避免字符串拼接歧义。显示顺序按源码，序列化及跨平台去重按组名排序。

## 6. 资源、材质与公开 API

### 6.1 所有权与数据流

| 拟议对象 | 所有者 | 内容与生命周期 |
|---|---|---|
| `ShaderFeatureSchema` | Shader | 不可变声明、源位置、选项查找表、默认组合和修订号 |
| `ShaderProgramEntry` | 单个 Shader 的缓存 | 一份展开程序、编译反射、关联 Shader RID、依赖和使用计数。同一组材质共享 |
| `MaterialVariantSet` | ShaderMaterial 持有引用 | 规范化选择、各 Pass → 程序引用、活跃参数并集、状态与版本号 |
| `MaterialPassBinding` | 后端 MaterialStorage | 对应程序的 MaterialData、参数缓冲和纹理绑定，可对相同程序及相同布局去重 |
| `SurfacePassBinding` | 渲染器的 surface 缓存 | 选定的 ShaderData、MaterialData、uniform set、mesh surface、布局和输入掩码的关联。随依赖一起失效 |
| `ShaderVariantManifest` | 导出结果 | 稳定的 Shader 标识、保留选择、Pass 投影、目标及实际产物映射，不含运行时指针 |

**不为每个 Pass 复制整个 ShaderMaterial。** 保留一个参数值表、优先级、`next_pass` 关系和对外 Material RID。每个 Pass 允许不同的 UBO 偏移和 sampler 绑定，采用本 Pass 的反射写入。不要为了共用一个 descriptor set 强制把所有纹理放进所有 Pass。

同名参数在一个材质内必须具有相同的类型、数组长度、纹理类别、scope、hint 和默认值。冲突同时报告两个源位置。不同选项切换时保留兼容值。各 Pass 共用同名参数时只在 Inspector 显示一次，显示使用它的 Pass。按声明顺序分组。未选项的专用值保留在编辑器可序列化的覆盖表，重新打开不会丢失。导出仅剔除经证明在所有保留选择中均不可达的覆盖和依赖，动态策略下保守保留。遵守 `no_storage` 和 `no_editor`。

### 6.2 拟议 API 合约

| 接口 | 约定 |
|---|---|
| `Shader.get_shader_feature_list() -> Array[Dictionary]` | 每项含 name、options、default、policy、stages、passes、source_line。顺序稳定 |
| `ShaderMaterial.get_shader_feature(group: StringName) -> StringName` | 读解析后的当前选项。未知组报错并返回空名 |
| `ShaderMaterial.set_shader_feature(group, option) -> Error` | 单组修改，委托给批量更新。选择不变返回 OK，不触发编译 |
| `ShaderMaterial.set_shader_features(changes: Dictionary) -> Error` | 部分更新，全部验证后一次提交。未知名、非法值返回 ERR_INVALID_PARAMETER，严格清单缺失返回 ERR_UNAVAILABLE |
| `ShaderMaterial.reset_shader_feature(group) -> Error` | 移除该组覆盖，重新使用声明默认值 |
| `ShaderMaterial.get_active_shader_uniform_list()` | 当前已发布选择的活跃接口并集，可选按 Pass 过滤 |
| `Shader.get_rid()` / `Shader.get_shader_uniform_list()` | 保留旧语义的单程序入口，返回默认选择的颜色程序及其接口。没有新语法时完全照旧 |
| `ShaderMaterial.get_shader_rid()` | C++ 和原生源码检查默认看当前颜色程序。编辑器新增选择 Pass 的入口，所有绘制经材质路由 |
| `ShaderVariantCollection` | 项目可引用的预留清单，每条为 Shader、完整或部分选择、是否预热。缺省组补声明默认值 |

`OK` 代表请求合法且已接受，不保证 GPU 管线已完成。脚本读选项返回最后接受的选择。异步期间显示 Pending，活跃参数和绘制保持上一次成功发布的集合。新增 `shader_features_applied` 与 `shader_features_failed` 信号，携带请求序号并在主线程通知。失败时仅当前请求回滚，附组合和 Pass 诊断。初版可同步完成前端验证，底层管线继续采用引擎现有懒创建策略。

### 6.3 保存、热重载和并发

```ini
[resource]
shader = ExtResource("1")
shader_feature/WIND = &"BEND"
shader_feature/SURFACE = &"DETAIL"
shader_feature/SHADOW_MASK = &"PROXY"
shader_parameter/strength = 0.07
```

- 动态属性 `shader_feature/<group>` 以名称保存显式覆盖。Inspector 的复选框和索引通过属性适配器转换，不能把显示索引写进资源。重排选项不改变已保存覆盖，未覆盖组随默认值变化。加载使用暂存表，等 Shader 和参数齐备再解析一次，避免赋值顺序生成中间组合。撤销、重做、复制、内嵌材质和二进制资源走同一序列化规则。
- 删除或改名导致旧覆盖失效时，编辑器保留失效记录、标明原因并临时回到默认值。重新保存前可修复或清除。严格导出拒绝未解决条目。脚本写入非法值直接拒绝。改变 Shader 时仅迁移同名且兼容的覆盖。
- 复用 [BaseMaterial3D 的共享模式](../scene/resources/material.cpp#L659)。按键登记一次正在执行的编译，锁外完成资源读取、编译和渲染命令。相同请求合并等待，编译线程不回调场景对象。提交前核对 Shader 修订号、材质请求号及目标上下文。过期结果不覆盖新版本。
- `Shader::set_code`、include 改动或目标特性变化使相关程序失效。默认贴图替换同步到所有存活及后建的程序，不重编源码。材质参数修改只标记使用它的绑定。加载线程与主线程均通过不可变快照交接。运行时不能只依赖当前 [编辑器专用 changed 连接](../scene/resources/material.cpp#L390)，要注册显式使用者或版本通知。
- 渲染线程按命令顺序一次换入完整 Pass 集合，同时通知依赖并刷新 surface 缓存。旧绑定待引用、提交任务和正在使用的帧释放后再销毁。零用户条目可按内存预算 LRU 淘汰，预热条目可短期固定。首次前端编译失败且没有旧版本时显示错误材质，深度和阴影跳过不可信的自定义程序。GPU 后续管线失败走现有错误路径并报告，不能从其他选择借用材质绑定。

## 7. 渲染器接入

### 7.1 RenderingServer 和存储

现有 [material_create_from_shader](../servers/rendering/rendering_server_default.h#L327) 及 [RD material_set_shader](../servers/rendering/renderer_rd/storage_rd/material_storage.cpp#L2515) 面向一个 Shader。新增内部批量命令 `material_set_shader_passes(material, bindings, generation)`，传值拷贝紧凑映射，不能把资源对象或临时指针传到渲染线程。空映射清空，普通 `material_set_shader` 恢复单程序并释放旧映射。首建和后续切换共用安装逻辑。未启用新功能的材质不分配逐 Pass 数组。

1. 在存储抽象、RenderingServer 转发、RD、GLES3、Dummy 实现同一契约。对每个不同的 Shader RID 注册 owner 和默认纹理更新。`shader_free`、`shader_set_code`、材质释放、重新绑定需遍历反向依赖，不能因释放一个子程序误清空刚提交的新集合。
2. `material_get_data_for_pass` 取选定程序。旧的 `material_get_data` 作为颜色兼容入口。`material_set_param` 通过参数到 Pass 的映射分发，按布局独立执行 uniform 和纹理更新。默认纹理、全局变量、纹理流送反馈、可动画性和 redraw 也要覆盖子程序。
3. [场景剔除](../servers/rendering/renderer_scene_cull.cpp#L4232) 早于实际绘制。`material_casts_shadows`、`material_is_animated` 和实例参数枚举必须遵循第 4 节规则，保留 next_pass、override 和 overlay 既有行为。材质变化使相关实例重新分类。

### 7.2 Forward+ 的关键陷阱

| 当前代码证据 | 需要的改动 |
|---|---|
| [绘制选择](../servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.cpp#L377) 中 shadow 和普通 depth 都取 `shader_shadow`、`material_uniform_set_shadow`、`surface_shadow` | 建立 `resolve_surface_binding(pass_mode)`。按逻辑 Pass 一次拿齐程序、资源、几何。无差异时可以共用同一条记录 |
| [版本选择](../servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.cpp#L480) 将普通 shadow 和 depth 映射为同一个 `PIPELINE_VERSION_DEPTH_PASS` | 在转换为物理版本之前确定逻辑 Pass。可保留现有版本枚举，让不同 ShaderData 持有相同索引。不能由该索引反推 shadow |
| [surface 缓存创建](../servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.cpp#L4536) 和 [共享判定](../servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.h#L305) 会替换成默认材质、简化网格 | 分别证明 depth 和 shadow 可替换。存在自定义阴影裁剪时即使 color 为纯不透明也必须保留阴影程序和 UV 等输入 |
| [管线预热](../servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.cpp#L5159) 也复用 shadow 数据 | 预热、绘制、输入掩码、顶点格式、合批及排序调用同一路由。测试相机深度、反射探针、阴影 atlas、cubemap、双抛物面和 multiview |
| [更新材质绑定](../servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.cpp#L629) 固定获取 `version_get_shader(version, 0)` | 改取该程序当前 profile 下可用、布局匹配的代表变体。检查所有固定索引和默认 shader 请求点，验证同一布局签名才能共享 uniform set |
| [现有 IN_SHADOW_PASS](../servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.cpp#L876) 从场景标志读取 | 保留现有内置变量。新增 `GD_PASS_SHADOW` 为前端静态宏，二者不可互换。也不要把底层 `MODE_RENDER_DEPTH` 当作逻辑阴影判断 |

管线缓存若按 ShaderData 对象隔离，继续使用其物理版本号即可。若多个逻辑程序共用缓存或 surface 排序键，必须增加程序身份和布局代次。不得只比较数值相同的 `PipelineKey.hash()`。调试材质替换、ubershader 回退以及流送专用路径都要验证资源布局，禁止把默认颜色绑定套在不同的深度程序上。

### 7.3 避免把一份 Pass 源码编译到所有内部变体

[ShaderRD::version_get_shader](../servers/rendering/renderer_rd/shader_rd.h#L229) 在版本变脏后会启动多个已启用组。[Forward+ 变体注册](../servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.cpp#L746) 中同一个组可包含深度、双抛物面、法线等不同任务。仅减少用户组合数量仍可能引入大量无效编译，甚至让某些源码进入不兼容模板。

- 给物理变体登记适用逻辑 Pass 位集。在每个 `ShaderRD::Version` 维护独立的允许索引集合，按 `逻辑用途 ∩ 目标能力 ∩ 当前引擎启用集合` 求值。共用的普通深度索引可服务 depth 和 shadow。禁止修改全局 `variants_enabled` 来裁某个材质。
- 将掩码纳入版本初始化、占位、编译任务、缓存读写、原生代码查看、预热、运行时取值与 Baker。快速原型可以对完整组做兼容性验证后保留全组，但不把它当成已实现稀疏裁剪。正式交付须覆盖混合组内的稀疏索引。
- 稀疏缓存按稳定物理 ID 记录位集及内容。只把目标索引集合中缺少的数据视为缺失。为版本使用不可变的掩码或预定规范化掩码，禁止依赖材质加载顺序累加。优先按逻辑类别固定掩码，跨类别内容相同时在阶段层去重，保证导出和运行时身份一致。

### 7.4 其他后端

[Mobile](../servers/rendering/renderer_rd/forward_mobile/render_forward_mobile.cpp#L2612) 已有独立的阴影及速度版本，复用统一前端和投影规则，单独接入绑定、缓存和预热。[GLES3](../drivers/gles3/rasterizer_scene_gles3.cpp#L3380) 的 shadow 和 depth 当前选择路径与 Forward+ 不同。该后端在 [MaterialStorage](../drivers/gles3/storage/material_storage.cpp#L3133) 生成整程序，按链接后的 program 和纹理单元映射绑定，不承诺独立阶段二进制共享。Dummy 只验证解析、选择、反射和生命周期。`canvas_item`、`particles`、`sky`、`fog`、`texture_blit` 留待定义各自的入口映射，首版新语法给出明确的类型诊断。

## 8. 导出、裁剪和 WebGPU

### 8.1 先保留真实组合，再按 Pass 投影

每个导出目标单独规划。`shader_feature` 从引用到的材质、显式预留集合和默认选择取得**完整元组**。禁止把不同材质中看过的每一列分别求并后相乘。`multi_compile` 在每个适用 Pass 展开该 Pass 有效的所有选项，即使材质只选过第一项。它保证选择可达，不保证已经创建所有顶点格式、帧缓冲及 PSO。

```text
for each reachable shader and target:
    seeds = distinct(default_feature_tuple, material_feature_tuples, collection_feature_tuples)
    for pass in supported_logical_passes(target):
        used = distinct(project(seed, pass) for seed in seeds)
        axes = applicable_multi_compile_axes(pass)
        for each projected_tuple in used:
            for each choice in checked_product(axes):
                request(program_for(pass, projected_tuple, choice, target))
    validate_material_interfaces_and_cross_pass_constraints()
    bake_or_register_required_outputs()
```

空轴乘积为 1。先用带溢出检查的乘法估算并流式枚举。各 Pass 生成的程序列表不能反过来定义完整材质的允许集合。严格模式单独检查原始 `shader_feature` 元组，避免意外放行未经验证的交叉组合。跨 Pass 同一组的值必须一致。跨 Pass 校验可先按接口、几何和覆盖签名去重，签名不同再精查。对不能验证的组合报错，不以预算为由删除 `multi_compile` 承诺的选择。

**可复算样例**　沿用第 2 节。Forward+ 目标启用表中全部六种逻辑 Pass，暂不做场景可达性裁剪。默认为 `OFF/PLAIN`，两个材质分别为 `BEND/DETAIL`、`BEND/TINT`。未显式预留其他组合。

| 逻辑任务 | 全部可能的投影 | 本次保留 | 计算 |
|---|---:|---:|---|
| color | 6 | 3 | 三个实际 WIND/SURFACE 元组 |
| shadow | 4 | 4 | 两种 WIND × 两种 SHADOW_MASK |
| depth | 2 | 2 | 只含 WIND |
| depth_normal | 2 | 2 | 只含 WIND |
| material | 2 | 2 | 只含 WIND |
| sdf | 2 | 2 | 只含 WIND |
| 合计 | 18 | **15** | 各 Pass 的逻辑程序请求数，尚未做内容去重 |

完整材质理论组合为 `2 × 3 × 2 = 12`，严格导出允许 `3 × 2 = 6` 种完整选择。朴素地把 12 种复制到六个 Pass 会产生 72 个请求。投影后为 15 个，**不等于 15 个本机阶段或 PSO**。仅看颜色逻辑，顶点有两档 WIND，片元有三档 SURFACE。若 tint 改变了 UBO 布局，物理顶点阶段也可能多于两份。

### 8.2 导出策略与错误处理

| 模式 | 对未保留的 shader_feature 元组 | 适用场景 |
|---|---|---|
| 编辑器 / 开发 | 目标有源码编译能力时按需生成，记录首次使用和来源。否则报错 | 采集实际组合 |
| 严格导出 | 接口返回 ERR_UNAVAILABLE，保留原材质。静态引用缺失或目标产物不全时导出失败 | WebGPU 预烘焙、无运行时编译器、CI |
| 允许运行时编译 | 显式启用且目标具备编译器、源码及依赖时生成，记录耗时。其他情况按严格模式处理 | 内容动态加载 |

新功能建议导出默认采用严格清单，未使用新语法的项目保留旧行为。禁用 Baker 时，清单仍限制可选组合，有运行时编译能力的目标可按清单首次编译。无编译能力又无产物时拒绝导出。严格选择集合与是否允许某个已保留程序的缓存未命中回编是两个独立开关。不得悄悄改为最接近的选项。

预算按 Shader 和目标设置警告与失败阈值，先采样项目再定默认数字。诊断列出主要乘数、声明位置、预估任务、重复率、实际产物字节和建议改为 `shader_feature` 的轴。显式预留脚本运行时组合，收集器不尝试从字符串拼接或 GDExtension 推断所有可能值。

### 8.3 接入本分支的 Baker

1. 在 [ShaderBakerExportPlugin](../editor/export/shader_baker/shader_baker_export_plugin.cpp#L438) 增加计划阶段。收集外部与内嵌材质、场景覆盖、next_pass、独立可达 Shader 和预留集合。先完成收集，再在目标特性覆盖上下文生成程序。编辑器预览的 `CURRENT_RENDERER` 和 GPU 特性不能替代目标。
2. 当前 `_customize_resource` 只从材料取得一份原生版本。新增逐 Pass 枚举，并把仅来自 multi_compile 或集合的程序显式提交。保留内建材质的 flush。现有 [额外版本遍历](../editor/export/shader_baker/shader_baker_export_plugin.cpp#L220) 对带新元数据的版本必须按计划过滤，避免编辑器历史预览污染包体。无该元数据的内建路径保持原规则。
3. [组级裁剪和任务分派](../editor/export/shader_baker/shader_baker_export_plugin.cpp#L808) 再应用物理索引掩码。引擎 `shader_baker/variant_pruning` 控制内建能力分组，不代替用户组裁剪。如果用户要求强保证且引擎计划把必需组放进可选包，必须标记为可加载的依赖或在导出时报告冲突。
4. [WebGPU 平台 Baker](../editor/shader/shader_baker/shader_baker_export_plugin_platform_webgpu.cpp) 分开验证 High-48 和 Compact-16。按最终每阶段反射统计材质与引擎占用的总纹理、采样器、存储缓冲等。档位数字不是材质独享配额。超限列出组、Pass、阶段、引擎占用和具体资源。不能无提示删选项或从高档拿错布局。
5. 共享、档位、延迟包沿用 [Web 导出分包](../platform/web/export/export_plugin.cpp#L230)。只有内容及布局相容才共享。清单记录 `shader UID 或稳定子资源路径 → schema 摘要 → 保留元组 → Pass → 目标 profile → 缓存路径和索引`。规范排序，写入导出摘要和模板能力版本。若容器格式变化，同步 [模板版本校验](../platform/web/export/export_plugin.cpp#L141)。
6. 按需加载的资源尚未就绪时保持旧材质，等待同一请求的必需资源就绪再发布。离线包校验及运行时调试计数分别记录缺包、缓存键不一致、原生编译和管线创建。预热清单可优先准备首屏组合，未提供实际几何格式、MSAA、附件及特化状态时不能声称已预热完整 PSO。

## 9. 编辑器与诊断

- [Shader 文本编辑器](../editor/shader/shader_text_editor.cpp#L956) 增加 Shader 默认值 / 当前材质 / 临时选择、目标渲染器和 Pass 选择器。编辑器预览只改临时上下文，显式应用到材质才写资源。`get_pragma_list`、条件宏补全、灰显和 [实时验证](../editor/shader/shader_text_editor.cpp#L1080) 使用同一声明表。显示 include 调用链和原行号。
- 在原生代码面板展示逻辑 Pass、实际内部索引、展开宏、绑定表和阶段复用原因。Inspector 显示 Pending、失效覆盖和未预留组合。提供复制当前选择到预留集合的操作。统计分别展示理论选择数、保留元组、逻辑 Pass 请求、唯一阶段、程序、PSO、缓存命中和包体字节。
- 建议错误对象统一含代码、资源路径、行列、include 栈、组名与选项、Pass、目标、相关声明位置和修复建议。下表为最低诊断集合。

| 代码 | 条件 | 建议 |
|---|---|---|
| SF001 | 组重复、引用歧义宏或条件内声明 | 对歧义宏提示使用 `feature(GROUP, OPTION)`，条件内的声明移至主文件头部 |
| SF002 | 阶段越界，或阶段限定条件修改共享接口 | 显示调用链，例如 vertex → helper → RIM_ON |
| SF003 | 使用未知 Pass 或未接入的后端 | 给出当前目标可用映射 |
| SF004 | 跨 Pass 同名参数不兼容、相机覆盖或位置不一致 | 标出两条影响路径和首个差异 |
| SF005 | 严格清单缺项 | 给出可添加到预留集合的完整选择 |
| SF006 | 绑定预算、变体预算超限或必要产物缺失 | 给出目标档位、组乘数和资源清单 |

## 10. 参考实现与取舍

没有依赖 Unity 私有源码。外部行为参考 Unity [关键字声明](https://docs.unity3d.com/6000.0/Documentation/Manual/shader-keywords.html)、[变体与阶段裁剪](https://docs.unity3d.com/6000.0/Documentation/Manual/shader-variant-stripping.html) 及 [Pass 结构](https://docs.unity3d.com/6000.0/Documentation/Manual/SL-Pass.html)。Godot 的 [预处理器](https://docs.godotengine.org/en/latest/tutorials/shaders/shader_reference/shader_preprocessor.html) 和 [空间着色器](https://docs.godotengine.org/en/latest/tutorials/shaders/shader_reference/spatial_shader.html) 作为已有行为参考，分支差异以本地代码为准。

本地 Unreal Engine 5.9.0 源码提供了四个可借鉴的决策。下列路径相对 `Engine/Source/Runtime/`，仅定位设计依据，不引入 UE 实现或构建依赖。

| 参考位置 | 本方案采用的原则 |
|---|---|
| `Engine/Public/StaticParameterSet.h` 的 `FStaticSwitchParameter`、`FStaticParameterSet`，`Engine/Private/Materials/MaterialInstance.cpp` 的 `UpdateStaticPermutation` | 分开管理静态选择和普通参数，变更合并提交。Godot 增加原生多选一 |
| `Engine/Private/Materials/MaterialShader.cpp` 的 `FMaterialShaderMapId::UpdateFromParameterSet`、`SetShaderDependencies` | 参数规范化排序，编译身份包含依赖和目标环境 |
| `RenderCore/Public/ShaderPermutation.h` 的 `TShaderPermutationDomain`，`MaterialShader.cpp` 的 `ShouldCompilePermutation` | 把可枚举的选项维度与实际需要编译的有效集合分开 |
| `Renderer/Private/DepthRendering.cpp` 的 `FDepthPassMeshProcessor::ShouldRender`，`Renderer/Private/ShadowDepthRendering.cpp` 的阴影阶段编译判定 | 默认材质替换与裁剪条件必须一致，特别检查顶点形变、遮罩与输入布局 |

<a id="delivery"></a>
## 11. 实施顺序与验收

| 交付阶段 | 修改范围 | 合入门槛 |
|---|---|---|
| A · 单程序静态组 | ShaderPreprocessor、Shader、ShaderMaterial、Inspector、Dummy、文档与绑定 | 单材质枚举、共享缓存、热重载、序列化、关闭功能移除声明。只开放已完成的无后缀 shader_feature |
| B · 阶段约束和导出集合 | ShaderLanguage、ShaderCompiler、预留集合、Baker、阶段任务去重 | 无 Pass 的两种策略和六种指令齐备。别名与间接调用不能绕过校验，运行时切换和严格清单通过 |
| C1 · 选择与导出一致性 | Shader、ShaderMaterial、资源加载、Baker、导出清单 | 脚本与存储入口一致，失效选择可诊断，增量导出可复现 |
| C2 · 编译与工具 | ShaderLanguage、ShaderCompiler、缓存、预热集合、Shader 编辑器 | 阶段诊断准确，异步更新有回退，预算和实际命中可观察 |
| C3 · 不分 Pass 的跨平台验收 | 独立模板、Forward+、Mobile、GLES3、WebGPU 两档 | 完成正确性、缓存、性能和资源生命周期验证 |
| D · VisualShader 静态开关节点 | 图节点、生成器、Inspector、预览和序列化 | 二值与枚举选择复用文本 Shader 的校验、裁剪、预留与导出 |
| D1 · 按组查询静态选择 | ShaderPreprocessor、条件补全和 VisualShader | 冲突组四种组合独立，引用歧义宏报错，唯一宏向后兼容 |
| E · 分 Pass 变体及各后端适配（最后） | RenderingServer、MaterialStorage、surface、剔除、预热、ShaderRD、各后端和 Baker | 按第 7 节完成各后端路由、布局、共享阴影、稀疏缓存与导出。支持情况按后端公布 |

每阶段都要更新 `doc/classes/Shader.xml`、`ShaderMaterial.xml` 和新增资源的类文档，检查 ClassDB、脚本绑定和 API 兼容性。默认导出模板没有相应能力时，含新指令的项目要在导出时报错。

### 最小回归矩阵

| 编号 | 测试操作 | 预期 |
|---|---|---|
| T01 | 运行旧 [预处理器测试](../tests/servers/rendering/test_shader_preprocessor.cpp)，加载旧材质并导出 | 不分配额外 Pass 数据，无新增变体和重存差异 |
| T02 | 三选一、OFF、嵌套条件、include、拼接冲突、空列表、重复 group | 每组恰好一个选项为真，仅唯一拼写产生兼容宏。歧义在使用处诊断 |
| T03 | `_fragment` 组经宏和 helper 被 vertex 读取。再改成仅 light 读取 | 前者 SF002，后者通过。更改 varying 仍拒绝 |
| T04 | 两个材质共享 Shader，独立切换又切回。删除选项、重排、撤销并重开 .tres / .res | 同选择共享程序，参数值独立，失效覆盖可恢复，旧 RID 最终释放 |
| T05 | 第 2 节示例枚举 12 个完整选择 × 7 种逻辑输入 | 84 次前端检查的 uniform 与表一致。关闭 DETAIL 时所有 Pass 不含 detail_tex |
| T06 | 颜色不透明、阴影专用 discard，普通深度与阴影共用物理编号。启用简化 shadow mesh | 相机深度完整、阴影有孔、颜色仍不透明。关闭阴影特效后恢复可用的共享路径 |
| T07 | 风动画、相机预深度、法线、TAA、阴影 DP、探针和 multiview。故意仅 color 改顶点位置 | 一致版本轮廓无错位，错误版本 SF004。比较预热和实绘选中的程序、输入、绑定 |
| T08 | 只保留颜色物理索引，移除索引 0，再读冷、热缓存并重新导出 | 无错误索引 0 请求，无缺失组误报，无额外深度编译 |
| T09 | 按第 8 节样例构建两次，期间预览未用组合、改变加载顺序 | 均允许 6 个完整选择、产生 15 个逻辑请求。规范清单一致，脚本两档阴影可切换 |
| T10 | 分别在 High、Compact 上导出和启动，移走必需包并制造超额绑定 | 正常包命中对应档位。缺包与超限诊断可定位。严格模式无静默回编或替换 |
| T11 | 延迟编译 A 后迅速切到 B，修改仅 B 引用的 include，重载中释放材质 | 无旧结果覆盖、无悬空 owner、无锁等待环。失败保留上一套有效绑定 |
| T12 | 同时测试材质覆盖、next_pass、参数隐藏、脚本预留、移动端速度、GLES3 多灯 | 次级材质单独收集。无不相关绑定泄漏，后端缺失能力有明确诊断 |

性能验收应在同一设备、同一项目分别记录旧路径、全量展开和按 Pass 投影三组数据。区分冷启动、热缓存和连续切换，报告编译耗时、帧峰值、内存、包体和绘制次数。只有测到的阶段缓存命中才能计作编译节省。无新语法的材质不增加绘制次数。上述矩阵是实现后的验收要求，不代表当前引擎已经通过。

## 附录 · 在当前分支复核示例

第 2 节的三行 pragma 尚无法由基线引擎读取。以下验证器手动生成等价的 `#define`，检查被预处理后的 uniform 列表。将第 2.1 节的完整代码保存为一个空 Godot 工程下的 `foliage.txt`，下段保存为 `verify.gd`，在工程目录执行 `godot --headless --script res://verify.gd`。脚本只处理这个固定示例。

```gdscript
extends SceneTree

func _init() -> void:
    var source := ""
    for line in FileAccess.get_file_as_string("res://foliage.txt").split("\n"):
        source += ("" if line.begins_with("#pragma ") else line) + "\n"
    var checked := 0
    for p in ["COLOR", "SHADOW", "DEPTH", "DEPTH_NORMAL", "MATERIAL", "SDF", "MOTION"]:
        for wind in ["OFF", "BEND"]:
            for surface in ["PLAIN", "TINT", "DETAIL"]:
                for mask in ["BASE", "PROXY"]:
                    var code: String = "#define GD_PASS_" + p + " 1\n#define WIND_" + wind + " 1\n"
                    var expected := ["base_tex", "cutoff"]
                    if wind == "BEND": expected.append("strength")
                    if p == "COLOR":
                        code += "#define SURFACE_" + surface + " 1\n"
                        if surface == "TINT": expected.append("tint")
                        if surface == "DETAIL": expected.append("detail_tex")
                    if p == "SHADOW":
                        code += "#define SHADOW_MASK_" + mask + " 1\n"
                        if mask == "PROXY": expected.append("shadow_tex")
                    var s := Shader.new()
                    s.code = code + source
                    var found := []
                    for item in s.get_shader_uniform_list(): found.append(str(item.name))
                    if expected != found:
                        print("Mismatch ", p, " ", expected, " ", found)
                        quit(1)
                        return
                    checked += 1
    print("PASS ", checked, " inputs")
    quit(0)
```

本地 4.8.1 RC 基线返回 `PASS 84 inputs`。这些输入包含投影后相同的选择，用来检查其他 Pass 选项不会干扰当前接口。该检查没有执行新的语法解析、阶段越界检查、真实 Pass 路由、GPU 绘制或 WebGPU 烘焙。
