# AyionphosGI 技术评审与路线图

[文档目录](README.md) · [使用指南](ayionphos_gi_user_guide.md) · [GI Lab 测试手册](ayionphos_gi_testing.md)

## 当前版本

静态取光优化已合入 `f2857f1233`。动态体素的直接命中、遮挡和清空可以独立工作。`4a0185a505` 增加了动态自发光对烘焙表面的额外一次反弹，**默认关闭**。四灯时序与部分性能指标仍有报警，尚未完成双基线验收。

## 路线图

| 阶段 | 画质和回归 | 动态体素 | 性能 |
| --- | --- | --- | --- |
| 0　采集 | 固定主房间、展厅、六球室和历史故障机位 | 保留全量注入对照 | 固定 21 种负载 |
| 1　修复 | 修复镜面回转变黑和跨场景历史漂移 | 隔离体积实例，限制交接距离 | 增加 GPU 分段计时与射线统计 |
| 2　减少重复工作 | 后续检测发现静止闪点与隔墙回退 | 缓存表面采样，按脏砖重放 | Hybrid 优先追踪烘焙场，Live 补未命中方向 |
| 3　稳定与复核 | 统一探针起点，调整光泽历史 | 限制隔墙影响，保留动态直接命中 | 优化静态辐射插值与无贡献探针剔除 |
| 当前实验 | 复测多灯急停、颜色响应和漏光 | 分组采样，动态反弹不写入世界辐射缓存 | 单灯、十代理和画廊烘焙计时未过 |
| 下一步 | 复现四灯运动脉冲，补多灯薄墙交叉测试 | 检查超过四组时的选择跳变及低权重漏采 | 隔离单灯着色器成本，在稳定负载下复测 |

## 代码从哪里读

1. [渲染入口](../servers/rendering/renderer_rd/environment/ayionphos_gi.cpp)负责调度和时域状态。
2. [烘焙场后端](../servers/rendering/renderer_rd/environment/ayionphos_gi_world_baked.cpp)管理体积资源、动态补丁和发光格分组。
3. [烘焙追踪](../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_baked_trace.glsl)比较动态与静态命中距离。[反弹采样](../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_dynamic_bounce_inc.glsl)检查两段可见性。[时域滤波](../servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_temporal_denoise.glsl)处理停稳后的历史响应。

## 启用前的判断依据

[实验记录](ayionphos_gi_bounce.md)区分预期增亮、运动脉冲与墙后红偏。六项颜色响应与恢复间接光的方向一致，无法据此证明绝对强度准确。保留原阈值，按测试手册对照上次验收版本与长期参考，复核原始图像、连续帧和性能报告。

查阅 UE 5.9 Lumen、Lumen Lite 与 maidopi-usagi 的源码对照，以及早期方案取舍，见[原始评审第 2 至 7 节](archive/ayionphos_gi_review.md)。
