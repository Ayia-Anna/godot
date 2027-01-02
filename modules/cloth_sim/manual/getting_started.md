[首页](../README.md) / 起步与安装

# 安装、启用、导出与快速上手

本页介绍如何确认 `cloth_sim` 模块已启用、如何在 5 分钟内跑通第一块网格布料与骨骼布料，以及项目导出时的模板配置。

---

## 1. 模块启用与构建

`cloth_sim` 是引擎内置 C++ 模块，编辑器工具链（**Cloth Tools**）随启用了 `cloth_sim` 和 `gdscript` 的编辑器自动加载，**正式项目不需要额外安装插件，也无需复制任何测试目录**。

- **确认模块已启用**：在编辑器中点击“添加子节点”，搜索 `ClothMesh3D` 或 `ClothRigModifier3D`。能搜索到就说明运行时模块已注册。添加并选中 `ClothMesh3D`，在 3D 视口工具栏确认能看到 **Paint cloth** 和 **Profiles**。如果工具栏缺失，请检查编辑器构建是否也启用了 `gdscript`。
- **编译选项**：默认随仓库编译启用；如需编译不含布料模块的纯净版本，可在 SCons 参数中传入 `module_cloth_sim_enabled=no`（禁用后 7 个布料类均不注册）。
- **导出项目要求**：导出游戏时必须在导出预设的 **Custom Template** 中指定与本仓库匹配的 Debug / Release 模板（普通官方模板不包含 `cloth_sim` 节点类型）。例如 Windows x86_64 下对应：
  - Debug 模板：`bin/godot.windows.template_debug.x86_64.exe`
  - Release 模板：`bin/godot.windows.template_release.x86_64.exe`

> [!NOTE]
> 导出场景时，内置的 `ClothSelection` 导出插件会自动剥离仅供编辑器重导入对比使用的隐藏元数据 `_cloth_selection`，不会污染最终导出包。

---

## 2. 5 分钟跑通：第一块网格布料（Mesh Cloth）

以一块挂在 `MeshInstance3D` 上的披风或旗帜为例：

1. **准备网格**：在 3D 场景中选中目标 `MeshInstance3D`（确保使用三角形网格且节点缩放为正的均匀缩放）。
2. **添加布料节点**：为其添加 `ClothMesh3D` 子节点。默认的 `target_path = ".."` 会自动指向父节点。
3. **套用起始模板**：选中 `ClothMesh3D`，在 3D 视口顶部工具栏点击 **Profiles → Starting profiles → Cape**（或 **Skirt**）。
4. **绘制固定点与权重**：
   - 点击工具栏 **Paint cloth** 进入绘制模式；
   - 将模式下拉框切到 **Fixed**，在披风肩部/旗杆边刷出金色固定顶点；
   - 切到 **Move** 调整可动区域权重（青色，默认 `1.0`），或用 **Ignore** / 按住 `Ctrl` 擦除不需要模拟的部位；
   - 再次点击 **Paint cloth** 退出绘制。
5. **烘焙代理并保存**：点击工具栏 **Bake cloth** 生成 `bake_data`，保存场景。
6. **运行场景**：直接运行即可看到布料在重力下自然垂落与摆动。

> [!TIP]
> 如果目标网格绑定了 `Skeleton3D`，并且希望布料在骨骼动画与修改器之后**同帧采样**，请在 `Skeleton3D` 修改器列表末尾添加一个模式为 **Mesh Driver** 的 `ClothRigModifier3D`，再把 `ClothMesh3D` 的 `update_clock` 设为 **Skeleton**、`driver_path` 指向该驱动节点。详见 [Mesh Cloth 指南](mesh_cloth.md#mesh-driver)。

---

## 3. 5 分钟跑通：第一条骨骼布料（Bone Cloth）

以角色头发或尾巴为例：

1. **添加修改器**：在角色的 `Skeleton3D` 下添加 `ClothRigModifier3D` 子节点（新建后默认即 `mode = Bone Cloth`）。
2. **选择起止骨骼**：
   - 点击 3D 视口顶部工具栏 **Bones**；
   - 在可搜索骨架树中依次设置 **Root**（链根骨）和 **Tip**（末端骨），或直接勾选 `include_descendants` 自动纳入根骨下全部子孙骨骼。
3. **套用起始模板**：点击工具栏 **Profiles → Starting profiles → Hair**。
4. **记录参考姿态（推荐）**：当骨架处于绑定/静止参考姿势时，在脚本或工具中保存好参考姿态（详见 [Bone Cloth 指南](bone_cloth.md#initial-pose)）。
5. **添加防穿模碰撞体**：在头骨或身体下添加 `ClothCollider3D`（球或胶囊），填好 `bone_name` 并将其路径加入布料的 `collider_paths`（或直接作为 `ClothRigModifier3D` 的子节点）。
6. **运行场景**：播放角色动画即可看到发束跟随惯性摆动并与头部碰撞体自然滑开。

---

## 4. 内置起始模板速查

在 3D 视口顶部工具栏点击 **Profiles → Starting profiles**，可一键生成 4 套基于米制角色调校好的原生 `ClothProfile`（每次点击都会新建独立资源与曲线，支持撤销，不会覆盖其他节点的共享资源）：

| 模板 | 适用对象 | 关键参数特征 |
| --- | --- | --- |
| **Hair** | 头发、马尾、刘海（Bone Cloth） | 重力 `4`，粒子限速 `3.5 m/s`，粒子半径 `12 mm → 5.4 mm`，角度限位 `12° → 60°`（刚度 `0.65`），摩擦 `0.05` |
| **Skirt** | 骨骼裙摆或网格裙摆 | 重力 `5`，开启 `edge_collision`，弯曲刚度 `0.65`，角度限位 `12° → 60°`，摩擦 `0.05`，恢复衰减 `0.7` |
| **Cape** | 披风、长外套下摆 | 重力 `7`，弯曲刚度 `0.35`，角度限位 `4.5° → 45°`，角度恢复 `0.15`（末梢降至 `0.015`），风深度衰减 `0.8`，摩擦 `0.1` |
| **Spring** | 弹性软体（先将模式切为 **Bone Spring**） | 重力 `0`，阻尼 `0.3`，弹簧刚度 `0.035`，最大偏移 `60 mm`，球形软碰撞限距 `20 mm → 40 mm`，严格世界/局部限速 |

> [!IMPORTANT]
> 模板不会自动切换节点上的 `mode`（使用 **Spring** 模板前需手动将 `ClothRigModifier3D.mode` 设为 **Bone Spring**）。如果节点之前已经手工改过某些物理属性（产生了实例覆盖），实例覆盖优先于 Profile；如需完全采用模板数值，请在 Inspector 中还原对应属性或调用 `clear_profile_overrides()`。

---

[← 返回首页](../README.md) · [下一篇：Bone Cloth 骨骼布料指南 →](bone_cloth.md)
