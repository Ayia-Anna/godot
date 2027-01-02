# Cloth Sim 使用手册（Godot 原生布料模拟模块）

`cloth_sim` 是面向 Godot 4 的原生 C++ 布料与软体模拟模块，提供 **网格布料（Mesh Cloth）**、**骨骼布料（Bone Cloth）** 和 **骨骼弹簧（Bone Spring）** 三种模拟模式，配套内置 3D 编辑器工具链（顶点画笔、骨骼检索与换骨、碰撞体镜像、网格重导入重投影、实时调试器）与多线程批处理调度器。

> [!TIP]
> 第一次使用？推荐从 [安装、启用与 5 分钟快速上手](manual/getting_started.md) 开始，或直接按下方目录跳转对应专题。

---

## 核心特性一览

| 能力 | 说明 |
| --- | --- |
| **三大模拟模式** | **Mesh Cloth**（直接驱动 `MeshInstance3D` 顶点，支持多目标与减面）、**Bone Cloth**（驱动 `Skeleton3D` 骨骼链与面网络）、**Bone Spring**（软体弹性根骨摆动） |
| **稳定物理求解** | 独立固定步长（默认 90 Hz）与子步插值、未来预测显示、距离/Tether/角度恢复与限位/二面角弯曲与体积保持、世界与局部惯性限速、离心力与传送处理 |
| **碰撞与防穿透** | 球/锥形胶囊/平面外部碰撞体、点碰撞与边碰撞、相对表面摩擦、位移上限与 Backstop、自碰撞与多层布料单/双向互碰、穿插主动修复 |
| **风场系统** | 全局定向、球形定向、盒形定向、球形径向四种风区，支持自动发现、多风区叠加、衰减曲线与移动迎风 |
| **原生 Godot 工作流** | `ClothProfile` 共享配置 + 实例覆盖、4 套内置起始模板（Hair / Skirt / Cape / Spring）、4/8 骨骼权重、CPU/GPU 蒙皮与局部上传、BlendShape 表情叠加、`ClothBakeData` 烘焙缓存 |
| **完整编辑器工具** | 屏幕圆刷与世界连通面画笔、Motion 遮罩画笔、UV/顶点色导入、重导入拓扑检测与安全重投影、`BoneMap` 搜索与批量换骨、3D Gizmo 与运行时调试器 |

---

## 手册导航

### 1. 起步与安装
- [安装、启用、导出与快速上手](manual/getting_started.md) — 编辑器与导出模板准备、5 分钟跑通第一个布料、内置起始模板速查

### 2. 实战配置指南（Setup Guides）
- [Bone Cloth 骨骼布料指南](manual/bone_cloth.md) — 头发、尾巴、披风与裙摆骨链装配、网格连接模式、逐骨固定与碰撞排除
- [Mesh Cloth 网格布料指南](manual/mesh_cloth.md) — 网格绑定、多目标组合、焊接与减面、代理烘焙、BlendShape 与 GPU 蒙皮
- [Bone Spring 骨骼弹簧指南](manual/bone_spring.md) — 软体弹性根骨、法向椭球限位、球体软碰撞与防粘连特性
- [顶点绘制、贴图导入与网格重导入](manual/vertex_painting.md) — 屏幕圆刷与连通世界画笔、Motion 遮罩、贴图/顶点色通道规范、重导入重投影
- [碰撞体、跨骨镜像与 Backstop 防穿透](manual/collision_and_backstop.md) — 球/胶囊/平面配置、局部对称与跨骨镜像、点/边碰撞、Backstop 与自定义蒙皮
- [自碰撞与多层布料互碰](manual/self_collision.md) — 表面厚度与深度曲线、布料质量、单/双向互碰同步条件与残差检测
- [风场系统配置](manual/wind.md) — 四种风区模式、自动发现与多区叠加、衰减曲线、移动风与贴体遮蔽
- [运行时控制、换骨换装、剔除与调试](manual/runtime_and_workflow.md) — 时钟与 Mesh Driver、`ClothProfile` 共享覆盖、换骨工具、剔除策略、Gizmo 与 Cloth 调试器
- [性能优化与调度指南](manual/performance.md) — 调度模式、Auto 拆分阈值、减面/烘焙/GPU 蒙皮/局部上传选型与项目时钟

### 3. 组件、参数与 API 参考（Reference）
- [节点、资源与项目设置参考](manual/nodes_and_resources.md) — 全部 7 个注册类与 `physics/cloth_sim/*` 项目设置一览
- [全参数与深度曲线手册](manual/parameters.md) — 按 Inspector 分组详述全部参数、默认值、范围、曲线采样规则与 4 套内置模板对照表
- [脚本 API 与 GDScript 实战示例](manual/scripting_api.md) — 常用方法、信号及 7 个可直接复用的 GDScript 片段
- [常见问题与排错手册](manual/troubleshooting.md) — 穿模、炸飞、抖动、不更新、无固定岛、导出异常等高频问题排查

---

## 快速选型：我该用哪一种模式？

| 需求场景 | 推荐节点与模式 | 关键配置提示 |
| --- | --- | --- |
| 头发束、马尾、兽耳、尾巴、吊坠 | `ClothRigModifier3D` · **Bone Cloth** | 选 `Profiles → Starting profiles → Hair`；长发多链可开 `include_descendants` |
| 骨骼绑定的百褶裙、披风 | `ClothRigModifier3D` · **Bone Cloth** | `connection_mode` 选 **Loop / Open / Automatic**，按需开 `surface_twist` 与 `edge_collision` |
| 高精度披风、裙摆、旗帜、桌布（无专用细骨） | `ClothMesh3D` | 绘制权重与固定点 → **Bake cloth**；需要贴合骨架动作时配 **Mesh Driver** |
| 胸部、腹部、软垫、Q 弹配饰 | `ClothRigModifier3D` · **Bone Spring** | 选 `Profiles → Starting profiles → Spring`；仅球碰撞体启用软碰撞限距 |
| 骨骼修改器执行完毕后同帧驱动网格布料 | `ClothRigModifier3D` · **Mesh Driver** + `ClothMesh3D` | 网格 `update_clock = Skeleton`，`driver_path` 指向末尾的 Mesh Driver |
