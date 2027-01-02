[首页](../README.md) / 组件与参数参考 / 常见问题与排错手册

# 常见问题与排错手册（FAQ & Troubleshooting）

本页汇总实际装配与运行中最常遇到的现象、成因定位和直接解决方法。

---

## 1. 布料完全不动 / 没有任何模拟效果

| 可能原因 | 排查与解决 |
| --- | --- |
| **所有顶点都是固定点或权重为 0** | 选中 `ClothMesh3D` 检查 `weights` 与 `fixed_indices`；如果所有活动顶点都被画成 `Fixed` 或 `Ignore`，布料不会动。 |
| **`blend_weight == 0` 或 `time_scale == 0`** | 检查节点 `blend_weight`、`time_scale` 以及项目设置 `physics/cloth_sim/time_scale`。 |
| **处于 `CLOCK_MANUAL` 但没调用 `advance()`** | `ClothMesh3D.update_clock` 设为 `Manual` 或 `Manual Unscaled` 时不会自动步进，请改回 `Process` / `Skeleton` 或在脚本中调用 `advance(delta)`。 |
| **目标节点或骨骼带非均匀/零缩放** | 检查 `MeshInstance3D`、`Skeleton3D` 及其父链的 `Scale`，保证为均匀非零缩放（调用 `ClothMesh3D.get_diagnostic()` 可查看报错详情）。 |
| **存在未固定的孤立布片（Unanchored Island）** | 点击 **Bake cloth** 或查看警告日志：每片拓扑独立的布料都必须至少有一个固定顶点，用画笔补标固定点即可。 |
| **距离剔除或相机剔除生效** | 检查 `cull_distance` 与 `camera_culling`；可调用 `get_visibility_state()` 确认是否已被剔除。 |

---

## 2. 穿模（布料穿过身体、大腿或自身）

1. **先确认碰撞体是否真正注册**：打开运行时 **Debugger → Cloth** 页签勾选 **Sample**，看穿模处有没有红线（接触修正）。没有红线说明碰撞体没挂进 `collider_paths`、不是布料的直接子节点、或者 `collision_enabled = false`。
2. **顶点没穿但连线切进腿里**：在裙摆、披风上开启 **`edge_collision = true`**，并适当增大 **`particle_radius`**（如 `0.02 ~ 0.035 m`）。
3. **骨骼动画快动作导致 1 帧滞后穿模**：对于蒙皮 `ClothMesh3D`，务必在 `Skeleton3D` 修改器末尾放一个 **Mesh Driver**，将网格 `update_clock` 设为 **`Skeleton`** 并填好 `driver_path`。
4. **贴身部位（胸口、后背、头皮）穿入**：配合启用 **`backstop_radius`**（如 `1.0 ~ 5.0 m`）+ **`backstop_distance`**，并用 **Weights → Show Motion and Backstop** 检查阻挡球是否朝向正确一侧；若方向错乱，检查 `normal_axis` 或将 `normal_alignment` 设为 `Bounds Center`。
5. **多层裙摆互相穿透**：在 `ClothMesh3D` 上启用 **`self_collision`**，将外裙的 `collision_partner` 指向内裙、`sync_mode` 设为 `One Way` 或 `Two Way`，调高内裙 `cloth_mass` 并确保双方时钟、骨架与步长设置完全一致。

---

## 3. 布料炸飞、抖动或剧烈拉扯

| 现象 | 常见原因与调法 |
| --- | --- |
| **角色急跑/急转身时布料飞出很远** | 开启惯性限速与平滑：`movement_smoothing = 0.35`、`world_linear_speed_limit = 5`、`world_angular_speed_limit = 720`、`local_linear_speed_limit = 3`、`particle_speed_limit = 4`（或直接套用内置起始模板）。 |
| **瞬移/切镜头后布料爆炸** | 将 `teleport_mode` 设为 **`Reset`** 或 **`Keep`**，按需调低 `teleport_distance` / `teleport_rotation`；或在切镜头脚本里显式调用 `reset_to_pose()` / `teleport(delta)`。 |
| **被两个碰撞体夹在中间高频颤抖** | 适当提高 `friction`（`0.05 ~ 0.15`）和 `damping`（`0.1 ~ 0.2`），或微调碰撞体位置留出略大于 `2 × particle_radius` 的空隙。 |
| **刚生成/启用时猛抽一下** | 检查 `stabilization_time`（建议 `0.1 ~ 0.2 s`）；对 `ClothRigModifier3D` 在标准绑定姿势下执行 `capture_initial_pose()` 保存 `initial_pose`。 |
| **进房间或切风场后剧烈抽动** | 检查 `wind_turbulence` 和风区 `strength`；头发建议 `wind_influence = 0.2 ~ 0.4`。 |

---

## 4. 编辑器工具常见问题

- **按钮变成 `Weights (!)` 且画笔涂不动**
  - 说明源网格被重新导入且顶点顺序或拓扑发生了变化。请点击 **Weights → Review selection / reproject…** 预览并点击 **Apply projection** 恢复权重与固定点（若不再需要旧选区，也可点 **Clear** 或重新导入贴图）。
- **画双层衣料时正面刷到了背面**
  - 在 **Weights** 菜单勾选 **Connected world brush**，从命中面仅沿连通拓扑扩展，同时取消勾选 **Through**。
- **涂了套用模板，参数却没生效**
  - 节点此前手动改过的物理属性存在实例覆盖（优先级高于 `ClothProfile`）。在 Inspector 点击对应属性旁的还原图标，或脚本调用 `clear_profile_overrides()`。
- **接缝处布料裂开**
  - 检查 `weld_distance` 是否被设为了 `0`；UV 缝处重合顶点需要 `weld_distance` 大于建模导出浮点误差（默认 `0.00001 m`），修改后重新 **Bake cloth**。
- **导出游戏后找不到 `ClothMesh3D` 或节点脚本报错**
  - 官方发布的 Godot 导出模板不包含本模块。请务必在导出预设的 **Custom Template** 中指定本仓库编译生成的 `godot.windows.template_debug.*.exe` / `template_release.*.exe`。

---

[← 上一篇：脚本 API 与示例](scripting_api.md) · [返回首页](../README.md)
