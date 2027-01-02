[首页](../README.md) / 实战配置指南 / 自碰撞与多层布料互碰

# 自碰撞与多层布料互碰

当一块布料大幅折叠（如长裙褶皱、宽大披风）或角色穿着多层衣物（如内衬裙 + 外层罩裙、双层袖口、左右发束）时，可通过 **Cloth Collision** 启用布料自身碰撞与多件布料互碰。

---

## 1. 自碰撞（`self_collision`）

- **适用节点**：`ClothMesh3D` 与 `ClothRigModifier3D`（`Bone Cloth` 模式；`Bone Spring` 自动跳过）。
- **开启方式**：勾选 **`self_collision = true`**。
- **底层机制**：
  - 求解器采用中位数网格步长的链式空间哈希宽相（超长图元自动走独立队列防止漏碰），每子步执行 4 轮 Jacobi 迭代；
  - 窄相包含 **边-边（Edge-Edge）**、**点-面（Point-Face）** 碰撞，以及同子步主动 **穿插修复（Edge-Face Puncture）**；
  - 拓扑上直接相邻的 1-ring 邻居与对角剪切边会自动排除，避免静止或小折角时自相顶开。

---

## 2. 表面厚度与深度曲线（`surface_thickness`）

外部碰撞体使用的是 `particle_radius`，而**布料之间（自碰撞与互碰）独立使用 `surface_thickness`**，两片布料接触时的最小分离距离为**双方厚度之和**（并自动随各自角色缩放比例缩放）：

| 参数 | 位置与默认值 | 说明 |
| --- | --- | --- |
| **`surface_thickness`** | `ClothMesh3D` 默认 `0.005 m`（5 mm）；`ClothRigModifier3D` 默认 `0.02 m`（20 mm）；范围 `0.001 ~ 0.05 m` | 基础半厚度。双层裙摆通常在 `0.004 ~ 0.01 m` 之间调节；骨链发束可适当调大以防发丝重叠 |
| **`surface_thickness_curve`** | `ClothProfile → Depth curves`（默认空，恒为 `1.0`） | 按粒子深度 `0..1` 调节厚度倍率（支持 `0..16`）。例如发根薄、发梢厚，或腰部贴身薄、下摆厚以撑开蓬松层次 |

> [!TIP]
> 保持 `surface_thickness_curve` 为空（或常数 `1`）时求解器走常量快速路径，无额外曲线开销；开启变厚曲线时宽相会自动取图元端点最大厚度扩展包围盒，窄相按接触点边参数/重心坐标精确插值。

---

## 3. 多层布料互碰（`collision_partner` 与 `sync_mode`）

### 场景 A：`ClothMesh3D` ↔ `ClothMesh3D`（支持单向与双向）
例如角色有外层裙摆 `OuterSkirt` 和内层衬裙 `InnerSkirt`：

1. 在 `OuterSkirt` 上将 **`collision_partner`** 指向 `InnerSkirt`；
2. 选择 **`sync_mode`**：
   - **Off (0)**：不启用伙伴互碰；
   - **One Way (1)**：仅本布料被伙伴推开，伙伴不受本布料反作用力（适合“外裙撞内裙，内裙不被外裙压变形”）；
   - **Two Way (2)**：双方在同一次求解步内双向互相推开，按 `cloth_mass` 分配推开比例；
3. 调节 **`cloth_mass`（`0..1`，默认 `0.0`）**：
   - 求解质量为 `1 + 50 * cloth_mass + 10 * contact`；
   - 把厚重布料（如皮质外套、内层硬衬）的 `cloth_mass` 设高（如 `0.6 ~ 1.0`），轻薄雪纺/外纱设低（`0.0 ~ 0.2`），就能让轻布料自然顺着重布料滑开而不把重布料顶歪。

> [!IMPORTANT]
> **双向 / 同步互碰的前提条件**：`ClothMesh3D` 互碰的双方必须处于同一个 `World3D`，且具有一致的 `update_clock`、`driver_path`、绑定 `Skeleton3D`、`frequency`、`max_steps` 和 `time_scale`（否则调度器会拒绝结组）。

### 场景 B：`ClothRigModifier3D` → `ClothRigModifier3D`（单向伙伴）
- 在 `Bone Cloth` 模式下，可将 `collision_partner` 指向另一个 `ClothRigModifier3D` 骨链节点；
- 本骨链会读取伙伴最近一次可用输出姿态，**单向**推开自身（常用于前发/侧发避开后发或肩饰骨链）。
- 跨类型（BoneCloth ↔ MeshCloth）双向互碰暂不支持；若需骨链与网格交互，建议通过绑骨碰撞体或统一采用同一种节点类型。

---

## 4. 诊断与性能调优（Diagnostics）

在 `ClothMesh3D` 的 **Diagnostics** 分组中有两个专为自碰撞准备的参数：

- **`candidate_capacity`（默认 `65536`）**：宽相候选对缓存上限。超出后会自动切换流式处理保证不丢接触、不爆内存；极高面数场景若经常触发流式扫描可适当调高。
- **`measure_residual`（默认 `false`）**：开启后会额外统计每帧自碰撞求解后的残余穿透量（`residual_m`），可在运行时 [Cloth 调试面板](runtime_and_workflow.md#cloth-debugger) 或 `get_simulation_stats()` 中查看。平时请保持关闭以节省一次扫描开销。

---

[← 上一篇：碰撞体与 Backstop](collision_and_backstop.md) · [返回首页](../README.md) · [下一篇：风场系统配置 →](wind.md)
