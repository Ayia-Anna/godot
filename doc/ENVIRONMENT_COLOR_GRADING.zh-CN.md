# Environment 色彩分级与暗角

本分支的色彩分级和暗角参数对齐 **Unreal Engine 5.9 的 Post Process Volume**。可以从 UE 的数值面板直接迁移色温、各通道分级值、亮度分区阈值和暗角参数。Godot 额外提供暗角开关、半径和中心保护范围。

## 在场景里启用

1. 选中 `WorldEnvironment`，展开其 `Environment` 资源。如果当前相机指定了独立的 Environment，请编辑相机实际使用的资源。
2. 开启 `Adjustments`。展开 `Color Grading`，先设定 `Temperature`，再调 `Global` 和各亮度区间。
3. 需要暗角时，勾选 `Adjustments → Vignette → Enabled`。旧场景默认关闭暗角。

**想让暗角只出现在画面边缘？** 选 `Cosine Fourth Law`，先将 `Intensity` 设为 0.4、`Radius` 设为 1、`Inner Radius` 设为 0.5。此时画面中心到角落的前一半距离不受暗角影响。想让边缘更暗就提高 Intensity，想扩大明亮区域就提高 Inner Radius。

## UE 5.9 参数对应

| UE Post Process Volume | Godot Environment → Adjustments |
| --- | --- |
| Color Grading → Temperature | Color Grading → Temperature |
| Color Grading → Global | Color Grading → Global |
| Color Grading → Shadows → ShadowsMax | Color Grading → Shadows → Max |
| Color Grading → Midtones | Color Grading → Midtones |
| Color Grading → Highlights → HighlightsMin / HighlightsMax | Color Grading → Highlights → Min / Max |
| Lens → Image Effects → Vignette 系列参数 | Vignette |

### Temperature

| 参数 | 默认值 | 检查器范围与作用 |
| --- | --- | --- |
| Type | White Balance | White Balance 抵消指定光源的色偏，Color Temperature 模拟该光源的色偏 |
| Temp | 6500 K | 1500–15000 K。以 3200 K 为例，前一种模式让中性灰偏冷，后一种让它偏暖 |
| Tint | 0 | −1 至 1，沿绿与洋红方向偏移白点。切换模式会反转适应方向 |

6500 K 且 Tint 为 0 时跳过白平衡。计算使用低于 4000 K 的黑体轨迹、从 4000 K 开始的日光轨迹，以及 Bradford 色适应。

### Global、Shadows、Midtones、Highlights

四组都有以下五项。检查器中的 **R、G、B、W** 对应脚本中 `Vector4` 的 x、y、z、w。W 控制三个通道的整体强度。复制 UE 数值时要一起复制 W。

| 参数 | 默认 RGBW | 常用范围 | 效果 |
| --- | --- | --- | --- |
| Saturation | (1, 1, 1, 1) | 0–2 | W 为 0 时去色，超过 1 时增强饱和度 |
| Contrast | (1, 1, 1, 1) | 0–2 | 以线性值 0.18 为支点调整对比度 |
| Gamma | (1, 1, 1, 1) | 0–2 | 按倒数作指数变换。建议取正值，超过 1 时提亮 0 到 1 之间的值 |
| Gain | (1, 1, 1, 1) | 0–2 | 乘以通道增益 |
| Offset | (0, 0, 0, 0) | −1 至 1 | 加上通道偏移，可抬高黑位 |

前四项将 Global 和分区值逐分量相乘，再将 RGB 乘以 W。Offset 在这两步都用加法。例如 Global Gain 的 W 为 0.8，Midtones Gain 的 W 为 1.25，其他分量为 1 时，中间调的有效增益为 1。

三个区间按分级前的 ACEScg（AP1）线性亮度平滑混合。默认情况下，亮度从 0 到 **Shadows Max = 0.09** 时阴影权重从 1 降到 0。从 **Highlights Min = 0.5** 到 **Highlights Max = 1.0** 时高光权重从 0 升到 1。中间调权重等于 1 减去另外两项。检查器中前两个阈值范围为 −1 至 1，最后一个为 1 至 10。建议保持阴影上限小于高光起点，避免区间重叠。

### Vignette

| 参数 | 默认值 | 用法 |
| --- | --- | --- |
| Enabled | 关闭 | Godot 增加的独立开关 |
| Type | Cosine Fourth Law | 余弦四次方自然衰减、Texture 纹理遮罩或 Oval 椭圆 |
| Intensity | 0.4 | 0–1。自然衰减模式控制曲线，其他模式控制混合比例 |
| Center | (0.5, 0.5) | 两轴均为 0–1，X 增大向右，Y 增大向上 |
| Color | 黑色 | 线性 RGB 乘色，白色无衰减，忽略 Alpha |
| Size | (1, 1) | 仅 Oval 和 Texture 使用。分别控制横纵缩放，常用范围 0.1–2 |
| Softness | 5 | 仅 Oval 使用。范围 0.001–10，越大越快变暗 |
| Texture | 空 | 仅 Texture 使用。读取红通道，白色保留原图，黑色衰减最强。未指定纹理时无效果 |
| Radius | 1 | Godot 扩展，适用于自然衰减和 Oval。增大时暗角向外移，常用范围 0.01–4 |
| Inner Radius | 0 | Godot 扩展，适用于自然衰减和 Oval。范围 0–1，按缩放后的镜头坐标计算中心保护范围 |

要复现 UE 的默认暗角，打开 Enabled，保持 Radius 为 1、Inner Radius 为 0。自然衰减模式下调整 Size 无效，请使用 Radius。

## GDScript 示例

将脚本挂在已有 Environment 资源的 WorldEnvironment 节点上。示例复制资源，避免修改其他场景共享的设置。

```gdscript
extends WorldEnvironment

func _ready() -> void:
    environment = environment.duplicate() as Environment
    var env := environment
    env.adjustment_enabled = true
    env.adjustment_temperature_type = 0  # 0 白平衡，1 色温
    env.adjustment_temperature_temp = 6500.0
    env.adjustment_global_saturation = Vector4(1, 1, 1, 0.9)
    env.adjustment_shadows_gain = Vector4(0.96, 1, 1.05, 1)
    env.adjustment_vignette_enabled = true
    env.adjustment_vignette_type = 0  # 0 自然衰减，1 纹理，2 椭圆
    env.adjustment_vignette_intensity = 0.4
    env.adjustment_vignette_radius = 1.0
    env.adjustment_vignette_inner_radius = 0.5
```

## 两边画面有差异时

先锁定曝光，关闭额外 LUT，把 Godot 原有的 Brightness、Contrast、Saturation 都恢复为 1。用同一张灰阶图比较中间灰和分区过渡，再检查彩色画面。

本实现在线性曝光之后、色调映射之前应用暗角与分级。Godot 直接计算分级公式，UE 在合成 LUT 时计算分级。两边的曝光、色域扩展、色调映射和输出变换可能不同，因此对齐参数和公式不保证逐像素一致。Godot 使用四分量输入，不提供 UE 的色轮和 Volume 混合系统。

核对 UE 5.9 源码时，参数与默认值见 `Scene.h`、`Scene.cpp`，白平衡见 `TonemapCommon.ush` 和 `ACESCommon.ush`，分级见 `PostProcessCombineLUTs.usf`，暗角见 `PostProcessCommon.ush` 和 `PostProcessTonemap.usf`。本仓库对应实现见 [Environment](../scene/resources/environment.cpp) 和 [共享分级着色器](../servers/rendering/renderer_rd/shaders/effects/color_grading_inc.glsl)。
