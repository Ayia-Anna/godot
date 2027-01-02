[首页](../README.md) / 组件与参数参考 / 节点、资源与项目设置

# 节点、资源与项目设置参考

`cloth_sim` 模块共注册 **7 个 Godot 类**（4 个场景节点、3 个资源类）与 **4 项 `ProjectSettings`**。所有类均自带完整的内置 XML 类文档（可在 Godot 编辑器按 `F1` 直接查阅）。

---

## 1. 类总览

| 类名 | 继承自 | 定位与职责 |
| --- | --- | --- |
| **`ClothMesh3D`** | `Node3D` | 网格布料核心节点。接管一个或多个 `MeshInstance3D`，管理代理构建、减面、烘焙加载、调度、自碰撞与动态渲染写回 |
| **`ClothRigModifier3D`** | `SkeletonModifier3D` | 骨骼布料（`Bone Cloth`）、骨骼弹簧（`Bone Spring`）与同帧网格同步驱动器（`Mesh Driver`） |
| **`ClothProfile`** | `Resource` | 可共享的物理参数与 9 条深度曲线配置资源（`.tres`），支持多节点复用与单节点局部覆盖 |
| **`ClothCollider3D`** | `Node3D` | 外部碰撞体节点，支持球体（Sphere）、锥形胶囊（Capsule）和无限平面（Plane），支持直接绑骨与局部对称 |
| **`ClothWindZone3D`** | `Node3D` | 风场区域节点，支持全局定向、球形定向、盒形定向和球形径向四种模式 |
| **`ClothBakeData`** | `Resource` | `ClothMesh3D` 的预烘焙代理与映射缓存资源（含 SHA-256 自动校验指纹） |
| **`ClothDynamicMesh`** | `ArrayMesh` | 运行期用于低开销更新位置、八面体法线/切线及动态 AABB 的动态网格底层封装 |

---

## 2. `ClothMesh3D`（`Node3D`）

### 核心枚举
- **`UpdateClock`**：
  - `CLOCK_PROCESS = 0`
  - `CLOCK_PHYSICS = 1`
  - `CLOCK_UNSCALED = 2`
  - `CLOCK_MANUAL = 3`
  - `CLOCK_SKELETON = 4`
  - `CLOCK_MANUAL_UNSCALED = 5`
- **`SolveMode`**：
  - `SOLVE_SERIAL = 0`
  - `SOLVE_PARALLEL = 1`
  - `SOLVE_BATCH = 2`
  - `SOLVE_AUTO = 3`（默认）
- **`ForceMode`**：
  - `VELOCITY_ADD = 0`（按深度质量叠加瞬时速度）
  - `VELOCITY_CHANGE = 1`（按深度质量重置速度）
  - `VELOCITY_ADD_WITHOUT_DEPTH = 10`（忽略深度质量直接叠加）
  - `VELOCITY_CHANGE_WITHOUT_DEPTH = 11`（忽略深度质量直接重置）

### 专属非物理属性（按 Inspector 分组）
| 分组 | 属性 | 默认值 | 说明 |
| --- | --- | --- | --- |
| 顶层 | `target_path` | `".."` | 主目标 `MeshInstance3D` 路径 |
| 顶层 | `enabled` | `true` | 启停布料（禁用时行为受 `keep_on_disable` 控制） |
| 顶层 | `profile` | `null` | 共享 `ClothProfile` 资源 |
| **Mesh** | `additional_targets` | `[]` | 附加 `MeshInstance3D` 相对路径列表 |
| **Mesh** | `weights` | `[]` | 逐渲染顶点连续权重 `0..1`（空数组等同全 `1.0`） |
| **Mesh** | `fixed_indices` | `[]` | 显式固定渲染顶点索引（空数组自动固定最高 Y 排） |
| **Mesh** | `motion_mask` | `[]` | 逐顶点 `max_displacement` / `Backstop` 开关（空数组等同全启用） |
| **Mesh** | `custom_skinning_bones` | `[]` | 覆盖移动代理参考姿态蒙皮的骨骼名列表 |
| **Proxy** | `weld_distance` | `0.00001 m` | 重合顶点焊接容差（`0..0.1 m`） |
| **Proxy** | `reduction_mode` | `Lateral (0)` | `Lateral (0)` / `Staged (1)` |
| **Proxy** | `reduction_distance` | `0.0 m` | 代理减面距离阈值（`<= weld_distance` 时不减面） |
| **Proxy** | `bake_data` | `null` | `ClothBakeData` 烘焙资源 |
| **Rendering** | `gpu_skinning` | `false` | 蒙皮网格保留未受控顶点走 GPU 着色器 |
| **Rendering** | `use_partial_upload` | `false` | 位置流与方向流独立差异上传 |
| **Rendering** | `preserve_authored_frames` | `true` | 旋转烘焙法切线（`false` 时从变形三角形重算） |
| **Rendering** | `normal_alignment` | `Original (0)` | `Original (0)` / `Bounds Center (1)` / `Transform (2)` |
| **Rendering** | `normal_center` | `""` | `Transform` 模式下的辐射中心节点（空则回退本节点） |
| **Rendering** | `pause_mesh_updates` | `false` | 暂停写回网格（继续求解） |
| **Scheduling** | `update_clock` | `Process (0)` | 推进时钟来源 |
| **Scheduling** | `driver_path` | `""` | `CLOCK_SKELETON` 模式下指向 `ClothRigModifier3D`（Mesh Driver） |
| **Scheduling** | `frozen` | `false` | 冻结积分，保持跟随动画参考姿态 |
| **Scheduling** | `solve_mode` | `Auto (3)` | 调度模式 |
| **Scheduling** | `auto_split_threshold` | `4096` | 单片内部拆分粒子阈值 |
| **Cloth Collision** | `self_collision` | `false` | 自碰撞开关 |
| **Cloth Collision** | `collision_partner` | `""` | 互碰目标 `ClothMesh3D` |
| **Cloth Collision** | `sync_mode` | `Off (0)` | `Off (0)` / `One Way (1)` / `Two Way (2)` |
| **Cloth Collision** | `surface_thickness` | `0.005 m` | 布料半厚度（`0.001..0.05 m`） |
| **Cloth Collision** | `cloth_mass` | `0.0` | 互碰质量权重（`0..1`） |
| **Diagnostics** | `measure_residual` | `false` | 测量自碰撞残余穿透 |
| **Diagnostics** | `candidate_capacity` | `65536` | 自碰撞候选对缓存上限 |

---

## 3. `ClothRigModifier3D`（`SkeletonModifier3D`）

### 核心枚举
- **`Mode`**：
  - `BONE_CLOTH = 0`（默认）
  - `BONE_SPRING = 1`
  - `MESH_DRIVER = 2`
- **`ForceMode`**：与 `ClothMesh3D.ForceMode` 相同。

### 专属非物理属性
| 分组 | 属性 | 默认值 | 说明 |
| --- | --- | --- | --- |
| 顶层 | `mode` | `Bone Cloth (0)` | 运行模式（Inspector 自动按模式隐藏无关项） |
| 顶层 | `bone_name` | `""` | 主链根骨名 |
| 顶层 | `tip_bone_name` | `""` | 主链末端骨名（`include_descendants = false` 时使用） |
| 顶层 | `profile` | `null` | 共享 `ClothProfile` 资源 |
| **Bone Chains** | `include_descendants` | `false` | 自动纳入 `bone_name` 下所有子孙骨骼 |
| **Bone Chains** | `fixed_bones` | `[]` | 额外固定的骨骼名列表（作为新锚点重算下游深度） |
| **Bone Chains** | `collision_exclusions` | `[]` | 排除外部与自碰撞接触的骨骼名列表 |
| **Bone Chains** | `excluded_branches` | `[]` | `include_descendants` 模式下跳过的分支根骨名 |
| **Bone Chains** | `additional_chains` | `[]` | 成对的 `[根, 末, ...]` 附加骨链 |
| **Bone Chains** | `initial_pose` | `{}` | 通过 `capture_initial_pose()` 捕获的静息参考姿态 |
| **Bone Chains** | `surface_thickness` | `0.02 m` | 骨链自碰撞与伙伴互碰半厚度（`0.001..0.05 m`） |
| **Bone Chains** | `connection_mode` | `Line (0)` | `Line (0)` / `Automatic (1)` / `Loop (2)` / `Open (3)` |
| **Bone Chains** | `connection_groups` | `[]` | 每条根链的分组 ID（仅同组内建面连接） |
| **Bone Chains** | `surface_twist` | `false` | 面连接模式下允许骨骼随表面法切帧扭转 |
| **Bone Chains** | `root_rotation_weight` | `0.5` | 根骨朝向子骨摆动的旋转比例（`0..1`） |
| **Bone Chains** | `joint_rotation_blend` | `0.5` | 中间骨在入边与出边/表面帧间的旋转混合（`0..1`） |
| **Bone Chains** | `distance_weight` | `1.0` | 额外距离权重乘数（`0..1`） |
| **Cloth Collision** | `self_collision` | `false` | 骨链自碰撞开关（仅 `Bone Cloth`） |
| **Cloth Collision** | `collision_partner` | `""` | 单向避让的目标 `ClothRigModifier3D`（仅 `Bone Cloth`） |

---

## 4. `ClothCollider3D`（`Node3D`）

| 属性 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `enabled` | `bool` | `true` | 是否启用 |
| `shape` | `int`（Enum） | `Sphere (0)` | `Sphere (0)` / `Capsule (1)` / `Plane (2)` |
| `bone_name` | `StringName` | `""` | 绑定的 `Skeleton3D` 骨骼名（空则使用自身世界变换） |
| `symmetry` | `int`（Enum） | `None (0)` | `None (0)` / `X (1)` / `Y (2)` / `Z (3)` / `XYZ (4)`（父空间或绑定骨空间局部镜像） |
| `center` | `Vector3` | `(0, 0, 0)` | 局部中心偏移 |
| `radius` | `float` | `0.1 m` | 球体半径或胶囊起点半径（`Plane` 隐藏） |
| `end_radius` | `float` | `0.1 m` | 胶囊终点半径（仅 `Capsule` 显示） |
| `segment_length` | `float` | `0.3 m` | 胶囊两端球心间距（仅 `Capsule` 显示） |
| `axis` | `int`（Enum） | `Y (1)` | 胶囊延伸轴 `X (0)` / `Y (1)` / `Z (2)`（仅 `Capsule` 显示） |
| `centered` | `bool` | `false` | 胶囊以 `center` 为球心连线中点（仅 `Capsule` 显示） |
| `reversed` | `bool` | `false` | 反转胶囊延伸方向（仅 `Capsule` 显示） |

---

## 5. `ClothWindZone3D`（`Node3D`）

| 属性 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `enabled` | `bool` | `true` | 是否启用 |
| `mode` | `int`（Enum） | `Global Direction (0)` | `GLOBAL_DIRECTION (0)` / `SPHERE_DIRECTION (1)` / `BOX_DIRECTION (2)` / `SPHERE_RADIAL (3)` |
| `strength` | `float` | `5.0` | 风力基准强度（`0..100`） |
| `turbulence` | `float` | `1.0` | 湍流乘数（`0..1`） |
| `turbulence_seed` | `int` | `0` | 噪声相位种子 |
| `radius` | `float` | `1.0 m` | 球形范围半径（仅 `Sphere Direction` / `Sphere Radial` 显示） |
| `box_size` | `Vector3` | `(2, 2, 2) m` | 盒形范围尺寸（仅 `Box Direction` 显示） |
| `attenuation` | `Curve` | `null` | 径向距离衰减曲线（仅 `Sphere Radial` 显示；空为线性） |
| `additive` | `bool` | `false` | 是否作为叠加风区（最多叠加 3 个） |

---

## 6. `ClothProfile`、`ClothBakeData` 与 `ClothDynamicMesh`

- **`ClothProfile`（`Resource`）**：包含全部 44 个物理标量/选项参数、`collision_enabled`、`edge_collision`、`gravity_direction` 及 9 条深度 `Curve`。详见 [全参数与深度曲线手册](parameters.md)。
- **`ClothBakeData`（`Resource`）**：存储紧凑二进制拓扑、映射权重与 SHA-256 校验指纹（`data: PackedByteArray`）。一般由编辑器 **Bake cloth** 或脚本 `ClothMesh3D.bake()` 自动生成，无需手工修改。
- **`ClothDynamicMesh`（`ArrayMesh`）**：提供 `update_vertices(positions, normals, tangents) -> Error`，用于将变形后的位置和八面体压缩法切线直接写入动态缓冲并同步更新 AABB。

---

[← 上一篇：性能优化与调度](performance.md) · [返回首页](../README.md) · [下一篇：全参数与深度曲线手册 →](parameters.md)
