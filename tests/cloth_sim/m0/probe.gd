extends Node3D

# One input per advance(). No solver or per-frame resource import is involved.
const EPS := 0.0002
const LOCAL_PIN := Vector3(0.19, 0.0, 0.0)
const FRAMES := 12
const REST := Vector3(0, -0.5, 0)
const UV := [Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, Vector2.DOWN]

@onready var rig: Skeleton3D = $Skeleton
@onready var target: Node3D = $Target
@onready var patch: MeshInstance3D = $Patch
@onready var camera: Camera3D = $Camera

class TimingProbe extends SkeletonModifier3D:
	var bone_name: StringName
	var rotation_offset := Quaternion.IDENTITY

	func _process_modification_with_delta(_delta: float) -> void:
		var rig := get_skeleton()
		var index := rig.find_bone(bone_name)
		if index >= 0:
			rig.set_bone_pose_rotation(index, (rig.get_bone_pose_rotation(index) * rotation_offset).normalized())

var modifier := TimingProbe.new()
var output := ClothDynamicMesh.new()
var ball := MeshInstance3D.new()
var marker := MeshInstance3D.new()
var overlay := Control.new()
var joints := PackedVector2Array()
var input_pose: Transform3D
var written: Transform3D
var published: Transform3D
var restored: Transform3D
var previous_pin: Vector3
var geometry: Array
var sample := -1
var delayed := false
var stages: Array[String] = []
var failures: Array[String] = []
var mismatches: Array[int] = []
var capture_dir := ""


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	delayed = "--delay" in args
	if "--transformed" in args:
		rig.position = Vector3(0.25, -0.1, 0)
		rig.rotation_degrees.z = 12
		patch.position = Vector3(-0.2, 0.18, 0)
		patch.rotation_degrees.z = -8
	for arg in args:
		if arg.begins_with("--capture="):
			capture_dir = arg.trim_prefix("--capture=")
	_setup_rig()
	_setup_patch()
	add_child(overlay)
	overlay.draw.connect(_draw_overlay)
	await RenderingServer.frame_post_draw
	if "--check" in args:
		await _check()
	else:
		# Interactive preview. The amber sphere should stay inside the white ring.
		Engine.max_fps = 60
		var i := 0
		while is_inside_tree():
			_drive(floori(i / 30.0))
			i += 1
			await RenderingServer.frame_post_draw


func _setup_rig() -> void:
	for i in 3:
		rig.add_bone(["Root", "Elbow", "Tip"][i])
		if i > 0:
			rig.set_bone_parent(i, i - 1)
		var offset := Vector3(0, 1.1 if i == 0 else -0.8, 0)
		rig.set_bone_rest(i, Transform3D(Basis.IDENTITY, offset))
	rig.reset_bone_poses()

	var ik := TwoBoneIK3D.new()
	rig.add_child(ik)
	ik.set_setting_count(1)
	ik.set_root_bone(0, 0)
	ik.set_middle_bone(0, 1)
	ik.set_end_bone(0, 2)
	ik.set_target_node(0, ik.get_path_to(target))
	ik.set_pole_node(0, ik.get_path_to($Pole))
	ik.modification_processed.connect(_on_ik)

	modifier.bone_name = &"Tip"
	rig.add_child(modifier)
	modifier.modification_processed.connect(_on_cloth)

	var attachment := BoneAttachment3D.new()
	attachment.bone_name = &"Tip"
	rig.add_child(attachment)
	attachment.add_child(ball)
	ball.position = LOCAL_PIN
	var sphere := SphereMesh.new()
	sphere.radius = 0.064
	sphere.height = sphere.radius * 2
	ball.mesh = sphere
	ball.material_override = _solid(Color("ffc04a"))
	var ring := TorusMesh.new()
	ring.inner_radius = 0.082
	ring.outer_radius = 0.099
	marker.mesh = ring
	marker.rotation.x = PI / 2
	marker.material_override = _solid(Color.WHITE)
	add_child(marker)
	rig.skeleton_updated.connect(_on_published)


func _solid(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = color
	return material


func _arrays(pin: Vector3, direction: float) -> Array:
	var basis := Basis.from_euler(Vector3(0.12, 0.46 * direction, 0.12 * direction))
	var positions := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	for uv: Vector2 in UV:
		positions.append(pin + basis * Vector3(uv.x * 1.24, -uv.y * 1.38, 0))
		normals.append(basis.z)
		tangents.append_array([basis.x.x, basis.x.y, basis.x.z, -1.0])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = positions
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array(UV)
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	return arrays


func _setup_patch() -> void:
	# The original AABB is wholly outside the view. Only the submitted AABB is visible.
	output.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _arrays(Vector3(-12, 0, 0), 0),
			[], {}, Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE)
	patch.mesh = output
	var image := Image.create(64, 64, false, Image.FORMAT_RGB8)
	for y in 64:
		for x in 64:
			var n := Vector3(0.44 * sin(TAU * x / 16), 0.32 * cos(TAU * y / 32), 1).normalized()
			image.set_pixel(x, y, Color(n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5))
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("29c4d0")
	material.cull_mode = BaseMaterial3D.CULL_BACK
	material.normal_enabled = true
	material.normal_texture = ImageTexture.create_from_image(image)
	material.uv1_scale = Vector3(3, 3, 1)
	patch.material_override = material


func _drive(index: int) -> void:
	stages.clear()
	sample = index
	var sign_x := 1.0 if index % 2 == 0 else -1.0
	target.position = Vector3(0.86 * sign_x, 0.46, 0.0)
	modifier.rotation_offset = Quaternion(Vector3.BACK, sign_x * 0.59)
	rig.advance(1.0 / 60.0)


func _on_ik() -> void:
	stages.append("ik")
	input_pose = rig.get_bone_global_pose(2)


func _on_cloth() -> void:
	stages.append("write")
	written = rig.get_bone_global_pose(2)
	var pin := patch.to_local(rig.to_global(written * LOCAL_PIN))
	var sampled := previous_pin if delayed and sample > 0 else pin
	previous_pin = pin
	geometry = _arrays(sampled, signf(target.position.x))
	var result := output.update_vertices(geometry[Mesh.ARRAY_VERTEX], geometry[Mesh.ARRAY_NORMAL],
			geometry[Mesh.ARRAY_TANGENT])
	_require(result == OK, "vertex upload %s" % result)
	marker.global_position = patch.to_global(sampled) + Vector3(0, 0, 0.04)


func _on_published() -> void:
	if sample < 0:
		return
	stages.append("skeleton_updated")
	published = rig.get_bone_global_pose(2)
	joints.clear()
	for i in 3:
		joints.append(camera.unproject_position(rig.to_global(rig.get_bone_global_pose(i).origin)))
	overlay.queue_redraw()
	_read_restored.call_deferred()


func _draw_overlay() -> void:
	if joints.size() != 3:
		return
	var font := ThemeDB.fallback_font
	var ink := Color("ced9eb")
	var muted := Color("8c9db6")
	var gold := Color("ffc04a")
	for i in 2:
		overlay.draw_line(joints[i], joints[i + 1], muted, 3.0, true)
	for point in joints:
		overlay.draw_circle(point, 5.0, ink, true, -1, true)
	var tip := camera.unproject_position(rig.to_global(published * LOCAL_PIN))
	overlay.draw_line(joints[2], joints[2].lerp(tip, 0.5), gold, 2.0, true)
	overlay.draw_string(font, Vector2(24, 34), "M0   /   CLOTH", 0, -1, 17, ink)
	overlay.draw_string(font, Vector2(24, 57), "Two-bone IK   +   local rotation", 0, -1, 14, muted)
	var mode := "One-frame delay" if delayed else "Live sample"
	overlay.draw_string(font, Vector2(568, 34), "%s    /    %03d" % [mode, sample], 2, 208, 15, ink)
	overlay.draw_circle(Vector2(30, 422), 5.0, gold, true, -1, true)
	overlay.draw_string(font, Vector2(45, 427), "Bone anchor", 0, -1, 14, ink)
	overlay.draw_circle(Vector2(160, 422), 6.0, Color.WHITE, false, 2.0, true)
	overlay.draw_string(font, Vector2(175, 427), "Cloth pin", 0, -1, 14, ink)
	var error := ball.global_position.distance_to(patch.to_global(geometry[Mesh.ARRAY_VERTEX][0]))
	overlay.draw_string(font, Vector2(520, 427), "Pin error    %.5f m" % error, 2, 256, 15,
			gold if error > EPS else ink)


func _read_restored() -> void:
	stages.append("deferred")
	restored = rig.get_bone_global_pose(2)


func _require(condition: bool, message: String) -> void:
	if not condition:
		failures.append("frame %d: %s" % [sample, message])


func _pose(p: Transform3D) -> Array:
	var q := p.basis.get_rotation_quaternion()
	return [p.origin.x, p.origin.y, p.origin.z, q.x, q.y, q.z, q.w]


func _check() -> void:
	_require(output.update_vertices([], [], []) == ERR_INVALID_PARAMETER, "invalid lengths accepted")
	var distant := _arrays(Vector3(0, 0, 100000), 0)
	distant[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(0, 0, 100000), Vector3(1, 0, 100000), Vector3(1, -1, 100000), Vector3(0, -1, 100000)])
	_require(output.update_vertices(distant[Mesh.ARRAY_VERTEX], distant[Mesh.ARRAY_NORMAL],
			distant[Mesh.ARRAY_TANGENT]) == OK, "large local position upload")
	_require(output.custom_aabb.position.z < 100000 and output.custom_aabb.end.z > 100000,
			"flat distant patch has collapsed bounds")
	for i in FRAMES:
		_drive(i)
		await RenderingServer.frame_post_draw
		_require(stages == ["ik", "write", "skeleton_updated", "deferred"], str(stages))
		if geometry.is_empty():
			break
		_require(rig.to_global(input_pose.origin).distance_to(target.global_position) < EPS, "IK missed target")
		var expected := input_pose * Transform3D(Basis(modifier.rotation_offset), Vector3.ZERO)
		_require(written.is_equal_approx(expected), "unexpected local rotation")
		_require(published.is_equal_approx(written), "published pose differs")
		_require(restored.is_equal_approx(Transform3D(Basis.IDENTITY, REST)), "pose not restored")
		_require(ball.global_position.distance_to(rig.to_global(published * LOCAL_PIN)) < EPS, "attachment mismatch")
		var actual := output.surface_get_arrays(0)
		var pin := patch.to_global(actual[Mesh.ARRAY_VERTEX][0])
		var error := pin.distance_to(ball.global_position)
		if error > EPS:
			mismatches.append(i)
		for j in 4:
			_require(actual[Mesh.ARRAY_VERTEX][j].distance_to(geometry[Mesh.ARRAY_VERTEX][j]) < EPS, "position")
			_require(actual[Mesh.ARRAY_NORMAL][j].distance_to(geometry[Mesh.ARRAY_NORMAL][j]) < EPS, "normal")
			_require(output.custom_aabb.has_point(actual[Mesh.ARRAY_VERTEX][j]), "bounds")
		for j in 16:
			_require(absf(actual[Mesh.ARRAY_TANGENT][j] - geometry[Mesh.ARRAY_TANGENT][j]) < EPS, "tangent")
		var anchor := ball.global_position
		print("CLOTH_FRAME ", JSON.stringify({
			"frame": i, "input": _pose(input_pose), "write": _pose(written),
			"skeleton_updated": _pose(published), "deferred": _pose(restored),
			"anchor": [anchor.x, anchor.y, anchor.z],
			"pin": [pin.x, pin.y, pin.z], "pin_error": error, "stages": stages,
		}))
		if i < 2:
			await _compare_image(i)

	print("CLOTH_RESULT ", JSON.stringify({"failures": failures, "misaligned_frames": mismatches}))
	get_tree().quit(1 if not failures.is_empty() else (2 if not mismatches.is_empty() else 0))


func _compare_image(index: int) -> void:
	var image := get_viewport().get_texture().get_image()
	if not capture_dir.is_empty():
		_require(image.save_png(capture_dir.path_join("frame_%02d.png" % index)) == OK, "save image")
	# Compare the native region upload against a new, conventionally packed ArrayMesh.
	var reference := ArrayMesh.new()
	reference.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, geometry)
	patch.mesh = reference
	await RenderingServer.frame_post_draw
	var control := get_viewport().get_texture().get_image()
	# Reject a vacuous match if both images ignore the normal map or draw both sides.
	var material := patch.material_override as StandardMaterial3D
	material.normal_enabled = false
	await RenderingServer.frame_post_draw
	var flat := get_viewport().get_texture().get_image()
	material.normal_enabled = true
	material.cull_mode = BaseMaterial3D.CULL_FRONT
	await RenderingServer.frame_post_draw
	var back := get_viewport().get_texture().get_image()
	material.cull_mode = BaseMaterial3D.CULL_BACK
	patch.mesh = output
	var visible := 0
	var different := 0
	var perturbed := 0
	var back_visible := 0
	for y in range(0, image.get_height(), 3):
		for x in range(0, image.get_width(), 3):
			var c := image.get_pixel(x, y)
			var ref := control.get_pixel(x, y)
			if c.g > 0.15 and c.g > c.r * 2.0:
				visible += 1
				if absf(flat.get_pixel(x, y).g - ref.g) > 0.025:
					perturbed += 1
			var reversed := back.get_pixel(x, y)
			if reversed.g > 0.15 and reversed.g > reversed.r * 2.0:
				back_visible += 1
			if absf(c.g - ref.g) > 0.025 or absf(c.b - ref.b) > 0.025:
				different += 1
	_require(visible > 1000, "single-sided patch missing (%d samples)" % visible)
	_require(different < 30, "render differs from reference (%d samples)" % different)
	_require(perturbed > 100, "normal map has no visible effect")
	_require(back_visible == 0, "back face visible")
	print("CLOTH_IMAGE ", JSON.stringify({
		"frame": index, "visible": visible, "different": different,
		"normal_map_changed": perturbed, "back_visible": back_visible,
	}))
