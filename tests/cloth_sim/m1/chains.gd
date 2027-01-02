extends Node2D

const DT := 1.0 / 120.0
const MANUAL := Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
const CLOTH := ClothRigModifier3D.BONE_CLOTH
const SPRING := ClothRigModifier3D.BONE_SPRING
const COLORS := [Color("4ad7c5"), Color("ffae72")]

class Rig:
	var skeleton := Skeleton3D.new()
	var driver := ClothRigModifier3D.new()
	var positions := PackedVector3Array()
	var rotations: Array[Quaternion] = []
	var calls := 0
	var ticks := 0

	func setup(parent: Node, mode: int, schedule: int) -> void:
		skeleton.modifier_callback_mode_process = schedule
		parent.add_child(skeleton)
		for i in 4:
			skeleton.add_bone("Link%d" % i)
			if i > 0:
				skeleton.set_bone_parent(i, i - 1)
				skeleton.set_bone_rest(i, Transform3D(Basis.IDENTITY, Vector3.DOWN * 0.2))
		skeleton.reset_bone_poses()
		driver.name = "Cloth"
		driver.mode = mode
		driver.bone_name = &"Link0"
		driver.tip_bone_name = &"Link3"
		driver.damping = 0.1
		skeleton.add_child(driver)
		driver.modification_processed.connect(_processed)
		skeleton.skeleton_updated.connect(_capture)

	func _processed() -> void:
		calls += 1
		ticks += driver.get_last_steps()

	func _capture() -> void:
		positions.clear()
		rotations.clear()
		for i in 4:
			var pose := skeleton.get_bone_global_pose(i)
			positions.append(skeleton.to_global(pose.origin))
			rotations.append(pose.basis.get_rotation_quaternion())

	func drive(x: float, roll: float, dt: float) -> void:
		skeleton.position.x = x
		skeleton.rotation_degrees.z = roll
		skeleton.reset_bone_poses()
		skeleton.advance(dt)


var rigs: Array[Rig] = []
var errors: Array[String] = []
var reference := ""
var running_test := false
var output_dir := ""


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--reference="):
			reference = arg.trim_prefix("--reference=")
		if arg.begins_with("--capture="):
			output_dir = arg.trim_prefix("--capture=")
	running_test = not reference.is_empty()
	for mode in [CLOTH, SPRING]:
		var rig := Rig.new()
		rig.setup(self, mode, MANUAL)
		rigs.append(rig)
	if running_test:
		set_process(false)
		await get_tree().process_frame
		await _replay()
		await _spatial()
		await _regressions()
		await _shared(false)
		await _shared(true)
		await preload("res://m20.gd").new().run(self)
		await _lifecycle()
		await _orientations()
		await _contacts()
		await _automatic(Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_IDLE)
		await _automatic(Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_PHYSICS)
		print("CHAIN_RESULT ", JSON.stringify(errors))
		get_tree().quit(int(not errors.is_empty()))
	else:
		Engine.max_fps = 60
		if not output_dir.is_empty():
			for i in 48:
				await RenderingServer.frame_post_draw
			var image := get_viewport().get_texture().get_image()
			get_tree().quit(image.save_png(output_dir.path_join("preview.png")))


func _require(ok: bool, reason: String) -> void:
	if not ok and not errors.has(reason):
		errors.append(reason)


func _replay() -> void:
	var file := FileAccess.open(reference, FileAccess.READ)
	if not file:
		errors.append("missing reference")
		return
	file.get_csv_line()
	var linear: Array[Rig] = []
	for mode in [CLOTH, SPRING]:
		var rig := Rig.new()
		rig.setup(self, mode, MANUAL)
		rig.driver.prediction = false
		linear.append(rig)
	# Skeleton registration may dispatch a zero-delta update before the first advance.
	await get_tree().process_frame
	for rig in rigs + linear:
		_require(rig.ticks == 0, "unexpected startup integration")
		rig.calls = 0
	for frame in 240:
		var row := file.get_csv_line()
		if row.size() != 10 or row[0].to_int() != frame:
			errors.append("bad reference row %d" % frame)
			return
		for rig in rigs + linear:
			if frame == 0 or frame == 160:
				rig.driver.reset_to_pose()
			rig.drive(row[2].to_float(), row[3].to_float(), row[1].to_float())
		await get_tree().process_frame
		var data := {"frame": frame, "steps": rigs[0].driver.get_last_steps()}
		for i in 2:
			var rig := rigs[i]
			var tip := rig.positions[3]
			var raw := linear[i].positions[3]
			var key := "hair" if i == 0 else "tail"
			data[key] = [tip.x, tip.y, tip.z]
			data[key + "_speed"] = rig.driver.get_max_speed()
			data[key + "_no_prediction"] = [raw.x, raw.y, raw.z]
			_require(tip.is_finite() and rig.driver.get_max_speed() <= 10.001, "unstable trajectory")
			_require(rig.calls == frame + 1 and linear[i].calls == frame + 1, "manual clock duplication")
		var root := rigs[1].positions[0]
		data["spring_root"] = [root.x, root.y, root.z]
		print("CHAIN_FRAME ", JSON.stringify(data))
	for rig in rigs + linear:
		_require(rig.ticks == 180, "expected 180 steps for 240 inputs")
	for rig in linear:
		rig.skeleton.queue_free()


func _lifecycle() -> void:
	var rig := rigs[0]
	var driver := rig.driver
	var old_gravity: float = driver.gravity
	driver.gravity = NAN
	_require(driver.gravity == old_gravity, "ignore invalid gravity")
	driver.stabilization_time = 0
	driver.reset_to_pose()
	driver.blend_weight = 0
	rig.drive(0, 25, DT)
	await get_tree().process_frame
	_require(rig.positions[3].distance_to(rig.skeleton.to_global(Vector3.DOWN * 0.6)) < 0.0002, "blend zero")
	driver.blend_weight = 1
	driver.add_force(Vector3.RIGHT, 70)
	rig.drive(0.08, 25, 1.0 / 30)
	await get_tree().process_frame
	var before := rig.positions[3]
	_require(driver.get_max_speed() > 0.0 and driver.get_max_speed() <= 10.001, "force speed")
	driver.set_frozen(true)
	rig.drive(0.08, 25, DT)
	await get_tree().process_frame
	_require(rig.positions[3].distance_to(before) < 0.0002 and driver.get_last_steps() == 0, "freeze")
	driver.set_frozen(false)
	driver.set_pause_mesh_updates(true)
	rig.drive(0.12, 0, 0.1)
	await get_tree().process_frame
	_require(driver.get_last_steps() == 3 and driver.get_discarded_time() > 0.06, "step cap")
	_require(rig.positions[3].distance_to(Vector3(0.12, -0.6, 0)) < 0.0002, "skip writing")
	driver.set_pause_mesh_updates(false)
	driver.active = false
	rig.drive(0, 0, DT)
	await get_tree().process_frame
	driver.active = true
	rig.drive(0, 0, DT)
	await get_tree().process_frame
	_require(driver.get_max_speed() == 0.0, "stale velocity after enabling")
	before = rig.positions[3]
	driver.teleport(Transform3D(Basis.IDENTITY, Vector3.RIGHT * 12))
	rig.drive(12, 0, 0)
	await get_tree().process_frame
	_require(rig.positions[3].distance_to(before + Vector3.RIGHT * 12) < 0.0002, "teleport history")
	var turn := Transform3D(Basis(Vector3.BACK, PI / 2), Vector3(12, -12, 0))
	driver.teleport(turn)
	rig.drive(12, 90, 0)
	await get_tree().process_frame
	_require(rig.positions[3].distance_to(Vector3(12.6, 0, 0)) < 0.0002, "teleport rotation")
	driver.time_scale = 0
	rig.drive(12, 0, 0.5)
	await get_tree().process_frame
	_require(driver.get_last_steps() == 0, "pause")
	driver.time_scale = 1


func _orientations() -> void:
	# Each run gets the same displacement, only the rotation parameters differ.
	var rotations := []
	var positions := []
	for weight in [0.0, 1.0]:
		var rig := Rig.new()
		rig.setup(self, CLOTH, MANUAL)
		rig.driver.root_rotation_weight = weight
		rig.driver.joint_rotation_blend = weight
		rig.driver.stabilization_time = 0
		rig.drive(0, 0, DT)
		await get_tree().process_frame
		rig.drive(0.12, 0, DT)
		await get_tree().process_frame
		rotations.append(rig.rotations.duplicate())
		positions.append(rig.positions.duplicate())
		rig.skeleton.queue_free()
	for i in 2:
		_require(rotations[0][i].angle_to(rotations[1][i]) > 0.01, "rotation controls %d" % i)
		_require(positions[0][i].distance_to(positions[1][i]) < 0.0002, "rotation changed translation")

	# Chain starting below the skeleton root, with an actual preceding IK solver.
	var rig := Rig.new()
	rig.setup(self, CLOTH, MANUAL)
	rig.driver.bone_name = &"Link2"
	rig.driver.stabilization_time = 0
	var goal := Node3D.new()
	var pole := Node3D.new()
	add_child(goal)
	add_child(pole)
	goal.position = Vector3(0.15, -0.21, 0)
	pole.position = Vector3(-0.4, 0.1, 0)
	var ik := TwoBoneIK3D.new()
	rig.skeleton.add_child(ik)
	rig.skeleton.move_child(ik, 0)
	ik.set_setting_count(1)
	ik.set_root_bone(0, 0)
	ik.set_middle_bone(0, 1)
	ik.set_end_bone(0, 2)
	ik.set_target_node(0, ik.get_path_to(goal))
	ik.set_pole_node(0, ik.get_path_to(pole))
	for i in 6:
		goal.position.x = -goal.position.x
		rig.drive(0.01, 18, DT)
		await get_tree().process_frame
		_require(rig.positions[2].distance_to(goal.position) < 0.0002, "IK order")
		_require(rig.positions[3].is_finite(), "child under IK")
	goal.queue_free()
	pole.queue_free()
	rig.skeleton.queue_free()


func _contacts() -> void:
	var rig := Rig.new()
	rig.setup(self, CLOTH, MANUAL)
	var driver := rig.driver
	driver.stabilization_time = 0
	driver.prediction = false
	for shape in 3:
		var collider := ClothCollider3D.new()
		collider.shape = shape
		collider.position = Vector3(-0.05, -0.6, 0) if shape != 2 else Vector3(0, -0.59, 0)
		collider.end_radius = 0.04
		driver.add_child(collider)
		var peak := 0.0
		var penetrating := 0
		for frame in 24:
			rig.drive(12, 0, 1.0 / 60)
			await get_tree().process_frame
			var tip := rig.positions[3] - rig.skeleton.position
			var gap := tip.y - collider.position.y if shape == 2 else tip.distance_to(collider.position) - collider.radius
			if shape == 1:
				# Independent lower bound from sampled spheres along the tapered axis.
				for j in 101:
					var t := j / 100.0
					var center := collider.position + Vector3.UP * t * collider.segment_length
					gap = minf(gap, tip.distance_to(center) - lerpf(collider.radius, collider.end_radius, t))
			peak = maxf(peak, driver.particle_radius - gap)
			if driver.particle_radius - gap > 0.0002:
				penetrating += 1
		_require(penetrating == 0, "point collision %d" % shape)
		print("CHAIN_CONTACT ", JSON.stringify({"shape": shape, "max_depth": peak, "frames_over_tolerance": penetrating}))
		driver.remove_child(collider)
		collider.free()
	rig.skeleton.queue_free()


func _automatic(schedule: int) -> void:
	var rig := Rig.new()
	rig.setup(self, CLOTH, schedule)
	var player := AnimationPlayer.new()
	player.callback_mode_process = schedule
	rig.skeleton.add_child(player)
	var library := AnimationLibrary.new()
	for keyed in [true, false]:
		var animation := Animation.new()
		animation.length = 0.1
		animation.loop_mode = Animation.LOOP_LINEAR
		if keyed:
			var track := animation.add_track(Animation.TYPE_ROTATION_3D)
			animation.track_set_path(track, NodePath(".:Link0"))
			animation.rotation_track_insert_key(track, 0, Quaternion.IDENTITY)
			animation.rotation_track_insert_key(track, 0.05, Quaternion(Vector3.BACK, 0.4))
		var prop := animation.add_track(Animation.TYPE_VALUE)
		animation.track_set_path(prop, NodePath("Cloth:damping"))
		animation.track_insert_key(prop, 0.0, 0.25 if keyed else 0.35)
		library.add_animation("keyed" if keyed else "unkeyed", animation)
	player.add_animation_library("", library)
	for clip in ["keyed", "unkeyed"]:
		var calls := rig.calls
		var ticks := rig.ticks
		player.play(clip)
		var changed := false
		for i in 20:
			await get_tree().process_frame
			var q := rig.skeleton.get_bone_pose_rotation(0)
			changed = changed or absf(q.z) > 0.01
		_require(rig.calls > calls and absi(rig.ticks - ticks - 15) <= 2, "automatic schedule %d %s" % [schedule, clip])
		_require(is_equal_approx(rig.driver.damping, 0.25 if clip == "keyed" else 0.35), "animation property")
		if clip == "keyed":
			_require(changed, "missing animation track")
		print("CHAIN_AUTO ", JSON.stringify({"schedule": schedule, "clip": clip, "calls": rig.calls - calls, "ticks": rig.ticks - ticks}))
	rig.skeleton.queue_free()


func _process(delta: float) -> void:
	var t := Time.get_ticks_msec() * 0.001 if output_dir.is_empty() else Engine.get_process_frames() / 60.0
	for rig in rigs:
		rig.drive(0.19 * sin(3.1 * t), 23 * sin(4.3 * t), delta)
	queue_redraw()


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var ink := Color("e3eaf5")
	var mute := Color("8499b4")
	draw_string(font, Vector2(42, 48), "M1    /    Chain motion", 0, -1, 24, ink)
	draw_string(font, Vector2(530, 46), "90 Hz     /     3 segments     /     0.60 m", 2, 386, 15, mute)
	for i in 2:
		var center := Vector2(252 + i * 456, 188)
		var rig := rigs[i]
		draw_rect(Rect2(center.x - 210, 82, 420, 412), Color("121f31"))
		draw_string(font, center + Vector2(-182, -65), "BoneCloth    /    Hair" if i == 0 else "BoneSpring    /    Tail", 0, -1, 19, COLORS[i])
		if rig.positions.is_empty():
			continue
		var points := PackedVector2Array()
		for p in rig.positions:
			points.append(center + Vector2(p.x, -p.y) * 420)
		var anchor := center + Vector2(rig.skeleton.position.x, 0) * 420
		var goal := anchor + Vector2.DOWN.rotated(-rig.skeleton.rotation.z) * 252
		draw_dashed_line(anchor, goal, mute, 2, 6)
		draw_circle(anchor, 11, ink, false, 1.5, true)
		for j in 3:
			draw_line(points[j], points[j + 1], COLORS[i], 12 - j * 3, true)
			draw_circle(points[j], 7 - j, ink, true, -1, true)
		draw_circle(points[3], 5, COLORS[i], true, -1, true)
	draw_string(font, Vector2(44, 524), "Dashed line   /   input pose                 Solid line   /   simulated pose", 0, -1, 14, mute)

const STEP := 1.0 / 90.0


func _new_rig() -> Rig:
	var rig := Rig.new()
	rig.setup(self, CLOTH, MANUAL)
	rig.driver.gravity = 0
	rig.driver.prediction = false
	rig.driver.stabilization_time = 0
	return rig


func _sphere(rig: Rig, x: float, enabled: bool) -> ClothCollider3D:
	var c := ClothCollider3D.new()
	c.position = Vector3(x, -0.585, 0)
	c.radius = 0.09
	c.bone_name = &"" if enabled else &"Missing"
	rig.driver.add_child(c)
	return c


func _regressions() -> void:
	var results := {}
	for label in ["control", "freeze", "transport", "add", "remove", "reorder"]:
		var rig := _new_rig()
		var a := _sphere(rig, -1.0, true)
		_sphere(rig, 1.0, true)
		await get_tree().process_frame
		rig.drive(0, 0, STEP)
		await get_tree().process_frame
		rig.driver.add_force(Vector3.RIGHT, 160)
		rig.drive(0, 0, 3 * STEP)
		await get_tree().process_frame
		var expected := rig.positions[3]
		_require(expected.x > 0.05, "missing displacement")
		var x := 0.0
		var roll := 0.0
		match label:
			"freeze", "transport":
				rig.driver.set_frozen(true)
				if label == "transport":
					x = 4.0
					roll = 75.0
				rig.drive(x, roll, 2.0)
				await get_tree().process_frame
				expected = rig.skeleton.to_global(expected)
				_require(rig.positions[3].distance_to(expected) < 0.0002, "frozen transport")
				rig.driver.set_frozen(false)
			"add":
				_sphere(rig, 3.0, true)
			"remove":
				a.free()
			"reorder":
				rig.driver.move_child(a, 1)
		rig.drive(x, roll, 0)
		await get_tree().process_frame
		results[label] = rig.positions[3].distance_to(expected)
		_require(results[label] < 0.0002 and rig.driver.get_last_steps() == 0, "continuity " + label)
		rig.skeleton.queue_free()

	var swap := _new_rig()
	var left := _sphere(swap, -0.6, true)
	var right := _sphere(swap, 0.6, false)
	await get_tree().process_frame
	swap.drive(0, 0, STEP)
	await get_tree().process_frame
	left.bone_name = &"Missing"
	right.bone_name = &""
	swap.drive(0, 0, 2 * STEP)
	await get_tree().process_frame
	results.swap = swap.positions[3].distance_to(Vector3.DOWN * 0.6)
	_require(results.swap < 0.0002 and swap.driver.get_max_speed() < 0.001, "collider identity")
	right.enabled = false
	swap.drive(0, 0, 0)
	await get_tree().process_frame
	right.position.x = -0.6
	right.enabled = true
	swap.drive(0, 0, 2 * STEP)
	await get_tree().process_frame
	_require(swap.positions[3].distance_to(Vector3.DOWN * 0.6) < 0.0002, "zero-step re-entry")
	swap.skeleton.queue_free()

	for inertia in [0.0, 1.0]:
		var rig := _new_rig()
		rig.driver.world_inertia = inertia
		await get_tree().process_frame
		rig.drive(0, 0, STEP)
		await get_tree().process_frame
		rig.skeleton.rotation_degrees.x = 70
		rig.drive(0, 0, STEP)
		await get_tree().process_frame
		var gap := rig.positions[3].distance_to(rig.skeleton.to_global(Vector3.DOWN * 0.6))
		results["turn_%d" % int(inertia)] = gap
		_require(gap < 0.0002 if inertia == 0 else gap > 0.3, "world rotation inertia")
		rig.skeleton.queue_free()

	var arc := _new_rig()
	arc.driver.angle_limit = 30
	arc.driver.angle_recovery_stiffness = 0
	await get_tree().process_frame
	for j in 3:
		arc.skeleton.set_bone_pose_rotation(j, Quaternion(Vector3.BACK, deg_to_rad(20.0)))
	arc.driver.reset_to_pose()
	arc.skeleton.advance(STEP)
	await get_tree().process_frame
	var tip := arc.positions[3]
	arc.drive(0, 0, STEP)
	await get_tree().process_frame
	results.arc = tip.distance_to(arc.positions[3])
	_require(results.arc < 0.0002, "parent relative angle limit")
	arc.skeleton.queue_free()
	print("CHAIN_REGRESSION ", JSON.stringify(results))


func _spatial() -> void:
	var file := FileAccess.open(reference.get_base_dir().path_join("spatial.csv"), FileAccess.READ)
	if file == null:
		errors.append("missing spatial.csv")
		return
	file.get_csv_line()
	var collider := ClothCollider3D.new()
	collider.position = Vector3(0.087, -0.59, 0)
	collider.radius = 0.075
	add_child(collider)
	var pair: Array[Rig] = []
	for i in 2:
		var rig := Rig.new()
		rig.setup(self, CLOTH, MANUAL)
		rig.driver.world_inertia = 0.65
		rig.driver.angle_limit = 30
		rig.driver.friction = 0.25
		rig.driver.world_angular_speed_limit = 720
		if i == 0:
			rig.driver.collider_paths = [rig.driver.get_path_to(collider)]
		pair.append(rig)
	await get_tree().process_frame
	for frame in 240:
		var row := file.get_csv_line()
		if row.size() != 15 or row[0].to_int() != frame:
			errors.append("invalid spatial row")
			return
		# Change handedness with a Z reflection, including the axial part of the quaternion.
		var q := Quaternion(-row[5].to_float(), -row[6].to_float(), row[7].to_float(), row[8].to_float()).normalized()
		var p := Vector3(row[2].to_float(), row[3].to_float(), -row[4].to_float())
		for rig in pair:
			if frame == 0:
				rig.driver.reset_to_pose()
			rig.skeleton.transform = Transform3D(Basis(q), p)
			rig.skeleton.reset_bone_poses()
			rig.skeleton.advance(row[1].to_float())
		await get_tree().process_frame
		var data := {"frame": frame, "steps": pair[0].driver.get_last_steps()}
		for i in 2:
			var v := pair[i].positions[3]
			data["tip" if i == 0 else "free"] = [v.x, v.y, -v.z]
			_require(v.is_finite() and pair[i].driver.get_collider_count() == 1 - i, "spatial sampling")
		print("CHAIN_SPATIAL ", JSON.stringify(data))
	for rig in pair:
		_require(rig.ticks == 180, "spatial substeps")
		rig.skeleton.queue_free()
	collider.queue_free()


func _shared(rebound: bool) -> void:
	var rig := _new_rig()
	var sk := rig.skeleton
	var a := rig.driver
	for i in 4:
		sk.add_bone("Other%d" % i)
		if i > 0:
			sk.set_bone_parent(i + 4, i + 3)
		sk.set_bone_rest(i + 4, Transform3D(Basis.IDENTITY, Vector3.RIGHT * 0.4 if i == 0 else Vector3.DOWN * 0.2))
	sk.reset_bone_poses()
	var b := ClothRigModifier3D.new()
	b.mode = CLOTH
	b.bone_name = &"Other0"
	b.tip_bone_name = &"Other3"
	b.prediction = false
	b.stabilization_time = 0
	sk.add_child(b)
	var second := PackedVector3Array()
	sk.skeleton_updated.connect(func(): second.append(sk.get_bone_global_pose(7).origin))
	var shared := ClothCollider3D.new()
	shared.shape = 2
	shared.position.y = -0.56
	add_child(shared)
	a.collider_paths = [a.get_path_to(shared), a.get_path_to(shared)]
	b.collider_paths = [b.get_path_to(shared)]
	var profile := ClothProfile.new()
	profile.gravity = 0
	profile.damping = 0.25
	# Isolate the radius edit from the initial 5 cm depenetration impulse.
	if not rebound:
		profile.particle_speed_limit = 0
	var curve := Curve.new()
	curve.add_point(Vector2(0, 1))
	curve.add_point(Vector2(1, 0.5))
	profile.particle_radius_curve = curve
	a.profile = profile
	a.clear_profile_overrides()
	b.profile = profile
	a.damping = 0.75
	profile.damping = 0.4
	_require(is_equal_approx(a.damping, 0.75) and is_equal_approx(b.damping, 0.4), "shared scalar")
	_require(is_equal_approx(profile.damping, 0.4), "profile mutation")
	var saved := PackedScene.new()
	var node := ClothRigModifier3D.new()
	node.profile = profile
	node.gravity = 5 # Native default must still override zero in the profile.
	node.friction = 0.2
	_require(saved.pack(node) == OK, "packing profile")
	var copy := saved.instantiate() as ClothRigModifier3D
	profile.damping = 0.55
	_require(is_equal_approx(copy.damping, 0.55) and copy.gravity == 5 and is_equal_approx(copy.friction, 0.2), "profile round trip")
	copy.free()
	node.free()
	await get_tree().process_frame
	rig.drive(0, 0, STEP)
	await get_tree().process_frame
	_require(a.get_collider_count() == 1 and b.get_collider_count() == 1, "collider deduplication")
	var first_y := rig.positions[3].y
	_require(absf(first_y + 0.55) < 0.0002 and absf(second[-1].y - first_y) < 0.0002, "shared collision")
	profile.particle_speed_limit = 10
	curve.set_point_value(1, 1.0)
	rig.drive(0, 0, STEP)
	await get_tree().process_frame
	var next_y := rig.positions[3].y
	if rebound:
		# The less damped chain should leave the surface faster.
		_require(next_y > -0.54 and second[-1].y > next_y and second[-1].y < -0.50, "zero-friction rebound")
		print("CHAIN_REBOUND ", JSON.stringify({"tip_y": next_y, "other_y": second[-1].y}))
		shared.free()
		sk.queue_free()
		return
	_require(absf(next_y + 0.54) < 0.0002 and absf(second[-1].y - next_y) < 0.0002, "curve update")
	shared.enabled = false
	a.add_force(Vector3.RIGHT, 100)
	rig.drive(0, 0, STEP)
	await get_tree().process_frame
	_require(a.get_collider_count() == 0 and b.get_collider_count() == 0, "collider disable")
	_require(rig.positions[3].x > 0.005 and absf(second[-1].x - 0.4) < 0.0002, "shared state isolation")
	shared.free()
	rig.drive(0, 0, 0)
	await get_tree().process_frame
	_require(a.get_collider_count() == 0 and b.get_collider_count() == 0, "freed collider")
	# Group both paths under one clock and one contact sample.
	b.free()
	a.additional_chains = PackedStringArray(["Other0", "Other3"])
	rig.drive(0, 0, STEP)
	await get_tree().process_frame
	a.add_force(Vector3.RIGHT, 100)
	rig.drive(0, 0, STEP)
	await get_tree().process_frame
	var grouped_gap := (rig.positions[3] + Vector3.RIGHT * 0.4).distance_to(second[-1])
	_require(rig.positions[3].x > 0.005 and grouped_gap < 0.0002 and a.get_last_steps() == 1, "grouped paths")
	a.additional_chains = PackedStringArray(["Link0", "Link2"])
	rig.drive(0, 0, STEP)
	await get_tree().process_frame
	_require(rig.positions[3].distance_to(Vector3.DOWN * 0.6) < 0.0002, "duplicate root accepted")
	sk.queue_free()

	var passenger := _new_rig()
	var platform := Node3D.new()
	add_child(platform)
	passenger.driver.anchor_path = passenger.driver.get_path_to(platform)
	await get_tree().process_frame
	passenger.drive(0, 0, STEP)
	await get_tree().process_frame
	platform.position.x = 3
	platform.rotation_degrees.z = 90
	passenger.drive(3, 90, STEP)
	await get_tree().process_frame
	var gap := passenger.positions[3].distance_to(platform.to_global(Vector3.DOWN * 0.6))
	_require(gap < 0.0002, "anchor transport")
	platform.free()
	passenger.skeleton.queue_free()
	print("CHAIN_SHARED ", JSON.stringify({"tip_y": first_y, "changed_y": next_y, "anchor_gap": gap, "grouped_gap": grouped_gap}))
