[首页](../README.md) / 实战配置指南 / 性能优化与调度指南

# 性能优化与调度指南

`cloth_sim` 在多角色场景下通过批处理调度器（`ClothScheduler`）、代理减面、预烘焙缓存、GPU 蒙皮分流、局部上传与距离/视锥剔除来控制 CPU 与显存带宽开销。本页提供选型依据与调优清单。

---

## 1. 调度模式（`ClothMesh3D.solve_mode`）

| `solve_mode` | 行为说明 | 推荐场景 |
| --- | --- | --- |
| **Auto (3)**（默认） | 调度器自动在绘制前（`frame_pre_draw`）收集同帧待求网格布料，按互碰依赖分波次多线程并发求解；单个超大规模布片（粒子数 `>= auto_split_threshold`）额外开启组内预测与自碰撞窄相并行 | **绝大多数项目默认首选** |
| **Serial (0)** | 在主线程立即同步串行求解与写回 | 确定性对比测试、极少量极小布料 |
| **Parallel (1)** | 单片内部启用 `WorkerThreadPool` 并行（预测与自碰撞窄相），立即同步完成 | 单件超大面数布料（数千至上万粒子） |
| **Pre-draw Batch (2)** | 显式延迟到 `frame_pre_draw` 统一合批并行求解 | 需要强制批量合流而不触发单片内拆分的场景 |

### 关于 `auto_split_threshold`（默认 `4096`）
- 单个布片的粒子数较小时（例如 300 粒子），线程派发与同步本身开销大于串行计算，因此默认值定为 **`4096`**（支持通过 `ProjectSettings` 的 `physics/cloth_sim/auto_split_threshold` 全局调整，勾选 `use_project_clock` 时统一生效）。
- 多角色（如 10～30 套角色）的并发加速主要来自 `Auto` / `Pre-draw Batch` 的**跨布件波次并行**，而非把小布件拆碎。

---

## 2. 项目级全局时钟设置（`ProjectSettings`）

在 **项目设置 → `physics/cloth_sim`** 下提供 4 个全局项：

| ProjectSettings 键 | 默认值 | 范围 | 生效条件 |
| --- | ---: | --- | --- |
| `physics/cloth_sim/frequency` | `90` | `30 ~ 150` Hz | 节点勾选 `use_project_clock = true` 时生效 |
| `physics/cloth_sim/max_steps` | `3` | `1 ~ 5` | 节点勾选 `use_project_clock = true` 时生效 |
| `physics/cloth_sim/auto_split_threshold` | `4096` | `257 ~ 1048576` | 节点勾选 `use_project_clock = true` 时生效（仅 `ClothMesh3D`） |
| `physics/cloth_sim/time_scale` | `1.0` | `0 ~ 1` | **全局始终生效**（仅 `CLOCK_UNSCALED` 与 `CLOCK_MANUAL_UNSCALED` 会忽略它） |

> [!TIP]
> 移动端或低端平台可将 `physics/cloth_sim/frequency` 下调至 `60` Hz、`max_steps` 设为 `2`（求解器内置了随频率自动补偿的 `SimulationPower` 刚度缩放，降频后物理硬度仍能大致保持一致）。

---

## 3. 网格布料减负四板斧

按收益从高到低排序：

1. **务必烘焙 `ClothBakeData`**：编辑器点一次 **Bake cloth**，消除首次实例化的代理构建、焊接与映射耗时。多个相同角色共享同一 `ArrayMesh` 时，引擎还会自动共享源网格解码缓存与最多 8 份代理变体。
2. **合理使用代理减面（`reduction_distance`）**：
   - 高模裙摆/披风（3000+ 顶点）用 `Lateral` 或 `Staged` 减到 200～600 个代理粒子，视觉几乎无差别，求解时间可降 5～10 倍；
   - 优先减掉不影响剪影和折痕的内部密集网格。
3. **局部布料大网格开启 `gpu_skinning` + `use_partial_upload`**：
   - 当整身角色合在一个大 `MeshInstance3D` 里、但只有 10%～30% 顶点是布料时，开启 `gpu_skinning` 让其余 70%～90% 顶点留在 GPU 骨架着色器；
   - 同时开启 `use_partial_upload` 分别对位置流和法线切线流做差异上传，大幅减少每帧 CPU→GPU 上传字节数。
   - *注意*：如果整个网格 100% 都是活动布料，关闭 `use_partial_upload` 反而省掉字节对比开销。
4. **控制碰撞体与自碰撞范围**：
   - 仅把布料可能碰到的身体碰撞体加入 `collider_paths`（例如头发只挂头/颈/肩碰撞体，不要把全身腿脚碰撞体都塞给头发）；
   - 能用外部碰撞体 + `Backstop` 解决的尽量不开 `self_collision`；
   - 仅对裙摆/宽披风开启 `edge_collision`，细长发束通常点碰撞已足够；
   - 平时务必保持 `measure_residual = false`。

---

## 4. 远景与屏幕外剔除

在大场景/群演场景中，推荐所有非主角角色配置：
- `camera_culling = Reset`（或追求切回不跳变时用 `Keep`）；
- `cull_distance = 25 ~ 50 m`，`fade_ratio = 0.2`（远景平滑淡出到静态动画姿势，零突变、零求解开销）。

---

## 5. 性能采样式自查

在脚本中可以调用 `ClothMesh3D.set_profiling_enabled(true)` 与 `take_performance_stats()` 获取每帧求解/提交耗时统计；或者运行游戏后在编辑器底部 **Debugger → Cloth** 页签查看实际生效的 `resolved_mode`、`batch_width` 与 `substeps`。

---

[← 上一篇：运行时控制、换骨与调试](runtime_and_workflow.md) · [返回首页](../README.md) · [下一篇：节点、资源与项目设置参考 →](nodes_and_resources.md)
