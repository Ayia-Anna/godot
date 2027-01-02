@tool
extends EditorPlugin

func _enter_tree() -> void:
	if "--cloth-smoke" in OS.get_cmdline_user_args():
		_smoke.call_deferred()

func _smoke() -> void:
	var tool_ui = get_tree().get_first_node_in_group(&"_cloth_sim_editor")
	if not is_instance_valid(tool_ui):
		push_error("Missing built-in Cloth Tools")
		return
	var target := MeshInstance3D.new()
	target.name = "Demo"
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.DOWN])
	target.mesh = ArrayMesh.new()
	target.mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	add_child(target)
	tool_ui._edit(ClothMesh3D.new())
	tool_ui.cloth.name = "Paint"
	target.add_child(tool_ui.cloth)
	tool_ui.cloth.owner = target
	tool_ui.view = Camera3D.new()
	target.add_child(tool_ui.view)
	tool_ui.view.position.z = 3
	tool_ui.cursor = tool_ui.view.unproject_position(Vector3.ZERO)
	tool_ui.strength.value = 0.5
	tool_ui.radius.value = 2
	tool_ui._dab(false)
	var painted: PackedFloat32Array = tool_ui.cloth.weights
	tool_ui._finish_stroke()
	var history: EditorUndoRedoManager = tool_ui.get_undo_redo()
	var stack := history.get_history_undo_redo(history.get_object_history_id(tool_ui.cloth))
	var valid: bool = painted.size() == 3 and painted[0] == 0.5 and stack.undo() and tool_ui.cloth.weights.is_empty() and stack.redo() and tool_ui.cloth.weights == painted
	var cached: TriangleMesh = tool_ui.surface_tree
	tool_ui.original = painted
	tool_ui.mode.selected = tool_ui.Mode.FIXED
	tool_ui._dab(false)
	tool_ui._finish_stroke()
	valid = valid and tool_ui.surface_tree == cached and tool_ui.cloth.fixed_indices.has(0) and stack.undo() and tool_ui.cloth.fixed_indices.is_empty() and stack.redo() and tool_ui.cloth.fixed_indices.has(0)
	tool_ui.mode.selected = tool_ui.Mode.IGNORE
	tool_ui.original_pins = tool_ui.cloth.fixed_indices
	tool_ui._dab(false)
	tool_ui._finish_stroke()
	valid = valid and tool_ui.cloth.weights[0] == 0 and tool_ui.cloth.fixed_indices.is_empty() and stack.undo() and tool_ui.cloth.weights == painted and tool_ui.cloth.fixed_indices.has(0)
	var mask_ok := _paint_mask(tool_ui, stack)
	print("M7_MASK ", mask_ok)
	valid = valid and mask_ok
	tool_ui._bake()
	var scene := PackedScene.new()
	valid = valid and tool_ui.cloth.bake_data != null and scene.pack(target) == OK and ResourceSaver.save(scene, "res://painted.tscn") == OK
	if valid:
		var reloaded := ResourceLoader.load("res://painted.tscn", "", ResourceLoader.CACHE_MODE_IGNORE).instantiate() as MeshInstance3D
		valid = reloaded.get_node("Paint").weights == painted and reloaded.get_node("Paint").bake_data != null and reloaded.get_node("Paint").fixed_indices.has(0) and reloaded.get_node("Paint").motion_mask == PackedByteArray([0,1,1])
		reloaded.free()
	tool_ui.cloth.motion_mask = PackedByteArray()
	var back := PackedVector3Array([Vector3.ZERO, Vector3.DOWN, Vector3.RIGHT])
	a[Mesh.ARRAY_VERTEX] = back
	target.mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0.1,-0.1,-0.2), Vector3(0.25,-0.1,-0.2), Vector3(0.1,-0.25,-0.2)])
	target.mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	valid = valid and tool_ui._project() and not tool_ui.visible_ids.has(3) and not tool_ui.visible_ids.has(6)
	tool_ui.both_sides.button_pressed = true
	valid = valid and tool_ui._project() and tool_ui.visible_ids.has(3) and not tool_ui.visible_ids.has(6)
	tool_ui.both_sides.button_pressed = false
	tool_ui.through.button_pressed = true
	valid = valid and tool_ui._project() and tool_ui.visible_ids.has(3) and tool_ui.visible_ids.has(6)
	tool_ui.through.button_pressed = false
	tool_ui.mode.selected = tool_ui.Mode.MOVE
	var profile_ok := _profiles(tool_ui, stack)
	print("M7_PROFILE ", profile_ok)
	var inspector_ok := _inspector()
	print("M7_INSPECTOR ", inspector_ok)
	valid = valid and profile_ok and inspector_ok
	var input := ArrayMesh.new()
	var attributes := []
	attributes.resize(Mesh.ARRAY_MAX)
	attributes[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.DOWN])
	attributes[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(-0.25,0),Vector2(0.375,0),Vector2(1,0)])
	var colors := PackedColorArray([Color8(33,32,32),Color8(255,33,33),Color8(32,32,33)])
	attributes[Mesh.ARRAY_COLOR] = colors
	input.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, attributes)
	var image := Image.create(4,1,false,Image.FORMAT_RGBA8)
	for j in 3:
		image.set_pixel([3,1,0][j],0,colors[j])
	tool_ui.read_limits = true
	for map in [image,null]:
		tool_ui._import_map(input,map)
		valid = valid and tool_ui.cloth.weights == PackedFloat32Array([1,1,0]) and tool_ui.cloth.fixed_indices == PackedInt32Array([0])
		valid = valid and tool_ui.cloth.motion_mask == PackedByteArray([0,1,1]) and stack.undo()
	var other := MeshInstance3D.new()
	other.mesh = input
	target.add_child(other)
	target.mesh = input
	tool_ui.cloth.additional_targets = PackedStringArray([str(tool_ui.cloth.get_path_to(other))])
	tool_ui._weight_action(2)
	valid = valid and tool_ui.cloth.weights==PackedFloat32Array([1,1,0,1,1,0]) and tool_ui.cloth.fixed_indices==PackedInt32Array([0,3])
	valid = valid and tool_ui.cloth.motion_mask==PackedByteArray([0,1,1,0,1,1]) and tool_ui.adjacent[0].has(4)
	tool_ui.mode.selected = tool_ui.Mode.MOTION
	tool_ui.original_mask = tool_ui.cloth.motion_mask
	tool_ui._dab(false)
	tool_ui._finish_stroke()
	valid = valid and tool_ui.cloth.motion_mask == PackedByteArray([1,1,1,1,1,1]) and stack.undo()
	valid = valid and tool_ui.cloth.motion_mask == PackedByteArray([0,1,1,0,1,1])
	tool_ui.mode.selected = tool_ui.Mode.MOVE
	tool_ui._weight_action(3)
	valid = valid and tool_ui.cloth.fixed_indices==PackedInt32Array([0,3]) and tool_ui.cloth.motion_mask.size()==6
	valid = valid and stack.undo() and stack.undo()
	tool_ui.cloth.additional_targets = PackedStringArray()
	other.free()
	var collider := ClothCollider3D.new()
	var lines := PackedVector3Array()
	collider.shape = 1
	collider.center = Vector3.RIGHT
	tool_ui.gizmos._collider(collider,lines)
	valid = valid and lines.size() > 96
	var count := lines.size()
	lines.clear()
	collider.symmetry = 1
	tool_ui.gizmos._collider(collider,lines)
	valid = valid and lines.size()==count*2
	collider.free()
	var grid := PlaneMesh.new()
	grid.subdivide_width = 126
	grid.subdivide_depth = 126
	grid.orientation = PlaneMesh.FACE_Z
	target.mesh = grid
	tool_ui._weight_action(5)
	tool_ui._invalidate()
	tool_ui.cloth.weights = PackedFloat32Array()
	tool_ui.cloth.fixed_indices = PackedInt32Array()
	tool_ui.through.button_pressed = false
	tool_ui.both_sides.button_pressed = true
	var begin := Time.get_ticks_usec()
	valid = valid and tool_ui._project()
	valid = valid and tool_ui.vertices.size()==16384 and tool_ui.visible_ids.size()>10000
	var cold := Time.get_ticks_usec()-begin
	var times := []
	for j in 60:
		tool_ui.cursor = tool_ui.view.unproject_position(Vector3(float(j-30)/60,0,0))
		begin = Time.get_ticks_usec()
		tool_ui._dab(false)
		times.append(Time.get_ticks_usec()-begin)
	times.sort()
	print("M6_BRUSH vertices=",tool_ui.vertices.size()," visible=",tool_ui.visible_ids.size()," cold_us=",cold," dab_p95_us=",times[56])
	stack.clear_history()
	tool_ui._edit(null)
	target.free()
	print("M3_BRUSH ", valid)


func _paint_mask(ui, stack: UndoRedo) -> bool:
	var cloth: ClothMesh3D = ui.cloth
	var weights := cloth.weights
	var pins := cloth.fixed_indices
	ui.brush.button_pressed = true
	ui.mode.selected = ui.Mode.MOTION
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.position = ui.cursor
	click.ctrl_pressed = true
	click.pressed = true
	ui._forward_3d_gui_input(ui.view, click)
	click.pressed = false
	ui._forward_3d_gui_input(ui.view, click)
	var expected := PackedByteArray([0,1,1])
	var ok := cloth.motion_mask == expected and stack.undo() and cloth.motion_mask.is_empty() and stack.redo()
	click.ctrl_pressed = false
	click.pressed = true
	ui._forward_3d_gui_input(ui.view, click)
	ok = ok and cloth.motion_mask == PackedByteArray([1,1,1])
	ui._cancel()
	ui.brush.button_pressed = false
	ui.mode.selected = ui.Mode.MOVE
	return ok and cloth.motion_mask == expected and cloth.weights == weights and cloth.fixed_indices == pins

func _profiles(ui, stack: UndoRedo) -> bool:
	var cloth: ClothMesh3D = ui.cloth
	cloth.gravity = 3.0
	ui._profile_action(ui.ProfileAction.NEW)
	var shared := cloth.profile
	var ok := shared != null and cloth.gravity == 3.0 and stack.undo() and cloth.profile == null and stack.redo()
	shared.damping_curve = Curve.new()
	shared.damping_curve.add_point(Vector2(0, 0.25))
	shared.gravity = 7.5
	ui._profile_action(ui.ProfileAction.MAKE_UNIQUE)
	ok = ok and cloth.profile != shared and cloth.profile.damping_curve != shared.damping_curve and stack.undo() and cloth.profile == shared
	ui.recipient = cloth
	ui._save_profile("res://effective.tres")
	var saved := ResourceLoader.load("res://effective.tres", "", ResourceLoader.CACHE_MODE_IGNORE) as ClothProfile
	ok = ok and saved != null and saved.gravity == 3.0 and shared.gravity == 7.5 and saved.damping_curve.get_point_position(0).y == 0.25
	var rig := ClothRigModifier3D.new()
	rig.profile = saved
	ok = ok and rig.gravity == 3.0 and rig.profile == saved
	rig.free()
	return ok

func _shown(node: Object, field: StringName) -> bool:
	for info in node.get_property_list():
		if info.name == field:
			return bool(info.usage & PROPERTY_USAGE_EDITOR)
	return false

func _inspector() -> bool:
	var rig := ClothRigModifier3D.new()
	rig.name = "InspectorRig"
	rig.spring_noise = 0.45
	var ok := rig.mode == ClothRigModifier3D.BONE_CLOTH and _shown(rig,"self_collision") and not _shown(rig,"spring_noise")
	var packed := PackedScene.new()
	ok = ok and packed.pack(rig) == OK
	var copy := packed.instantiate() as ClothRigModifier3D
	copy.mode = ClothRigModifier3D.BONE_SPRING
	ok = ok and is_equal_approx(copy.spring_noise,0.45) and not _shown(copy,"self_collision") and _shown(copy,"spring_noise")
	copy.mode = ClothRigModifier3D.MESH_DRIVER
	ok = ok and not _shown(copy,"bone_name") and _shown(copy,"mode") and _shown(copy,"active")
	copy.free()
	rig.free()
	var shape := ClothCollider3D.new()
	ok = ok and not _shown(shape,"end_radius") and _shown(shape,"radius")
	shape.shape = 1
	ok = ok and _shown(shape,"end_radius") and _shown(shape,"segment_length") and not _shown(shape,"total_length")
	shape.shape = 2
	ok = ok and not _shown(shape,"radius")
	shape.free()
	var wind := ClothWindZone3D.new()
	ok = ok and wind.mode == ClothWindZone3D.GLOBAL_DIRECTION and not _shown(wind,"radius")
	wind.mode = ClothWindZone3D.BOX_DIRECTION
	ok = ok and _shown(wind,"box_size") and not _shown(wind,"radius")
	wind.mode = ClothWindZone3D.SPHERE_RADIAL
	ok = ok and _shown(wind,"radius") and _shown(wind,"attenuation") and not _shown(wind,"box_size")
	wind.free()
	return ok
