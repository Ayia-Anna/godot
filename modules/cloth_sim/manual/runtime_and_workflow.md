[首页](../README.md) / 实战配置指南 / 运行时控制、换骨与调试

# 运行时控制、换骨换装、剔除与调试

本页覆盖实际项目落地中最常用的工程工作流：`ClothProfile` 共享与实例覆盖、时钟与手动推进、换骨与跨节点重绑、传送与缩放、视锥/距离剔除，以及 3D Gizmo 与运行时调试器。

---

## 1. 共享参数与实例覆盖（`ClothProfile`）

`ClothProfile` 是可复用的 `.tres` 资源，保存全部物理标量参数、碰撞开关、重力方向和 **9 条深度曲线**。

### 工具栏快捷操作（Profiles 菜单）
- **New profile**：新建一个采用原生默认值的空白 `ClothProfile`；
- **Make unique**：深复制当前 `ClothProfile` 及全部曲线并赋回当前节点（支持撤销），方便在不影响其他角色的前提下独立微调；
- **Save effective profile as…**：把当前节点正在生效的全部物理参数（含 Profile 与节点覆盖值）合并另存为一个新的项目 `.tres` 文件，**不修改原共享资源，也不改变原节点引用**；
- **Starting profiles → Hair / Skirt / Cape / Spring**：一键创建 4 套官方起始模板。

### 覆盖与继承规则
- 在已挂载 `ClothProfile` 的节点上修改任意物理参数时，仅该参数会被记录为**实例覆盖值**，优先于 Profile 生效；其余未改动参数继续实时跟随共享 Profile 变化。
- 在 Inspector 中点击属性旁的**还原箭头**即可恢复单项继承；在脚本中调用 `clear_profile_overrides()` 可一键清空所有实例覆盖。
- 场景相关配置（目标网格路径、骨骼路径、碰撞体路径、风区路径、时钟与画笔数据）始终保存在场景节点上，不会混入 `ClothProfile`。

---

## 2. 更新时钟与推进来源（`update_clock`）

`ClothMesh3D` 通过 **Scheduling → `update_clock`** 独占选择唯一的推进时钟来源（避免自动与手动冲突）：

| `update_clock` | 推进时机 | 全局布料时间倍率 | 说明 |
| --- | --- | :---: | --- |
| **Process (0)**（默认） | 渲染帧 `_process` | 生效 | 最常用的自动更新模式 |
| **Physics (1)** | 物理帧 `_physics_process` | 生效 | 需要与物理刚体步调一致时使用 |
| **Unscaled (2)** | 渲染帧（不受 `Engine.time_scale` 影响） | **忽略** | 暂停菜单/慢动作过场里仍需正常飘动的布料（仍响应实例 `time_scale`） |
| **Manual (3)** | 仅由脚本调用 `advance(delta)` 推进 | 生效 | 过场录屏、确定性回放、自定义调度 |
| **Skeleton (4)** | 由 `driver_path` 指向的 **Mesh Driver** 推进 | 生效 | **蒙皮角色推荐**：保证在 `Skeleton3D` 修改器执行完后同帧采样 |
| **Manual Unscaled (5)** | 仅由脚本调用 `advance(delta)` 推进 | **忽略** | 手动推进且不受全局布料时间倍率影响 |

> [!NOTE]
> 在非 Manual 模式下调用 `advance(delta > 0)` 会返回 `ERR_UNAVAILABLE` 防止重复推进；调用 `advance(0)` 可在不推进时间的前提下提前注册共享组成员。

---

## 3. 传送、重置与动态缩放

### 自动瞬移检测（Teleport 分组）
当角色瞬移、切镜头或瞬间大角度转身时，若不处理会产生巨大惯性撕扯。可在 **Teleport** 分组配置：
- **`teleport_mode`**：
  - `None (0)`（默认）：不自动检测；
  - `Reset (1)`：单帧位移 `>= teleport_distance * scale_ratio`（默认 `0.5 m`）或单帧旋转 `>= teleport_rotation`（默认 `90°`）时自动重置回当前动画姿势并触发 `stabilization_time` 柔和平稳过渡；
  - `Keep (2)`：触发阈值时将全部粒子与速度整体刚性搬移到新姿态，**保持瞬移瞬间的飘动形状不断裂**。
- 也可以在脚本中显式调用 `teleport(delta_transform)` 或 `reset_to_pose()`。

### 锚点跟随（`anchor_path` 与 `anchor_inertia`）
如果角色坐在高速移动的载具或电梯上，可将载具节点设为 `anchor_path`：
- `anchor_inertia = 0.0`（默认）：布料完全随锚点运动，不产生额外惯性甩动；
- `anchor_inertia = 1.0`：完全忽略锚点参考，完整感受锚点带来的加速度；
- 中间值可按比例保留车体晃动感。

### 均匀缩放支持
运行期对角色做**正的均匀缩放**时，求解器会自动按 `scale_ratio` 缩放粒子位置、速度、粒子半径、表面厚度、运动限位、重力与移动风。若发生负缩放镜像或非均匀缩放，布料会自动安全重置。

---

## 4. 骨架搜索、BoneMap 与批量换骨（Bones 工具）

选中任意 `ClothRigModifier3D`、`ClothMesh3D` 或 `ClothCollider3D`，点击 3D 工具栏 **Bones** 即可打开骨架装配工具：

1. **搜索与校验**：按骨名或拖入 `BoneMap` 按 `SkeletonProfile` 标准名过滤，树形预览完整父路径；操作前自动校验缺骨、重复骨与非法父子链。
2. **常用单节点装配**：
   - `ClothRigModifier3D`：设置 Root / Tip、追加链（依次选根和末）、切换 `excluded_branches` / `fixed_bones` / `collision_exclusions`；
   - `ClothMesh3D`：切换 `custom_skinning_bones`；
   - `ClothCollider3D`：绑定 `bone_name` 或执行 **Mirror collider · skeleton X**。
3. **跨节点批量换骨（Rebind cloth on this skeleton）**：
   - 在文本框中每行填写一对 `旧骨名 = 新骨名`（右侧支持 `BoneMap` 标准名自动解析）；
   - 工具会扫描当前场景内绑在该骨架上的所有 `ClothRigModifier3D`、`ClothMesh3D`（自定义蒙皮）及关联 `ClothCollider3D`，全部校验通过后**一次提交、一次撤销**，并自动清空受影响的 `initial_pose` 与 `bake_data`（不修改原导入 Skin）。

---

## 5. 可见性剔除与禁用保活（Visibility）

为了减少屏幕外与远处角色的布料开销，可在 **Visibility** 分组配置：

- **`camera_culling`**：
  - `Off (0)`（默认）：始终模拟；
  - `Reset (1)`：离开相机视锥后暂停并重置回原始姿势（同时恢复原始网格）；
  - `Keep (2)`：离开视锥后冻结保留当前粒子状态，回到画面后平滑续播。
- **`visibility_notifier`**：可选指向一个 `VisibleOnScreenNotifier3D`；留空时直接用当前主相机的视锥平面检测布料包围盒。
- **`cull_distance`（默认 `0` 关闭）** + **`fade_ratio`（默认 `0.2`）** + **`distance_reference`**：
  - 测量布料节点到参考节点（留空为主相机）的距离；
  - 在 `[cull_distance * (1 - fade_ratio), cull_distance]` 区间内自动把模拟权重线性淡出至 `0`，超过 `cull_distance` 后暂停模拟。
- **`keep_on_disable`（默认 `false`）**：禁用节点（`enabled = false` 或 `active = false`）时保留求解状态；共享网格上的禁用布片会临时退出更新组，重新启用且组仍兼容时直接无缝续播。

---

<a id="cloth-debugger"></a>
## 6. 运行时调试器（Cloth Debugger）

排查运行期穿模、碰撞失效或调度异常时，无需手写调试代码：

1. 用本仓库编辑器启动游戏（Debug 构建自带按需采样端点，**Release 导出包完全不包含此代码，零开销**）；
2. 在编辑器底部 **Debugger** 面板切换到 **`Cloth`** 页签；
3. 点击 **Refresh cloth**，从下拉框中选择当前运行场景中的任意 `ClothMesh3D` 或 `ClothRigModifier3D`（也可手填相对场景根的节点路径）；
4. 打开 **Sample** 开关，面板每 `0.25 s` 拉取一次实时快照，可切换 **`XY` / `XZ` / `ZY`** 正交视图：
   - **金色圆**：固定点；
   - **青色圆**：活动粒子及其真实 `particle_radius`；
   - **灰线**：拓扑/骨骼连接；
   - **红线**：最近子步外部碰撞接触修正方向与深度；
   - **状态栏**：实时显示当前时钟模式、实际调度模式与批宽、本帧子步数、固定/总点数、最大接触修正（mm）、互碰峰值穿透与残差（开启 `measure_residual` 时）。
5. 切离该页签会自动暂停请求，关闭 **Sample** 会立即释放快照缓存。

---

[← 上一篇：风场系统配置](wind.md) · [返回首页](../README.md) · [下一篇：性能优化与调度指南 →](performance.md)
