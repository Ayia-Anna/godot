[首页](../README.md) / 实战配置指南 / Mesh Cloth 网格布料

# Mesh Cloth 网格布料指南

`ClothMesh3D` 直接在网格表面构建物理代理，求解后将变形写回 `MeshInstance3D` 的动态网格。它支持静态网格、4/8 骨骼蒙皮网格、BlendShape 表情叠加、多目标组合、代理减面与烘焙缓存，适合**高精度披风、长裙、旗帜、围巾、桌布及无专用骨骼的衣物**。

---

## 1. 节点结构与基础绑定

```text
MeshInstance3D         (目标渲染网格，含源 ArrayMesh / PrimitiveMesh)
└── ClothMesh3D        (target_path = ".."，默认指向父节点)
    └── ClothCollider3D (可选：直接子节点会被自动收集)
```

### 网格与变换前提
- 目标 `MeshInstance3D` 必须包含有效的三角形表面。
- 目标节点（以及驱动骨架）的全局变换必须是**正交均匀缩放（conformal）且非奇异**；非均匀缩放或零缩放会导致重置或构建失败。
- 每个拓扑上相互独立的布片（孤岛）都必须至少包含 1 个固定顶点（若 `fixed_indices` 为空，系统会自动固定静息 Y 坐标最高的一排顶点）。

### 多块 `ClothMesh3D` 共享同一个 `MeshInstance3D`
如果角色的一整套衣服合在同一个 `MeshInstance3D` 里，可以为裙摆、袖子、飘带分别挂多个 `ClothMesh3D` 指向同一个目标，只要满足：
1. 各 `ClothMesh3D` 的非零 `weights` 顶点互不重叠；
2. 它们在 `update_clock`、`driver_path`、`gpu_skinning`、`use_partial_upload` 上设置一致；
3. 不使用 `additional_targets`（多目标模式要求独占所有目标网格）。

---

## 2. 多目标组合（`additional_targets`）

当一件布料在建模时被拆成了多个 `MeshInstance3D`（例如披风表层与里衬分成两个网格节点），但希望它们作为一个整体共同求解：

1. 将第一个网格设为 `target_path`；
2. 将其余网格相对于 `ClothMesh3D` 的节点路径按顺序填入 `additional_targets`；
3. 顶点权重 `weights`、固定点 `fixed_indices` 与 `motion_mask` 会按 **主目标 → 附加目标顺序 → 各表面原始顶点顺序** 连续编号；
4. 编辑器画笔、贴图导入和重投影都原生支持同一套连续编号；
5. 请先确认所有目标的材质、Skin 与骨架路径均已配置完毕，再执行 **Bake cloth**。

> [!WARNING]
> 附加目标相对主目标的变换行列式必须为正（不支持主目标与附加目标之间一正一反的异手性混合镜像）。

---

## 3. 焊接与代理减面（Proxy Reduction）

高面数衣物直接逐顶点求解成本较高，可通过 **Proxy** 分组自动生成轻量级代理网格：

### 顶点焊接（`weld_distance`，默认 `0.00001 m`）
- UV 接缝、硬边或材质边界处往往存在坐标重合但索引不同的渲染顶点。
- `weld_distance` 会在构建代理时将距离 `<= weld_distance` 的重合顶点焊成同一个物理粒子，避免模拟时在接缝处撕裂。
- 如果模型存在两层紧贴但需要保持切口分离的布片，可将 `weld_distance` 调小或设为 `0`（或拆为两块布料）。

### 代理减面（`reduction_distance` 与 `reduction_mode`）
当 `reduction_distance > weld_distance` 时启用代理简化，变形后的代理再通过多顶点平滑权重驱动原始高模渲染顶点：

| `reduction_mode` | 算法特点 | 适用场景 |
| --- | --- | --- |
| **Lateral (0)**（默认） | 沿与父子纵轴垂直的横向聚类合并，保持每条布料链的纵向层数与边缘轮廓，并自动保护紧邻固定点的第一环和底边支撑环 | 裙摆、披风、旗帜等纵向垂坠布料 |
| **Staged (1)** | 分 5 阶阈值（`1/16 → 1`）由短边到长边逐步合并内部面片，最终阶段附加法线共面度约束，严格保留边界顶点 | 形状不规则、需要尽量保持外轮廓不变的衣物 |

> [!TIP]
> 开启 3D 工具栏 **Weights → Show proxy** 可以直接在视口预览减面后的代理拓扑与固定点。调整减面或焊接参数后请重新点击 **Bake cloth**。

---

## 4. 代理烘焙（`ClothBakeData`）

运行时从高模动态构建代理（焊接、拓扑构树、减面、映射权重）会产生首帧卡顿。推荐在编辑器中预烘焙：

1. 绘制完权重并调好 `weld_distance` / `reduction_distance` / `reduction_mode` 后，点击 3D 工具栏 **Bake cloth**；
2. 生成的 `ClothBakeData` 资源会写入 `bake_data` 属性（可直接嵌入场景，也可以在 Inspector 中另存为 `.res` 文件）；
3. 运行时会校验 `ClothBakeData` 的 **SHA-256 指纹**，检查缩放、权重、固定点、焊接、减面与源网格签名等输入。匹配时直接复用烘焙结果，跳过代理构建。修改这些输入后若未重新烘焙，运行时会重建代理。

---

## 5. 渲染写回、BlendShape 与 GPU 蒙皮

在 Inspector 的 **Rendering** 分组中可控制变形结果如何写回渲染管线：

- **`preserve_authored_frames`（默认 `true`）**
  - `true`：通过代理局部帧旋转原网格的烘焙法线与切线，完整保留硬边、光滑组和法线贴图细节；
  - `false`（未减面时）：根据变形后的三角形重新计算平滑法线与 UV 切线。
- **BlendShape 表情支持**
  - `ClothMesh3D` 原生支持 `RELATIVE` 和 `NORMALIZED` 两种 BlendShape 模式；
  - 原 `MeshInstance3D` 上的动画轨道继续正常工作，无需修改动画。求解器只基于基础姿势积分，变形后再叠加形态键偏移，且自动清零 GPU 端重复权重防止双重叠加。
- **`gpu_skinning`（默认 `false`）**
  - 关闭（CPU 蒙皮）：所有顶点在 CPU 蒙皮并写入动态缓冲，兼容所有网格与形态键；
  - 开启（GPU 蒙皮，仅限蒙皮网格）：未受布料控制的顶点（`weight == 0`）继续走 GPU 骨架着色器，受控顶点自动绑定到私有 Skin 新增的刚性槽，显著降低大网格上非布料区域的 CPU 蒙皮负担。
- **`use_partial_upload`（默认 `false`）**
  - 开启后分别对位置流和法线/切线压缩流做字节差异比较，仅上传发生变化的区段。适合“整身角色合并在一个大网格里，但只有局部衣角是布料”的场景。
- **`pause_mesh_updates`（默认 `false`）**
  - 暂停把模拟结果写回渲染网格，但物理求解继续在后台运行（可用于过场或定格对比）。

---

<a id="mesh-driver"></a>
## 6. 与骨架同帧同步（Mesh Driver）

当 `ClothMesh3D` 绑定在受 `Skeleton3D`（或 `AnimationPlayer` / IK 修改器）驱动的角色身上时，如果直接用默认的 `CLOCK_PROCESS`，可能出现**网格布料采样到上一帧骨骼姿态**导致的 1 帧滞后穿模。

标准同步做法：
1. 在 `Skeleton3D` 的修改器列表**最末尾**添加一个 `ClothRigModifier3D`，将 `mode` 设为 **Mesh Driver**；
2. 选中 `ClothMesh3D`，将 **Scheduling → `update_clock`** 改为 **Skeleton**；
3. 将 **`driver_path`** 指向刚刚创建的 **Mesh Driver** 节点。

这样骨架修改器完成后会立即在**同一帧**把最新骨骼姿态喂给 `ClothMesh3D` 求解，彻底消除 1 帧滞后。

---

[← 上一篇：Bone Cloth 骨骼布料指南](bone_cloth.md) · [返回首页](../README.md) · [下一篇：Bone Spring 骨骼弹簧指南 →](bone_spring.md)
