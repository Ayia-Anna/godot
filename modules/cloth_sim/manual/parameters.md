[首页](../README.md) / 组件与参数参考 / 全参数与深度曲线手册

# 全参数与深度曲线手册

本页按 Inspector 分组列出 `ClothProfile`、`ClothMesh3D` 与 `ClothRigModifier3D` 共享的全部模拟、物理、约束、碰撞与风场参数、精确默认值与取值范围，以及深度曲线采样规则和 4 套内置起始模板完整对照表。

---

## 1. 模拟与时钟（Simulation）

> 以下属性位于场景节点本身（不存入 `ClothProfile`）。

| 参数 | 默认值 | 范围 | 说明 |
| --- | ---: | --- | --- |
| `use_project_clock` | `false` | bool | 开启后由 `ProjectSettings` 的 `physics/cloth_sim/{frequency, max_steps, auto_split_threshold}` 覆写节点配置 |
| `frequency` | `90` | `30 ~ 150` Hz | 固定求解频率（步长 `h = 1 / frequency`） |
| `max_steps` | `3` | `1 ~ 5` | 单帧最多执行的物理子步数，防止掉帧时死亡螺旋 |
| `time_scale` | `1.0` | `0 ~ 1` | 实例独立时间倍率（`0` 暂停积分） |
| `stabilization_time` | `0.1 s` | `0 ~ 10` s | 重置后速度权重从 `0` 平滑升至 `1` 的稳定过渡时长，避免首帧抽搐 |
| `prediction` | `true` | bool | 是否在渲染帧间用实测速度做未来位置预测插值（防止低频模拟在 120/144Hz 屏幕下显得卡顿） |
| `blend_weight` | `1.0` | `0 ~ 1` | 动画姿态（`0`）与模拟结果（`1`）的全局混合权重，可直接用 `AnimationPlayer` 关键帧驱动 |
| `keep_on_disable` | `false` | bool | 节点禁用时保留求解状态而不重置 |

---

## 2. 外力与阻尼（Forces）

| 参数 | 默认值 | 范围 | 对应深度曲线 | 说明 |
| --- | ---: | --- | --- | --- |
| `gravity` | `5.0` | `0 ~ 100` m/s² | — | 重力加速度大小（`Bone Spring` 强制为 `0`） |
| `gravity_direction` | `(0, -1, 0)` | 单位向量 | — | 世界空间重力方向（设置时自动归一化） |
| `gravity_falloff` | `0.0` | `0 ~ 1` | — | 当角色处于初始站立朝向时按比例衰减重力（设为 `0.8 ~ 1.0` 可让短发/刘海静止时保持造型、倒立或低头时才明显受重力下垂） |
| `damping` | `0.05` | `0 ~ 1` | `damping_curve` | 空气阻力/速度阻尼（内部乘 `0.2` 并随频率补偿） |
| `particle_speed_limit` | `10.0` | `-1 ~ 1000` m/s | — | 单个粒子的最大速度上限；设为 **`-1`** 关闭限速（注意：离心力在限速之后叠加） |

---

## 3. 惯性与传送（Inertia & Teleport）

| 参数 | 默认值 | 范围 | 说明 |
| --- | ---: | --- | --- |
| `world_inertia` | `1.0` | `0 ~ 1` | 整体移动/转身传给布料的惯性比例。`1.0` 完整感受惯性，`0.0` 完全随角色刚体移动 |
| `local_inertia` | `1.0` | `0 ~ 1` | 骨骼局部动画传给布料的惯性比例 |
| `depth_inertia` | `0.0` | `0 ~ 1` | 沿深度的局部惯性衰减（根部更贴合局部骨骼动作、末梢更自由甩动，按 `1 - depth²` 生效） |
| `anchor_path` | `""` | `NodePath` | 参考锚点节点（如载具/平台），仅位于场景节点 |
| `anchor_inertia` | `0.0` | `0 ~ 1` | 忽略锚点运动的比例（`0` 完全随锚点，`1` 忽略锚点），仅位于场景节点 |
| `movement_smoothing` | `0.0` | `0 ~ 1` | 世界平移速度低通滤波平滑度（建议 `0.3 ~ 0.4`，过滤角色急起急停或步态抖动） |
| `world_linear_speed_limit` | `-1.0` | `-1 ~ 1000` m/s | 传给布料的世界线速度上限（`-1` 关闭，建议 `3 ~ 5`） |
| `world_angular_speed_limit` | `-1.0` | `-1 ~ 10000` °/s | 传给布料的世界角速度上限（`-1` 关闭，建议 `360 ~ 720`） |
| `local_linear_speed_limit` | `-1.0` | `-1 ~ 1000` m/s | 传给布料的局部骨骼线速度上限（`-1` 关闭，按世界单位，建议 `1 ~ 3`） |
| `local_angular_speed_limit` | `-1.0` | `-1 ~ 10000` °/s | 传给布料的局部骨骼角速度上限（`-1` 关闭，建议 `360`） |
| `centrifugal_acceleration` | `0.0` | `0 ~ 1` | 角色/骨骼旋转时产生的径向外甩离心力（裙摆旋转撑开常用 `0.1 ~ 0.3`） |
| `teleport_mode` | `None (0)` | `None / Reset / Keep` | 超过瞬移阈值时的动作 |
| `teleport_distance` | `0.5` | `0 ~ 10000` m | 触发瞬移的单帧位移阈值（自动乘以 `scale_ratio`） |
| `teleport_rotation` | `90.0` | `0 ~ 3600` ° | 触发瞬移的单帧旋转角度阈值 |

---

## 4. 结构与姿态约束（Constraints）

| 参数 | 默认值 | 范围 | 对应深度曲线 | 说明 |
| --- | ---: | --- | --- | --- |
| `animation_pose_ratio` | `0.0` | `0 ~ 1` | — | 参考姿态在“绑定静息形态（`0`）”与“当前动画变形形态（`1`）”之间的混合比例 |
| `tether_compression` | `0.4` | `0 ~ 1` | — | 粒子相对锚点根骨允许的最大压缩比例（默认最低压缩到原长 `60%`，拉伸上限固定 `103%`） |
| `distance_stiffness` | `1.0` | `0 ~ 1` | `distance_stiffness_curve` | 结构边长度保持刚度（横向/斜向边自动取 `0.5×` 刚度） |
| `bending` | `1.0` | `0 ~ 1` | — | 三角形二面角弯曲与四面体体积保持刚度（数值越低布料越柔软飘逸，如披风 `0.35`、裙摆 `0.65`） |
| `angle_recovery_stiffness` | `0.2` | `0 ~ 1` | `angle_recovery_curve` | 将骨节/布面拉回参考方向的弹性恢复力（建议搭配 `1.0 → 0.1~0.2` 的衰减曲线让末梢柔软） |
| `angle_gravity_falloff` | `0.0` | `0 ~ 1` | — | 朝向偏离初始重力方向时削弱角度恢复力，让倒挂或低头时布料自然垂落 |
| `restoration_attenuation` | `0.8` | `0 ~ 1` | — | 角度恢复修正的速度衰减系数（越高回弹越稳、越低越有弹性晃动） |
| `angle_limit` | `180.0` | `0 ~ 180` ° | `angle_limit_curve` | 相对父段参考方向允许弯折的最大角度（`180` 关闭；常配合 `0.1~0.2 → 1.0` 曲线限制根部并放开末梢） |
| `angle_limit_stiffness` | `1.0` | `0 ~ 1` | — | 超过 `angle_limit` 时按球面角度拉回的刚度 |

---

## 5. 运动限制与 Backstop（Motion Limits）

| 参数 | 默认值 | 范围 | 对应深度曲线 | 说明 |
| --- | ---: | --- | --- | --- |
| `normal_axis` | `+Y (1)` | `+X,+Y,+Z,-X,-Y,-Z` | — | Backstop 与 BoneSpring 椭球限位使用的局部法线轴 |
| `max_displacement` | `0.0` | `0 ~ 100` m | `max_displacement_curve` | 相对动画位置的最大位移半径（`0` 关闭；曲线按 `depth²` 采样） |
| `motion_stiffness` | `1.0` | `0 ~ 1` | — | `max_displacement` 与 `Backstop` 的修正刚度 |
| `backstop_radius` | `0.0` | `0 ~ 100` m | — | 背面阻挡球半径（`0` 关闭；越大阻挡面越平） |
| `backstop_distance` | `0.0` | `0 ~ 100` m | `backstop_curve` | 阻挡球面向背面退让的距离余量（曲线按 `depth²` 采样） |

---

## 6. 碰撞、风场与弹簧（Colliders / Wind / Spring）

| 分组 | 参数 | 默认值 | 范围 | 对应深度曲线 | 说明 |
| --- | --- | ---: | --- | --- | --- |
| **Colliders** | `collision_enabled` | `true` | bool | — | 外部碰撞总开关 |
| **Colliders** | `particle_radius` | `0.02` | `0 ~ 10` m | `particle_radius_curve` | 外部碰撞粒子球半径 |
| **Colliders** | `friction` | `0.0` | `0 ~ 1` | — | 相对碰撞表面的静/动摩擦系数（`Bone Spring` 内部覆写为 `0.5`） |
| **Colliders** | `edge_collision` | `false` | bool | — | 启用边-胶囊/球碰撞（`Bone Spring` 自动跳过） |
| **Cloth Collision** | `surface_thickness` | 网格 `0.005` / 骨链 `0.02` | `0.001 ~ 0.05` m | `surface_thickness_curve` | 布料自碰撞/互碰半厚度（标量位于场景节点，曲线位于 `ClothProfile`） |
| **Wind** | `wind_influence` | `1.0` | `0 ~ 2` | — | 受风强度倍率 |
| **Wind** | `wind_depth_falloff` | `0.0` | `0 ~ 1` | — | 根到梢受风衰减权重 |
| **Wind** | `wind_frequency` | `1.0` | `0 ~ 2` | — | 阵风变化频率 |
| **Wind** | `wind_turbulence` | `1.0` | `0 ~ 2` | — | 湍流方向/风速波动幅度 |
| **Wind** | `wind_blend` | `0.7` | `0 ~ 1` | — | 正弦波（`0`）与噪声（`1`）混合比 |
| **Wind** | `wind_synchronization` | `0.7` | `0 ~ 1` | — | 多链间相位同步度 |
| **Wind** | `motion_wind_strength` | `0.0` | `0 ~ 10` | — | 自身移动产生的迎风强度 |
| **Spring** | `spring_stiffness` | `0.04` | `0 ~ 1` | — | 弹簧回弹刚度（仅 `Bone Spring`） |
| **Spring** | `spring_max_offset` | `0.1` | `0 ~ 100` m | — | 弹簧最大偏移半径 |
| **Spring** | `spring_normal_ratio` | `1.0` | `0 ~ 1` | — | 沿 `normal_axis` 方向的椭球压缩比 |
| **Spring** | `spring_noise` | `0.0` | `0 ~ 1` | — | 弹簧随机波动强度 |
| **Spring** | `spring_contact_limit` | `0.0` | `0 ~ 10` m | `spring_contact_limit_curve` | 球体软碰撞最大推开限距 |

---

## 7. 深度曲线采样规则（`ClothProfile → Depth curves`）

9 条深度曲线均预烘焙为 16 点线性插值查找表，横轴 `x ∈ [0, 1]` 对应粒子从锚点根部（`0.0`）到末端（`1.0`）的归一化深度：
- **空曲线或无关键帧的曲线**：恒返回倍率 **`1.0`**；
- **倍率区间区分**：
  - **阻尼与刚度类曲线**（`damping_curve`、`distance_stiffness_curve`、`angle_recovery_curve`）：采样值钳制在 **`[0, 1]`**；
  - **几何、角度与距离类曲线**（`angle_limit_curve`、`particle_radius_curve`、`max_displacement_curve`、`backstop_curve`、`surface_thickness_curve`、`spring_contact_limit_curve`）：允许正向放大，采样值钳制在 **`[0, 16]`**；
- **非线性深度映射**：`max_displacement_curve` 与 `backstop_curve` 使用 **`depth²`** 作为采样输入（更贴合根部紧贴、末梢快速放开的规律），其余 7 条使用线性 `depth`。

---

## 8. 4 套内置起始模板完整参数对照表

在 3D 视口工具栏 **Profiles → Starting profiles** 生成的 4 套模板，全部共用基础稳定参数（`damping = 0.1`, `movement_smoothing = 0.35`, `particle_speed_limit = 4`, `world_linear_speed_limit = 5`, `world_angular_speed_limit = 720`, `local_linear_speed_limit = 3`, `local_angular_speed_limit = 360`），并在此基础上差异化配置：

| 参数 | Hair | Skirt | Cape | Spring |
| --- | --- | --- | --- | --- |
| `gravity` | `4.0` | `5.0` | `7.0` | `0.0` |
| `damping` | `0.1` | `0.1` | `0.1` | `0.3` |
| `particle_speed_limit` | `3.5` | `4.0` | `4.0` | `4.0` |
| `world_linear_speed_limit` | `5.0` | `5.0` | `5.0` | `1.0` |
| `world_angular_speed_limit` | `720` | `720` | `720` | `360` |
| `local_linear_speed_limit` | `3.0` | `3.0` | `5.0` | `1.0` |
| `bending` | `1.0` | `0.65` | `0.35` | `1.0` |
| `angle_recovery_stiffness` | `0.2` | `0.2` | `0.15` | `0.2` |
| `angle_recovery_curve` | `1.0 → 0.2` | `1.0 → 0.2` | `1.0 → 0.1` | 默认（恒 `1`） |
| `restoration_attenuation` | `0.8` | `0.7` | `0.8` | `0.8` |
| `angle_limit` / 曲线 | `60°` (`0.2 → 1.0`), 刚度 `0.65` | `60°` (`0.2 → 1.0`), 刚度 `1.0` | `45°` (`0.1 → 1.0`), 刚度 `1.0` | `180°`（关） |
| `particle_radius` / 曲线 | `0.012 m` (`1.0 → 0.45`) | `0.02 m` | `0.02 m` | `0.02 m` |
| `friction` | `0.05` | `0.05` | `0.1` | `0.0`（Spring 内部覆写 `0.5`） |
| `edge_collision` | `false` | **`true`** | `false` | `false` |
| `wind_depth_falloff` | `0.0` | `0.0` | `0.8` | `0.0` |
| `spring_stiffness` / `spring_max_offset` | — | — | — | `0.035` / `0.06 m` |
| `spring_contact_limit` / 曲线 | — | — | — | `0.04 m` (`0.5 → 1.0`) |

---

[← 上一篇：节点与资源参考](nodes_and_resources.md) · [返回首页](../README.md) · [下一篇：脚本 API 与 GDScript 示例 →](scripting_api.md)
