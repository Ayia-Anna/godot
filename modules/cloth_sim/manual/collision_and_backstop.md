[首页](../README.md) / 实战配置指南 / 碰撞体与 Backstop

# 外部碰撞体、跨骨镜像与 Backstop 防穿透

防止布料穿入角色身体通常需要**三层手段配合**：外部碰撞体（`ClothCollider3D`）、边碰撞与摩擦（`edge_collision` / `friction`），以及贴身防穿透的运动限制与 Backstop（`max_displacement` / `backstop_radius`）。

---

## 1. 外部碰撞体（`ClothCollider3D`）

`ClothCollider3D` 继承自 `Node3D`，支持三种几何体（Inspector 会根据 `shape` 自动隐藏无关字段）：

| `shape` | 关键参数 | 几何定义与缩放规则 |
| --- | --- | --- |
| **Sphere (0)** | `center`, `radius`（默认 `0.1 m`） | 球心位于 `center`，半径按节点全局变换的 **X 轴长度** 缩放 |
| **Capsule (1)** | `center`, `axis`（默认 `Y`）, `segment_length`（默认 `0.3 m`）, `radius`, `end_radius`, `centered`, `reversed` | 支持**两端不同半径的锥形胶囊**！`segment_length` 为两端球心间距；默认从 `center` 沿 `axis` 正向延伸，`centered = true` 以 `center` 为中点对称延伸，`reversed = true` 反向延伸；缩放取对应主轴长度 |
| **Plane (2)** | `center` | 无限半空间平面，法线为局部 `+Y` 方向，粒子被限制在法线正向一侧（适合地面、桌面、胸前挡板） |

### 碰撞体绑定与收集方式
1. **绑到骨骼**：在 `ClothCollider3D` 上直接填写 `bone_name`（无需额外建 `BoneAttachment3D`），运行期会自动按 `Skeleton3D` 对应骨骼的全局姿态乘以碰撞体局部变换求解。
2. **让布料识别碰撞体**（两种方式可混用，内部按实例 ID 自动去重）：
   - 将 `ClothCollider3D` 直接作为 `ClothMesh3D` 或 `ClothRigModifier3D` 的**直接子节点**；
   - 或在布料节点的 **Colliders → `collider_paths`** 中添加碰撞体路径（推荐多个布片共用一套身体碰撞体时使用）。

---

## 2. 局部对称与跨骨骼镜像

### 方式 A：单节点局部对称（`symmetry`）
在单个 `ClothCollider3D` 上设置 `symmetry`（`None / X / Y / Z / XYZ`），系统会在其**直接父节点或绑定骨自身的局部空间**中自动生成一份镜像碰撞体。适合位于角色中轴骨（如 `Hips`、`Chest`、`Head`）上的左右对称胶囊。

### 方式 B：跨骨骼镜像（工具栏 **Bones → Mirror collider · skeleton X**）
当碰撞体绑在左肢骨骼（例如 `LeftUpperLeg`）上、需要镜像到右肢骨骼（`RightUpperLeg`）时：
1. 选中该 `ClothCollider3D`（已填好源 `bone_name`）；
2. 点击 3D 工具栏 **Bones**，操作切到 **Mirror collider · skeleton X**；
3. 在骨架树中选中对侧目标骨（支持拖入 `BoneMap` 按标准名检索），预览镜像后的局部中心并确认；
4. 工具会按两侧全局 rest 姿态与骨架 X 对称面换算变换，创建一个**右手坐标系（无负缩放）**的独立镜像碰撞体节点 `Mirror_<目标骨>`，保留偏心与尺寸，并自动同步加入同骨架上引用了源碰撞体的布料 `collider_paths`（支持一次撤销）。

> [!NOTE]
> 跨骨骼镜像创建的是**独立子节点**，之后修改源碰撞体的尺寸或偏移不会自动同步到镜像节点，两边可独立微调。

---

## 3. 点碰撞、边碰撞与摩擦

在布料节点或 `ClothProfile` 的 **Colliders** 分组中配置：

- **`collision_enabled`（默认 `true`）**：总开关。求解器对球与胶囊自动做扫掠 AABB 宽相过滤 + 移动帧连续扫掠检测（含旋转胶囊多段采样），避免高速踢腿/挥手直接穿透布料。
- **`particle_radius`（默认 `0.02 m`）** 与 **`particle_radius_curve`**：控制粒子碰撞球半径。头发通常根部粗、发梢细（如 `Hair` 模板：`12 mm` + 曲线 `1.0 → 0.45`）。
- **`edge_collision`（默认 `false`）**：开启后在点碰撞之外，进一步检测每条布料边与球/锥形胶囊的精确包络接触。**裙摆、披风、宽袖口强烈建议开启**，可有效消除“顶点没穿但连线横切进大腿”的穿模。
- **`friction`（默认 `0.0`，建议 `0.05 ~ 0.15`）**：
  - 同时控制相对移动碰撞面的**静摩擦粘附阈值**与**动摩擦切向阻尼**；
  - 即使 `friction = 0`，接触接近度仍会自动参与质量加权（贴体粒子变重、不易抖动）和风场遮蔽（贴着身体的布料少受风吹）。

---

## 4. 位移上限（Max Displacement）与 Backstop

对于紧贴身体或头发贴头皮的区域，单靠外部碰撞体往往难以完全兜住极端动作。**Motion Limits** 分组提供了基于动画参考姿态的强硬防线（且在所有约束中优先级最高，排在碰撞与距离之后）：

- **`max_displacement`（默认 `0` 关闭）** + **`max_displacement_curve`**：限制活动粒子偏离当前动画位置的最大球形半径（按 `depth²` 采样曲线，根部小、末梢大）。
- **`backstop_radius`（默认 `0` 关闭）** + **`backstop_distance`** + **`backstop_curve`**：
  - 在每个活动粒子的动画位置**背面**（沿 `-normal` 方向偏移 `backstop_distance + backstop_radius` 处）放置一个虚拟阻挡球，禁止粒子向身体内侧退入该球体内；
  - **`backstop_radius` 越大，阻挡面越平直**（常用 `0.5 ~ 10.0 m`）；`backstop_distance` 控制允许向内微凹的余量（按 `depth²` 采样曲线）；
  - 可用 **`motion_stiffness`（默认 `1.0`）** 柔和化约束强度；
  - 对不想受此限制的局部区域（如自由垂落的发尾或衣角），用画笔的 **Motion mask** 关闭对应顶点的遮罩即可。
- **`normal_axis`（默认 `+Y (1)`）**：定义粒子局部参考帧的哪一根轴作为 Backstop 法线方向（网格模式下 `+Y` 对应顶点法线，也可选其他切线帧方向）。

> [!TIP]
> 选中 `ClothMesh3D` 后勾选 **Weights → Show Motion and Backstop**，可以在 3D 视口直接预览前 256 个代理顶点的 `max_displacement` 球与 `Backstop` 阻挡球，一边调参数一边看球面位置是否贴合身体。

---

## 5. 法线对齐与自定义蒙皮（`ClothMesh3D` 进阶防穿透）

### 法线对齐（`normal_alignment`）
当网格表面褶皱复杂或双面片法线方向杂乱导致 Backstop 推错方向时，可在 **Rendering** 分组调整 `normal_alignment`：
- **Original (0)**（默认）：使用网格自身顶点法线；
- **Bounds Center (1)**：以布料包围盒中心为起点，向各顶点发散径向法线（适合整圈裙摆、短发球形外扩）；
- **Transform (2)**：以 `normal_center` 指定节点（留空则回退布料自身节点）的位置为辐射中心生成径向法线。

### 自定义蒙皮（`custom_skinning_bones`）
如果原始衣物的骨骼权重画得不好（例如长裙只绑在骨盆上、走路时大腿直接踢穿静态参考姿态），导致 `Backstop` 或 `angle_recovery_stiffness` 把布料往错误方向拉：
1. 在 `ClothMesh3D` 的 **Mesh → `custom_skinning_bones`** 中填入同一 `Skeleton3D` 下需要参与参考姿态驱动的骨骼名（如 `Hips`、`LeftUpperLeg`、`RightUpperLeg`），也可以在工具栏 **Bones** 里直接搜索勾选；
2. 求解器会为移动代理粒子自动计算距离反比 4 骨权重并同时驱动参考位置与参考法线；
3. 当 `blend_weight` 降为 `0` 时，渲染顶点依然会平滑回到原网格作者绑定的蒙皮姿态，不会破坏原模型造型。

---

[← 上一篇：顶点绘制与重导入](vertex_painting.md) · [返回首页](../README.md) · [下一篇：自碰撞与多层布料互碰 →](self_collision.md)
