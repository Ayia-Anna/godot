@tool
extends EditorPlugin

var selected: Node
var cloth: ClothMesh3D
var controls := HBoxContainer.new()
var save_picker := EditorFileDialog.new()
var recipient: Node
var toolbar := HBoxContainer.new()
var snapshots := SelectionTools.new()
var snapshot := {}
var preview := {}
var review := ConfirmationDialog.new()
var tolerance := SpinBox.new()
var world_radius := SpinBox.new()
var connected: Array[PackedInt32Array] = []
var surfaces := []
var triangles := PackedInt32Array()
var distances := {}
var brush := Button.new()
var radius := SpinBox.new()
var strength := SpinBox.new()
enum Mode { MOVE, FIXED, IGNORE, SMOOTH, MOTION }
enum ProfileAction { NEW, MAKE_UNIQUE, SAVE, HAIR, SKIRT, CAPE, SPRING }
var debugger_tools := ClothDebugger.new()
var gizmos := ClothGizmo.new()
var options := MenuButton.new()
var bone_paint := OptionButton.new()
var bone_menu := Button.new()
var rig_tools := RigTools.new()
var library := MenuButton.new()
var falloff := false
var channel := 0
var read_limits := false
var texture_dialog := EditorFileDialog.new()
var adjacent: Array[PackedInt32Array] = []
var mode := OptionButton.new()
var through := CheckBox.new()
var both_sides := CheckBox.new()
var original_mask := PackedByteArray()
var original_pins := PackedInt32Array()
var source: Mesh
var cached_weld := -1.0
var cached_scale := 0.0
var paint_paths := PackedStringArray()
var paint_meshes: Array[Mesh] = []
var paint_transforms: Array[Transform3D] = []
var vertices := PackedVector3Array()
var normals := PackedVector3Array()
var surface_tree: TriangleMesh
var projection_key := []
var projected := PackedVector2Array()
var visible_ids := PackedInt32Array()
var drawing := false
var original := PackedFloat32Array()
var cursor := Vector2.ZERO
var view: Camera3D

func _enter_tree() -> void:
	add_node_3d_gizmo_plugin(gizmos)
	EditorInterface.get_inspector().property_edited.connect(_refresh_shape)
	options.text = "Weights"
	var menu := options.get_popup()
	for title in ["Import texture · UV", "Import texture · UV2", "Import vertex colors", "Select all", "Invert", "Clear"]:
		menu.add_item(title)
	for title in ["Soft brush", "Blue channel controls Motion", "Show proxy", "Show Motion and Backstop","Show depth and frames"]:
		menu.add_check_item(title)
	menu.add_item("Review selection / reproject…", 11)
	menu.add_check_item("Connected world brush", 12)
	add_debugger_plugin(debugger_tools)
	add_export_plugin(snapshots)
	EditorInterface.get_resource_filesystem().resources_reimported.connect(_reimported)
	review.title = "Review cloth selection"
	review.ok_button_text = "Apply projection"
	review.confirmed.connect(_accept_projection)
	add_child(review)
	for box in [world_radius,tolerance]:
		box.step = 0.0001
		box.min_value = 0.0001
		box.max_value = 100
		box.suffix = "m"
		box.hide()
		controls.add_child(box)
	world_radius.value = 0.1
	tolerance.value = 0.002
	tolerance.prefix = "Match"
	menu.id_pressed.connect(_weight_action)
	texture_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	texture_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	texture_dialog.add_filter("*.png,*.tga,*.webp", "Weight map")
	texture_dialog.file_selected.connect(_load_map)
	add_child(texture_dialog)
	bone_menu.text = "Bones"
	rig_tools.plugin = self
	add_child(rig_tools)
	bone_menu.pressed.connect(func(): rig_tools.open_for(selected))
	toolbar.add_child(bone_menu)
	for label in ["Pick off","Pin bone","Exclude contacts"]:
		bone_paint.add_item(label)
	bone_paint.item_selected.connect(func(_id): update_overlays())
	toolbar.add_child(bone_paint)
	controls.add_child(options)
	brush.text = "Paint cloth"
	brush.toggle_mode = true
	brush.tooltip_text = "Drag to paint visible vertices. Ctrl ignores them."
	controls.add_child(brush)
	for title in ["Move", "Fixed", "Ignore", "Smooth", "Motion mask"]:
		mode.add_item(title)
	mode.item_selected.connect(_set_brush_mode)
	controls.add_child(mode)
	through.text = "Through"
	through.toggled.connect(func(_on): update_overlays())
	controls.add_child(through)
	both_sides.text = "Both sides"
	both_sides.toggled.connect(func(_on): update_overlays())
	controls.add_child(both_sides)
	radius.min_value = 2
	radius.max_value = 256
	radius.value = 36
	radius.suffix = "px"
	controls.add_child(radius)
	strength.min_value = 0
	strength.max_value = 1
	strength.step = 0.05
	strength.value = 1
	strength.prefix = "Weight"
	controls.add_child(strength)
	var bake := Button.new()
	bake.text = "Bake cloth"
	bake.pressed.connect(_bake)
	controls.add_child(bake)
	toolbar.add_child(controls)
	library.text = "Profiles"
	library.get_popup().add_item("New profile", ProfileAction.NEW)
	library.get_popup().add_item("Make unique", ProfileAction.MAKE_UNIQUE)
	library.get_popup().add_item("Save effective profile as…", ProfileAction.SAVE)
	library.get_popup().add_separator("Starting profiles")
	library.get_popup().add_item("Hair", ProfileAction.HAIR)
	library.get_popup().add_item("Skirt", ProfileAction.SKIRT)
	library.get_popup().add_item("Cape", ProfileAction.CAPE)
	library.get_popup().add_item("Spring", ProfileAction.SPRING)
	library.get_popup().id_pressed.connect(_profile_action)
	toolbar.add_child(library)
	save_picker.access = EditorFileDialog.ACCESS_RESOURCES
	save_picker.add_filter("*.tres", "Cloth profile")
	save_picker.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
	save_picker.file_selected.connect(_save_profile)
	add_child(save_picker)
	add_to_group(&"_cloth_sim_editor")
	add_control_to_container(CONTAINER_SPATIAL_EDITOR_MENU, toolbar)
	toolbar.hide()


func _refresh_shape(_property: StringName) -> void:
	var obj := EditorInterface.get_inspector().get_edited_object()
	if obj is ClothRigModifier3D and obj == selected:
		bone_paint.visible = obj.mode != ClothRigModifier3D.MESH_DRIVER
	if obj is Node3D and gizmos._has_gizmo(obj):
		obj.update_gizmos()

func _exit_tree() -> void:
	remove_debugger_plugin(debugger_tools)
	remove_export_plugin(snapshots)
	remove_node_3d_gizmo_plugin(gizmos)
	_cancel()
	_invalidate()
	remove_control_from_container(CONTAINER_SPATIAL_EDITOR_MENU, toolbar)
	toolbar.queue_free()

func _handles(object: Object) -> bool:
	return object is ClothMesh3D or object is ClothRigModifier3D or object is ClothCollider3D

func _edit(object: Object) -> void:
	_cancel()
	_invalidate()
	selected = object as Node
	bone_paint.select(0)
	bone_paint.visible = object is ClothRigModifier3D and object.mode != ClothRigModifier3D.MESH_DRIVER
	cloth = object as ClothMesh3D
	controls.visible = cloth != null
	library.visible = not object is ClothCollider3D
	rig_tools.hide()
	review.hide()
	preview.clear()
	options.text = "Weights"
	_check_selection.call_deferred()

func _make_visible(visible: bool) -> void:
	toolbar.visible = visible and is_instance_valid(selected)
	if not visible:
		_cancel()

func _set_brush_mode(id: int) -> void:
	_cancel()
	strength.visible = id == Mode.MOVE or id == Mode.SMOOTH
	brush.tooltip_text = "Paint Motion and Backstop. Ctrl disables both." if id == Mode.MOTION else "Drag to paint visible vertices. Ctrl ignores them."

func _cancel() -> void:
	if drawing and is_instance_valid(cloth):
		cloth.weights = original
		cloth.fixed_indices = original_pins
		cloth.motion_mask = original_mask
	drawing = false
	update_overlays()

func _commit(property: String, before, after) -> void:
	if before == after:
		return
	var history := get_undo_redo()
	history.create_action("Cloth " + property, UndoRedo.MERGE_DISABLE, selected)
	if property == "motion_mask":
		_bind_selection(history)
		history.add_do_property(cloth,"bake_data",null)
		history.add_undo_property(cloth,"bake_data",cloth.bake_data)
	history.add_do_property(selected, property, after)
	history.add_undo_property(selected, property, before)
	history.commit_action()

func _bake() -> void:
	if not is_instance_valid(cloth):
		return
	_check_selection()
	if snapshot.is_empty() or _changed():
		_weight_action(11)
		return
	var weights := cloth.weights
	if weights.is_empty():
		weights.resize(vertices.size())
		weights.fill(1.0)
	if weights.size() == vertices.size():
		var missing := SelectionTools.islands(adjacent,weights,cloth.fixed_indices,vertices)
		if not missing.is_empty():
			push_warning("Unanchored cloth islands at vertices %s. Paint fixed points before baking." % [missing.slice(0,12)])
			return
	var old := cloth.bake_data
	var err := cloth.bake()
	if err == OK:
		_commit("bake_data", old, cloth.bake_data)
	else:
		push_warning("Check mesh weights, skin and pins. " + error_string(err))

func _invalidate() -> void:
	for mesh in paint_meshes:
		if mesh.changed.is_connected(_invalidate):
			mesh.changed.disconnect(_invalidate)
	paint_paths.clear()
	paint_meshes.clear()
	paint_transforms.clear()
	source = null
	snapshot = {}
	connected.clear()
	triangles.clear()
	surfaces = []
	vertices.clear()
	adjacent.clear()
	normals.clear()
	projection_key.clear()
	visible_ids.clear()
	surface_tree = null

func _ensure_mesh(target: MeshInstance3D) -> bool:
	var parts: Array[Mesh] = [target.mesh]
	var transforms: Array[Transform3D] = [Transform3D.IDENTITY]
	var nodes := [target]
	if absf(target.global_basis.determinant()) <= 0.00001:
		return false
	for path in cloth.additional_targets:
		var part := cloth.get_node_or_null(NodePath(path)) as MeshInstance3D
		if not part or not part.mesh or nodes.has(part):
			return false
		nodes.append(part)
		parts.append(part.mesh)
		transforms.append(target.global_transform.affine_inverse() * part.global_transform)
	var paths := PackedStringArray()
	for node in nodes:
		paths.append(str(cloth.get_path_to(node)))
	var scale := target.global_basis.y.length()
	if parts == paint_meshes and transforms == paint_transforms and paths == paint_paths and cached_weld == cloth.weld_distance and is_equal_approx(scale,cached_scale):
		return true
	_invalidate()
	cached_scale = scale
	cached_weld = cloth.weld_distance
	paint_paths = paths
	paint_meshes = parts
	paint_transforms = transforms
	source = target.mesh
	var faces := PackedVector3Array()
	for i in parts.size():
		if not parts[i].changed.is_connected(_invalidate):
			parts[i].changed.connect(_invalidate)
		_append_mesh(parts[i],transforms[i],faces,paths[i])
	connected = adjacent.duplicate()
	for i in normals.size():
		normals[i] = normals[i].normalized()
	snapshot = SelectionTools.snapshot(vertices,normals,triangles,surfaces)
	tolerance.visible = _changed()
	# Join coincident copies for the smoothing brush without changing render indices.
	var seams := {}
	var representatives: PackedInt32Array = cloth.get_weld_map(vertices,scale)
	for i in representatives.size():
		var root := representatives[i]
		if root == i:
			continue
		if not seams.has(root):
			seams[root] = [root]
		seams[root].append(i)
	for copies in seams.values():
		if copies.size()<2:
			continue
		var ring := {}
		for i in copies:
			for j in adjacent[i]:
				ring[j] = true
		var shared := PackedInt32Array(ring.keys())
		for i in copies:
			adjacent[i] = shared
	if not faces.is_empty():
		surface_tree = TriangleMesh.new()
		surface_tree.create_from_faces(faces)
	return true

func _append_mesh(mesh: Mesh, local: Transform3D, faces: PackedVector3Array, path: String) -> void:
	for surface in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(surface)
		var points: PackedVector3Array = local * PackedVector3Array(arrays[Mesh.ARRAY_VERTEX])
		var indices := PackedInt32Array()
		if arrays[Mesh.ARRAY_INDEX] != null:
			indices = arrays[Mesh.ARRAY_INDEX]
		var offset := vertices.size()
		vertices.append_array(points)
		var label: String = mesh.surface_get_name(surface) if mesh is ArrayMesh else ""
		surfaces.append({key=[path,surface,label],first=offset,end=vertices.size()})
		normals.resize(vertices.size())
		adjacent.resize(vertices.size())
		if mesh is ArrayMesh and mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		for j in range(0, (points.size() if indices.is_empty() else indices.size()) - 2, 3):
			var a := j if indices.is_empty() else indices[j]
			var b := j+1 if indices.is_empty() else indices[j+1]
			var c := j+2 if indices.is_empty() else indices[j+2]
			var n := (points[c] - points[a]).cross(points[b] - points[a])
			for i in [a, b, c]:
				for j2 in [a,b,c]:
					if i != j2 and not adjacent[offset+i].has(offset+j2):
						adjacent[offset+i].append(offset+j2)
				normals[offset+i] += n
				faces.append(points[i])
				triangles.append(offset+i)

func _project() -> bool:
	var target := cloth.get_node_or_null(cloth.target_path) as MeshInstance3D
	if not target or not target.mesh:
		return false
	if not _ensure_mesh(target):
		return false
	var key := [view.get_camera_transform(), view.get_camera_projection(), view.get_viewport().get_visible_rect(), target.global_transform, through.button_pressed, both_sides.button_pressed]
	if projection_key == key:
		return true
	projection_key = key
	visible_ids.clear()
	projected.resize(vertices.size())
	var inverse := target.global_transform.affine_inverse()
	for i in vertices.size():
		var point := target.to_global(vertices[i])
		if not view.is_position_in_frustum(point):
			continue
		var pixel := view.unproject_position(point)
		if not through.button_pressed:
			var eye := inverse * view.project_ray_origin(pixel)
			var ray := vertices[i] - eye
			if not both_sides.button_pressed and not normals[i].is_zero_approx() and ray.dot(normals[i]) >= 0:
				continue
			if surface_tree and not surface_tree.intersect_segment(eye, vertices[i] - ray * 0.00001).is_empty():
				continue
		projected[i] = pixel
		visible_ids.append(i)
	return true

func _bind_selection(history: EditorUndoRedoManager) -> void:
	if snapshot.is_empty() or not is_instance_valid(cloth):
		return
	var prior = cloth.get_meta(SelectionTools.KEY, {})
	if prior.get("id") != snapshot.id:
		history.add_do_method(cloth, "set_meta", SelectionTools.KEY, snapshot)
		history.add_undo_method(cloth, "set_meta", SelectionTools.KEY, null if prior.is_empty() else prior)

func _changed() -> bool:
	return cloth.get_meta(SelectionTools.KEY, {}).get("id", snapshot.id) != snapshot.id

func _check_selection() -> void:
	if not is_instance_valid(cloth) or not cloth.is_inside_tree():
		return
	var target := cloth.get_node_or_null(cloth.target_path) as MeshInstance3D
	if target and target.mesh and _ensure_mesh(target):
		tolerance.visible = _changed()
		options.text = "Weights (!)" if _changed() else "Weights"

func _reimported(_paths: PackedStringArray) -> void:
	if is_instance_valid(cloth):
		_cancel()
		_invalidate()
		_check_selection.call_deferred()

func _preview() -> void:
	preview.clear()
	var prior: Dictionary = cloth.get_meta(SelectionTools.KEY, snapshot)
	var input := [cloth.weights,cloth.fixed_indices,cloth.motion_mask]
	var n: int = prior.points.size()
	if input[0].size() not in [0,n] or input[2].size() not in [0,n]:
		review.dialog_text = "Source has %d vertices, %d weights and %d Motion values. Reimport attributes or clear." % [n,input[0].size(),input[2].size()]
		review.get_ok_button().disabled = true
	else:
		var result := SelectionTools.project(prior,snapshot,input,adjacent,tolerance.value)
		preview = {target=cloth, original=input, from_id=prior.id, to_id=snapshot.id, result=result}
		review.dialog_text = "%s\n%d dropped source vertices. Lost pins %s\nUnanchored island roots %s\n%d uncertain (will be ignored) %s\n%d unmapped Motion values" % [result.status,result.dropped,result.lost.slice(0,12),result.islands.slice(0,12),result.uncertain.size(),result.uncertain.slice(0,12),result.mask_errors]
		review.get_ok_button().disabled = prior.id == snapshot.id or result.uncertain.size() == vertices.size()
	review.popup_centered()

func _accept_projection() -> void:
	if preview.is_empty() or not is_instance_valid(cloth) or cloth != preview.target:
		return
	_check_selection()
	if snapshot.get("id") != preview.to_id or cloth.get_meta(SelectionTools.KEY, {}).get("id") != preview.from_id or preview.original != [cloth.weights,cloth.fixed_indices,cloth.motion_mask]:
		push_warning("Cloth changed during preview. Review again.")
		return
	var result: Dictionary = preview.result
	_apply_attributes(result.weights,result.pins,result.mask)
	preview.clear()
	_check_selection()

func _surface_ids() -> PackedInt32Array:
	var ids := PackedInt32Array()
	if not surface_tree:
		return ids
	var target := cloth.get_node(cloth.target_path) as MeshInstance3D
	var eye := target.to_local(view.project_ray_origin(cursor))
	var hit := surface_tree.intersect_ray(eye, (target.global_basis.inverse() * view.project_ray_normal(cursor)).normalized())
	if hit.is_empty():
		return ids
	var visible := {}
	for i in visible_ids:
		visible[i] = true
	var start: int = hit.face_index * 3
	var pending := triangles.slice(start, start + 3)
	var seen := {}
	var k := 0
	while k < pending.size():
		var i := pending[k]
		k += 1
		if seen.has(i):
			continue
		seen[i] = true
		var distance := (target.global_basis * (vertices[i] - Vector3(hit.position))).length()
		if distance > world_radius.value:
			continue
		if visible.has(i):
			ids.append(i)
			distances[i] = distance / world_radius.value
		pending.append_array(connected[i])
	return ids

func _paint_motion(erase: bool, ids: PackedInt32Array) -> void:
	var mask := cloth.motion_mask
	if mask.is_empty():
		if not erase:
			return
		mask.resize(vertices.size())
		mask.fill(1)
	if mask.size() != vertices.size():
		push_warning("The mesh has changed. Clear or reimport the motion mask first.")
		return
	var value := 0 if erase else 1
	var changed := false
	var spatial := world_radius.visible
	var radius_squared := radius.value * radius.value
	for i in ids:
		if mask[i] != value and (spatial or cursor.distance_squared_to(projected[i]) <= radius_squared):
			mask[i] = value
			changed = true
	if changed:
		cloth.motion_mask = mask

func _dab(erase: bool) -> void:
	if not _project():
		return
	if _changed():
		options.text = "Weights (!)"
		return
	distances.clear()
	var spatial := world_radius.visible
	var pixels := radius.value
	var radius_squared := pixels * pixels
	var ids := _surface_ids() if spatial else visible_ids
	var neighbors := connected if world_radius.visible else adjacent
	if mode.selected == Mode.MOTION:
		_paint_motion(erase, ids)
		return
	var weights := cloth.weights
	if weights.is_empty():
		weights.resize(vertices.size())
		weights.fill(1)
	if weights.size() != vertices.size():
		push_warning("The mesh has changed. Clear the weights before painting.")
		return
	var pins := cloth.fixed_indices
	var prior := weights
	var operation := Mode.IGNORE if erase else mode.selected
	var touched := false
	for i in ids:
		if not spatial and cursor.distance_squared_to(projected[i]) > radius_squared:
			continue
		touched = true
		var mix_weight: float = 1.0 - (distances[i] if spatial else cursor.distance_to(projected[i]) / pixels) if falloff else 1.0
		if operation == Mode.SMOOTH:
			if pins.has(i) or neighbors[i].is_empty():
				continue
			var total := 0.0
			for j in neighbors[i]:
				total += prior[j]
			weights[i] = lerpf(prior[i], total / neighbors[i].size(), mix_weight * strength.value)
		elif operation == Mode.FIXED:
			if not pins.has(i):
				pins.append(i)
			if weights[i] == 0:
				weights[i] = 1
		else:
			if pins.has(i):
				pins.remove_at(pins.find(i))
			weights[i] = lerpf(prior[i], 0.0 if operation == Mode.IGNORE else strength.value, mix_weight)
	if touched:
		cloth.weights = weights
		cloth.fixed_indices = pins

func _finish_stroke() -> void:
	drawing = false
	if mode.selected == Mode.MOTION:
		_commit("motion_mask", original_mask, cloth.motion_mask)
		return
	if original == cloth.weights and original_pins == cloth.fixed_indices:
		return
	var history := get_undo_redo()
	history.create_action("Paint cloth", UndoRedo.MERGE_DISABLE, cloth)
	_bind_selection(history)
	history.add_do_property(cloth,"bake_data",null)
	history.add_undo_property(cloth,"bake_data",cloth.bake_data)
	history.add_do_property(cloth, "weights", cloth.weights)
	history.add_do_property(cloth, "fixed_indices", cloth.fixed_indices)
	history.add_undo_property(cloth, "weights", original)
	history.add_undo_property(cloth, "fixed_indices", original_pins)
	history.commit_action()

func _bone_overlay(camera: Camera3D, pixel: Vector2, overlay: Control = null) -> bool:
	var modifier := selected as ClothRigModifier3D
	if not modifier or not modifier.get_skeleton() or bone_paint.selected == 0:
		return false
	var rig := modifier.get_skeleton()
	var key := "fixed_bones" if bone_paint.selected == 1 else "collision_exclusions"
	var values: PackedStringArray = modifier.get(key)
	var closest := ""
	var best := 100.0
	for bone in modifier.get_simulation_bones():
		var world := rig.to_global(rig.get_bone_global_pose(rig.find_bone(bone)).origin)
		if not camera.is_position_in_frustum(world):
			continue
		var point := camera.unproject_position(world)
		if overlay:
			overlay.draw_circle(point, 5, Color.GOLD if values.has(bone) else Color.CYAN)
		elif point.distance_squared_to(pixel) < best:
			closest = bone
			best = point.distance_squared_to(pixel)
	if closest.is_empty():
		return false
	var next := values.duplicate()
	if next.has(closest):
		next.remove_at(next.find(closest))
	else:
		next.append(closest)
	_commit(key, values, next)
	update_overlays()
	return true

func _forward_3d_gui_input(camera: Camera3D, event: InputEvent) -> int:
	if toolbar.visible and bone_paint.visible and bone_paint.selected and event is InputEventMouse:
		view = camera
		update_overlays()
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT and _bone_overlay(camera,event.position):
			return AFTER_GUI_INPUT_STOP
	if not brush.button_pressed or not is_instance_valid(cloth) or not event is InputEventMouse:
		return AFTER_GUI_INPUT_PASS
	view = camera
	cursor = event.position
	update_overlays()
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			drawing = true
			original = cloth.weights
			original_pins = cloth.fixed_indices
			original_mask = cloth.motion_mask
			_dab(event.ctrl_pressed)
		elif drawing:
			_finish_stroke()
		return AFTER_GUI_INPUT_STOP
	if event is InputEventMouseMotion and drawing:
		_dab(event.ctrl_pressed)
		return AFTER_GUI_INPUT_STOP
	return AFTER_GUI_INPUT_PASS

func _forward_3d_draw_over_viewport(overlay: Control) -> void:
	if toolbar.visible and bone_paint.visible and bone_paint.selected and is_instance_valid(view):
		_bone_overlay(view,Vector2.ZERO,overlay)
		return
	if not toolbar.visible or not brush.button_pressed or not is_instance_valid(cloth) or not is_instance_valid(view):
		return
	if not world_radius.visible:
		overlay.draw_arc(cursor, radius.value, 0, TAU, 48, Color.WHITE, 1.5)
	if not _project():
		return
	var mask := cloth.motion_mask
	distances.clear()
	if world_radius.visible:
		_surface_ids()
	var w := cloth.weights
	var pins := {}
	for pin in cloth.fixed_indices:
		pins[pin] = true
	for i in visible_ids:
		var value := w[i] if i < w.size() else 1.0
		var color := Color.GOLD if pins.has(i) else Color.DIM_GRAY.lerp(Color.CYAN, value)
		if mode.selected == Mode.MOTION:
			color = Color.CYAN if i >= mask.size() or mask[i] else Color.DIM_GRAY
		overlay.draw_circle(projected[i], 4 if distances.has(i) else 3, Color.WHITE if distances.has(i) else color)

func _get_plugin_name() -> String:
	return "Cloth Tools"

static func _ramp(root: float, tip: float) -> Curve:
	var curve := Curve.new()
	curve.add_point(Vector2(0,root),0,0,Curve.TANGENT_LINEAR,Curve.TANGENT_LINEAR)
	curve.add_point(Vector2(1,tip),0,0,Curve.TANGENT_LINEAR,Curve.TANGENT_LINEAR)
	return curve

static func _starting_profile(id: int) -> ClothProfile:
	var profile := ClothProfile.new()
	profile.damping = 0.1
	profile.movement_smoothing = 0.35
	profile.particle_speed_limit = 4
	profile.world_linear_speed_limit = 5
	profile.world_angular_speed_limit = 720
	profile.local_linear_speed_limit = 3
	profile.local_angular_speed_limit = 360
	match id:
		ProfileAction.HAIR:
			profile.resource_name = "Hair"
			profile.gravity = 4
			profile.angle_limit = 60
			profile.angle_limit_stiffness = 0.65
			profile.angle_limit_curve = _ramp(0.2,1.0)
			profile.friction = 0.05
			profile.particle_radius = 0.012
			profile.particle_radius_curve = _ramp(1.0,0.45)
			profile.angle_recovery_stiffness = 0.2
			profile.angle_recovery_curve = _ramp(1.0,0.2)
			profile.particle_speed_limit = 3.5
		ProfileAction.SKIRT:
			profile.resource_name = "Skirt"
			profile.friction = 0.05
			profile.angle_limit = 60
			profile.angle_limit_curve = _ramp(0.2,1.0)
			profile.edge_collision = true
			profile.bending = 0.65
			profile.angle_recovery_curve = _ramp(1.0,0.2)
			profile.restoration_attenuation = 0.7
		ProfileAction.CAPE:
			profile.resource_name = "Cape"
			profile.bending = 0.35
			profile.gravity = 7
			profile.angle_limit = 45
			profile.angle_limit_curve = _ramp(0.1,1.0)
			profile.angle_recovery_stiffness = 0.15
			profile.angle_recovery_curve = _ramp(1.0,0.1)
			profile.friction = 0.1
			profile.wind_depth_falloff = 0.8
			profile.local_linear_speed_limit = 5
		ProfileAction.SPRING:
			profile.resource_name = "Spring"
			profile.gravity = 0
			profile.spring_stiffness = 0.035
			profile.spring_max_offset = 0.06
			profile.spring_contact_limit = 0.04
			profile.spring_contact_limit_curve = _ramp(0.5,1.0)
			profile.damping = 0.3
			profile.world_linear_speed_limit = 1
			profile.local_linear_speed_limit = 1
			profile.world_angular_speed_limit = 360
	return profile

func _profile_action(id: int) -> void:
	if not is_instance_valid(selected):
		return
	var profile := selected.get("profile") as ClothProfile
	match id:
		ProfileAction.HAIR,ProfileAction.SKIRT,ProfileAction.CAPE,ProfileAction.SPRING:
			_commit("profile",profile,_starting_profile(id))
		ProfileAction.NEW:
			_commit("profile", profile, ClothProfile.new())
		ProfileAction.MAKE_UNIQUE:
			if not profile:
				push_warning("Assign a profile first.")
				return
			_commit("profile", profile, profile.duplicate_deep(Resource.DEEP_DUPLICATE_ALL))
		ProfileAction.SAVE:
			recipient = selected
			save_picker.current_file = str(selected.name) + ".tres"
			save_picker.popup_centered_ratio(0.65)

func _save_profile(path: String) -> void:
	if not is_instance_valid(recipient) or recipient != selected or not path.ends_with(".tres"):
		return
	var profile := recipient.get("profile") as ClothProfile
	var snapshot := ClothProfile.new()
	if profile:
		if profile.resource_path == path:
			push_warning("Choose a different file to keep the shared profile unchanged.")
			return
		snapshot = profile.duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as ClothProfile
	# Snapshot the instance without changing the shared resource or its users.
	var overrides: Dictionary = recipient.call("_profile_overrides")
	for key in overrides:
		snapshot.set(key, overrides[key])
	if ResourceSaver.save(snapshot, path) != OK:
		push_error("Cannot save " + path)

func _weight_action(id: int) -> void:
	if not is_instance_valid(cloth):
		return
	var target := cloth.get_node_or_null(cloth.target_path) as MeshInstance3D
	if not target or not target.mesh:
		return
	if not _ensure_mesh(target):
		return
	if _changed() and id in [3,4]:
		_preview()
		return
	match id:
		11:
			_preview()
		12:
			world_radius.visible = not world_radius.visible
			radius.visible = not world_radius.visible
			options.get_popup().set_item_checked(12,world_radius.visible)
		0, 1:
			channel = id
			recipient = cloth
			texture_dialog.popup_centered_ratio(0.65)
		2:
			_import_map(source, null)
		3, 4, 5:
			var values := cloth.weights
			if values.size() != vertices.size():
				values.resize(vertices.size())
				values.fill(1)
			for i in values.size():
				values[i] = 1.0 - values[i] if id == 4 else (1.0 if id == 3 else 0.0)
			var kept := PackedInt32Array()
			for pin in cloth.fixed_indices:
				if pin>=0 and pin<values.size() and values[pin]>0:
					kept.append(pin)
			_apply_attributes(values, kept, cloth.motion_mask if id != 5 and cloth.motion_mask.size()==values.size() else PackedByteArray())
		6, 7, 8, 9, 10:
			var menu := options.get_popup()
			menu.toggle_item_checked(id)
			falloff = menu.is_item_checked(6)
			read_limits = menu.is_item_checked(7)
			gizmos.show_proxy = menu.is_item_checked(8)
			gizmos.show_bounds = menu.is_item_checked(9)
			gizmos.show_frames = menu.is_item_checked(10)
			cloth.update_gizmos()

func _load_map(path: String) -> void:
	if not is_instance_valid(cloth) or recipient != cloth:
		return
	var target := cloth.get_node_or_null(cloth.target_path) as MeshInstance3D
	if not target or not target.mesh or not _ensure_mesh(target):
		return
	var image := Image.load_from_file(path)
	if image and not image.is_empty():
		_import_map(source, image)

func _import_map(mesh: Mesh, image: Image) -> void:
	var values := PackedFloat32Array()
	var pins := PackedInt32Array()
	var limits := PackedByteArray()
	var meshes: Array = paint_meshes if mesh==source else [mesh]
	for part: Mesh in meshes:
		for surface in part.get_surface_count():
			var arrays := part.surface_get_arrays(surface)
			var samples = arrays[Mesh.ARRAY_COLOR if not image else (Mesh.ARRAY_TEX_UV if channel == 0 else Mesh.ARRAY_TEX_UV2)]
			if samples == null or samples.size() != arrays[Mesh.ARRAY_VERTEX].size():
				push_warning("All surfaces need the selected UV or vertex color channel.")
				return
			for sample in samples:
				var color: Color
				if image:
					var uv: Vector2 = sample
					# Godot UV and Image rows both grow downward. Wrap before indexing.
					var pixel := Vector2i((uv - uv.floor()) * Vector2(image.get_size()))
					color = image.get_pixelv(pixel.clamp(Vector2i.ZERO, image.get_size()-Vector2i.ONE))
				else:
					color = sample
				if color.g8 <= 32 and color.r8 > 32:
					pins.append(values.size())
				values.append(float(color.g8 > 32 or color.r8 > 32))
				if read_limits:
					limits.append(int(color.b8 > 32))
	_apply_attributes(values, pins, cloth.motion_mask if not read_limits and not _changed() and cloth.motion_mask.size()==values.size() else limits)

func _apply_attributes(values: PackedFloat32Array, pins: PackedInt32Array, limits: PackedByteArray) -> void:
	var history := get_undo_redo()
	history.create_action("Set cloth weights", UndoRedo.MERGE_DISABLE, cloth)
	_bind_selection(history)
	history.add_do_property(cloth, "bake_data", null)
	history.add_undo_property(cloth, "bake_data", cloth.bake_data)
	for field in [["weights",values],["fixed_indices",pins],["motion_mask",limits]]:
		history.add_do_property(cloth, field[0], field[1])
		history.add_undo_property(cloth, field[0], cloth.get(field[0]))
	history.commit_action()
	cloth.update_gizmos()
	update_overlays()
