[首页](../README.md) / 实战配置指南 / Bone Spring 骨骼弹簧

# Bone Spring 骨骼弹簧指南

**Bone Spring** 是 `ClothRigModifier3D` 的专用软体弹性模式（`mode = Bone Spring`）。与固定根骨、摆动末端的 Bone Cloth 不同，Bone Spring **允许根骨本身相对动画目标位置产生弹性位移与回弹**，适合制作**胸部、腹部、软垫、果冻状配饰、弹簧天线**等柔软部位。

---

## 1. 快速装配步骤

1. 在 `Skeleton3D` 下添加 `ClothRigModifier3D` 子节点；
2. 将 Inspector 顶部的 **`mode`** 切换为 **Bone Spring**（此时面板会自动隐藏网格连接、Motion Limits、自碰撞等不适用项，并展示 **Spring** 分组）；
3. 设置要赋予弹性的骨骼（单根或多条独立链，通过 `bone_name` / `tip_bone_name` 或 `additional_chains` / `include_descendants`）；
4. 在 3D 视口工具栏点击 **Profiles → Starting profiles → Spring** 套用官方起始模板；
5. 按需添加球形 `ClothCollider3D` 实现软接触按压。

---

## 2. 弹簧核心参数（Spring 分组）

| 参数 | 默认值 | 起始模板（Spring） | 说明与调参建议 |
| --- | ---: | ---: | --- |
| **`spring_stiffness`** | `0.04` | `0.035` | 根骨拉回动画目标位置的弹性系数（`0..1`）。越小越软晃动越大，越大越紧实回弹越快。一般建议在 `0.01 ~ 0.15` 之间调节 |
| **`spring_max_offset`** | `0.1 m` | `0.06 m` | 根骨偏离原始动画位置的最大球形半径（受角色缩放比例自动缩放）。用于防止剧烈动作下器官或软体“甩脱” |
| **`spring_normal_ratio`** | `1.0` | `1.0` | 沿 `normal_axis` 法线方向允许的最大偏移比例（`0..1`）。设为 `< 1` 会把球形活动范围压扁成椭球，例如设为 `0.4` 可以限制前后穿透深度、同时保留上下左右弹性 |
| **`spring_noise`** | `0.0` | `0.0` | 给弹簧恢复力加入随时间与位置变化的轻微正弦扰动（`0..1`），打破过于机械的对称晃动 |
| **`spring_contact_limit`** | `0.0 m` | `0.04 m` | **球形碰撞体**的最大软推开距离。设为 `0` 时不做软限距；设正值时配合下述软碰撞衰减曲线使用 |
| **`spring_contact_limit_curve`** | 空（恒 `1`） | `0.5 → 1.0` | 位于 `ClothProfile` 上，按粒子深度 `0..1` 调节 `spring_contact_limit` 倍率（允许 `0..16`） |

---

## 3. Bone Spring 模式下的特殊物理规则

为了保证软体弹性自然且稳定，进入 `Bone Spring` 模式时求解器会自动应用以下专用规则：

1. **自动关闭重力**：即便 `gravity` 非零，Bone Spring 模式下重力项恒为 `0`（避免软体静态下垂偏离绑定姿势）。
2. **强制线连接与点碰撞**：强制按独立骨链（`Line`）构建，跳过 `edge_collision`、`Motion Limits`（`max_displacement` / `Backstop`）和布料自碰撞（`self_collision` / `collision_partner`）。
3. **内置高压缩 Tether 与中等距离刚度**：Tether 压缩上限自动放宽到 `0.8`（允许压缩到原长 `20%`），距离约束刚度固定为 `0.5`，固定根逆质量设为 `0.1`。
4. **球形软碰撞与 1/3 摩擦范围**：
   - 当碰撞体是 **Sphere** 且 `spring_contact_limit > 0` 时，推开位移被限制在 `spring_contact_limit * scale_ratio` 内，并随偏移接近粒子半径按最高 `85%` 柔和衰减，呈现“越压越有阻力”的弹性挤压感，且推开不引入额外反弹速度；
   - **摩擦固定为 `0.5`**，但对于**球形碰撞体**，近接触摩擦检测区自动缩小为 **`particle_radius / 3`**（即便 `spring_contact_limit = 0` 也生效），防止手部或外部球体刚靠近还没压上去时就被强摩擦粘滞拉扯；胶囊与平面仍保持 `1 × particle_radius`。
5. **风场仍可生效**：Bone Spring 不会强制屏蔽风场；若不需要软体受风吹动，请将 `wind_influence` 设为 `0`。

---

## 4. 实用调参建议

- **控制晃动速度上限**：Bone Spring 对角色瞬时转身和奔跑非常敏感，建议像内置 `Spring` 模板一样设置较低的限速与较高阻尼：
  - `damping = 0.2 ~ 0.35`
  - `world_linear_speed_limit = 1.0 ~ 2.0 m/s`
  - `local_linear_speed_limit = 1.0 ~ 2.0 m/s`
  - `world_angular_speed_limit = 360 °/s`
- **法向轴向检查**：`normal_axis` 默认为 **`+Y (1)`**。若需要用 `spring_normal_ratio < 1` 压扁某个方向的运动，先确认骨骼局部哪根轴朝外，再把 `normal_axis` 调到对应轴向（`+X / +Y / +Z / -X / -Y / -Z`）。

---

[← 上一篇：Mesh Cloth 网格布料指南](mesh_cloth.md) · [返回首页](../README.md) · [下一篇：顶点绘制与重导入 →](vertex_painting.md)
