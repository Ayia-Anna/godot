[首页](../README.md) / 组件与参数参考 / 脚本 API 与实战示例

# 脚本 API 与 GDScript 实战示例

本页列出 `ClothMesh3D` 与 `ClothRigModifier3D` 最常用的运行时方法、信号，并提供 7 段可直接用于项目的 GDScript 代码示例。完整方法列表可在 Godot 编辑器中按 `F1` 搜索类名查看。

---

## 1. 信号（Signals）

| 信号 | 所属类 | 说明 |
| --- | --- | --- |
| `pre_simulation()` | `ClothMesh3D`, `ClothRigModifier3D` | 每次主线程开始求解前触发（延迟回调） |
| `post_simulation()` | `ClothMesh3D`, `ClothRigModifier3D` | 每次求解完成后触发（延迟回调） |
| `build_completed(success: bool)` | `ClothMesh3D`, `ClothRigModifier3D` | 构建（含异步 `request_build()`）完成时通知 |
| `mesh_changed(attached: bool)` | `ClothMesh3D` | 动态网格接管目标（`true`）或恢复原网格（`false`）时触发 |

---

## 2. 常用方法速查

### 共同控制与诊断方法（`ClothMesh3D` & `ClothRigModifier3D`）
- `add_force(direction: Vector3, velocity: float, force_mode: int = 0) -> void`：施加单帧外力冲击。
- `reset_to_pose() -> void`：立即重置回当前动画姿态（网格节点在无其他共享片时会立刻恢复源网格）。
- `teleport(delta: Transform3D) -> void`：按给定刚体变换差整体搬移所有粒子与历史碰撞体，保留飘动形态。
- `clear_profile_overrides() -> void`：清空当前节点的实例覆盖，完全恢复继承 `profile`。
- `get_contact_lines() -> PackedVector3Array`：返回最近子步世界空间碰撞接触线段点对（偶数起点、奇数终点）。
- `get_effective_weight() -> float` / `get_last_steps() -> int` / `get_max_speed() -> float` / `get_visibility_state() -> int` / `get_discarded_time() -> float`：查询实时求解状态。

### `ClothMesh3D` 专属方法
- `bake() -> Error`：生成并更新 `bake_data`。
- `request_build() -> Error` / `is_building() -> bool`：在后台线程异步构建代理网格。
- `advance(delta: float) -> Error`：在 `CLOCK_MANUAL` / `CLOCK_MANUAL_UNSCALED` 模式下手动推进。
- `flush_pending_mesh_cloths() -> void`：立即冲刷已入队的批处理网格布料。
- `get_positions() -> PackedVector3Array` / `get_particle_velocities() -> PackedVector3Array` / `get_particle_count() -> int` / `get_edge_count() -> int`
- `get_proxy_preview() -> Dictionary` / `get_simulation_stats() -> Dictionary` / `get_diagnostic() -> String`
- `set_profiling_enabled(enabled: bool)` / `take_performance_stats() -> Dictionary`

### `ClothRigModifier3D` 专属方法
- `build() -> bool`：主动触发骨骼链拓扑重建。
- `capture_initial_pose() -> bool`：捕获当前骨架姿势作为静息参考存入 `initial_pose`。
- `replace_bones(mapping: Dictionary) -> bool`：按 `{ "旧骨名": "新骨名" }` 重定向骨链与固定/排除列表（校验失败时原子回滚不改原数据）。
- `get_simulation_bones() -> PackedStringArray` / `get_connection_lines() -> PackedVector3Array` / `get_bone_preview() -> Dictionary`
- `set_frozen(frozen: bool)` / `set_pause_mesh_updates(skip: bool)`

---

## 3. GDScript 实战示例

### 示例 1：爆炸或受击冲击力（`add_force`）
```gdscript
func apply_explosion(cloth: ClothMesh3D, epicenter: Vector3, strength: float = 8.0) -> void:
	var target := cloth.get_node_or_null(cloth.target_path) as MeshInstance3D
	if target == null:
		return
	var dir := (target.global_position - epicenter).normalized()
	# VELOCITY_ADD: 按深度质量叠加，发根受冲击小、衣摆受冲击大
	cloth.add_force(dir, strength, ClothMesh3D.VELOCITY_ADD)
```

### 示例 2：瞬移角色并保持布料飘动形态（`teleport`）
```gdscript
func blink_character(character: Node3D, cloths: Array[Node], target_xform: Transform3D) -> void:
	var delta: Transform3D = target_xform * character.global_transform.affine_inverse()
	character.global_transform = target_xform
	for cloth in cloths:
		cloth.teleport(delta)
```

### 示例 3：过场动画中手动精确步进（`CLOCK_MANUAL`）
```gdscript
@export var cape: ClothMesh3D

func _ready() -> void:
	cape.update_clock = ClothMesh3D.CLOCK_MANUAL

func step_cutscene(fixed_dt: float) -> void:
	# 若需在本帧生效，先改参数再推进
	cape.wind_influence = 1.5
	var err := cape.advance(fixed_dt)
	if err != OK:
		push_warning("Manual cloth step failed: %s" % error_string(err))
```

### 示例 4：运行时后台异步构建新换上的服装（`request_build`）
```gdscript
func equip_mesh_cloth(cloth: ClothMesh3D) -> void:
	var err := cloth.request_build()
	if err != OK:
		push_warning("Async build rejected: %s" % error_string(err))
		return
	if not cloth.build_completed.is_connected(_on_cloth_ready):
		cloth.build_completed.connect(_on_cloth_ready, CONNECT_ONE_SHOT)

func _on_cloth_ready(success: bool) -> void:
	if not success:
		push_error("Cloth build failed.")
```

### 示例 5：动态修改共享 `ClothProfile` 或切回纯继承
```gdscript
func tune_cape(hero_cape: ClothMesh3D) -> void:
	if hero_cape.profile == null:
		return
	# 所有共享此 Profile 且未覆盖 bending 的布料都会同步变软
	hero_cape.profile.bending = 0.35
	# 只覆盖这件披风的重力
	hero_cape.gravity = 8.0

func restore_cape(hero_cape: ClothMesh3D) -> void:
	hero_cape.clear_profile_overrides()
```

### 示例 6：运行时重定向骨链（换骨架 / 通用装备挂件）
```gdscript
func retarget_hair(modifier: ClothRigModifier3D) -> void:
	var ok := modifier.replace_bones({
		"HairRoot_L": "J_Sec_Hair_L_01",
		"HairTip_L": "J_Sec_Hair_L_05",
	})
	if ok:
		modifier.capture_initial_pose()
		modifier.build()
```

### 示例 7：在游戏内绘制实时外部碰撞接触线（`get_contact_lines`）
```gdscript
@export var cloth: Node # ClothMesh3D 或 ClothRigModifier3D
var debug_mesh := ImmediateMesh.new()

func _ready() -> void:
	var mi := MeshInstance3D.new()
	# 接触点已采用世界坐标，避免再次应用父节点变换
	mi.top_level = true
	mi.mesh = debug_mesh
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color.RED
	mi.material_override = mat
	add_child(mi)

func _process(_delta: float) -> void:
	debug_mesh.clear_surfaces()
	var pts: PackedVector3Array = cloth.get_contact_lines()
	if pts.size() < 2:
		return
	debug_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	for p in pts:
		debug_mesh.surface_add_vertex(p)
	debug_mesh.surface_end()
```

---

[← 上一篇：全参数与深度曲线手册](parameters.md) · [返回首页](../README.md) · [下一篇：常见问题与排错手册 →](troubleshooting.md)
