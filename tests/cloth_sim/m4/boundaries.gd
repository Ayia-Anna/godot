extends "res://crowd.gd"

# Use process_frame also in headless mode, where frame_pre_draw never fires.
func _ready() -> void:
	var camera := Camera3D.new()
	camera.position.z = 3
	add_child(camera)
	ClothMesh3D.set_profiling_enabled(true)
	await get_tree().process_frame
	for mode in [ClothMesh3D.SOLVE_BATCH, ClothMesh3D.SOLVE_AUTO]:
		var group := start_group(1, "cape", mode)
		var reference := start_group(1, "cape", ClothMesh3D.SOLVE_SERIAL)
		var c: ClothMesh3D = group[0].cloth
		var serial: ClothMesh3D = reference[0].cloth
		await get_tree().process_frame
		await get_tree().process_frame
		# A delivered frame can straddle fractional physics ticks. Verify
		# one input per frame and exactly the same integration as serial.
		var initial: int = c.get_simulation_stats().accepted
		for tick in 10:
			await get_tree().process_frame
			var stats := c.get_simulation_stats()
			check(stats.accepted == initial + tick + 1 and stats.queued == 0 and stats.solved == stats.accepted, "automatic step %d" % mode)
			check(stats.steps == serial.get_simulation_stats().steps and c.get_positions() == serial.get_positions(), "automatic readback %d" % mode)
		ClothMesh3D.flush_pending_mesh_cloths()
		destroy(group)
		destroy(reference)
	var manual := garment(300, ClothMesh3D.SOLVE_BATCH)
	check(manual.cloth.advance(DT) == OK and manual.cloth.get_simulation_stats().queued == 1, "explicit batch")
	ClothMesh3D.flush_pending_mesh_cloths()
	check(manual.cloth.get_simulation_stats().queued == 0 and manual.cloth.get_last_steps() == 1, "explicit flush")
	manual.rig.free()
	await check_freeze(camera)
	check_split()
	check_held_group()
	check_shared_resources()
	check_variant_lifetime()
	check_audit()
	check_packed_targets()
	ClothMesh3D.set_profiling_enabled(false)
	print("M54_RESULT ", JSON.stringify(failures))
	print("M55_RESULT ", JSON.stringify(failures))
	print("M551_RESULT ", JSON.stringify(failures))
	get_tree().quit(int(not failures.is_empty()))

func check_freeze(camera: Camera3D) -> void:
	var group := start_group(1, "cape", ClothMesh3D.SOLVE_AUTO)
	var actor: Dictionary = group[0]
	var c: ClothMesh3D = actor.cloth
	for i in 15:
		await get_tree().process_frame
	c.frozen = true
	await get_tree().process_frame
	var steps: int = c.get_simulation_stats().steps
	var before := c.get_positions()
	ClothMesh3D.take_performance_stats()
	for i in 10:
		await get_tree().process_frame
	var idle := ClothMesh3D.take_performance_stats()
	check(idle.uploads == 0 and c.get_simulation_stats().steps == steps, "unchanged frozen target")
	pose(actor, 7)
	await get_tree().process_frame
	check(c.get_positions() != before and c.get_simulation_stats().steps == steps, "frozen follows skin")
	check(ClothMesh3D.take_performance_stats().uploads == 1, "changed frozen upload")
	c.camera_culling = 2
	actor.rig.position.x = 50
	pose(actor, 8)
	await get_tree().process_frame
	check(c.get_visibility_state() == 2 and ClothMesh3D.take_performance_stats().uploads == 0, "frozen camera keep")
	actor.rig.position.x = 0
	await get_tree().process_frame
	check(ClothMesh3D.take_performance_stats().uploads == 1, "frozen back on screen")
	c.cull_distance = 1
	c.distance_reference = c.get_path_to(camera)
	for i in 10:
		pose(actor, i)
		await get_tree().process_frame
	var distant := ClothMesh3D.take_performance_stats()
	print("M54_FROZEN ", idle.uploads, " ", distant.uploads)
	check(c.get_visibility_state() == 3 and distant.uploads == 0 and actor.target.mesh == pattern(300).mesh, "distance overrides freeze")
	c.cull_distance = 0
	await get_tree().process_frame
	check(c.get_visibility_state() == 2 and c.get_simulation_stats().steps == steps, "frozen return")
	c.frozen = false
	await get_tree().process_frame
	check(c.get_last_steps() == 0, "rebase on thaw")
	await get_tree().process_frame
	check(c.get_last_steps() == 1, "resume after thaw")
	destroy(group)

func check_split() -> void:
	var a := garment(300, ClothMesh3D.SOLVE_AUTO)
	var b := garment(300, ClothMesh3D.SOLVE_SERIAL)
	a.cloth.self_collision = true
	b.cloth.self_collision = true
	for threshold in [4096, 300]:
		a.cloth.auto_split_threshold = threshold
		check(a.cloth.advance(DT) == OK and b.cloth.advance(DT) == OK, "self collision")
		var stats: Dictionary = a.cloth.get_simulation_stats()
		var prediction: int = stats.get("prediction_ranges", -1)
		print("M54_SPLIT ", threshold, " ", prediction, " ", stats.parallel_ranges)
		check(prediction == (0 if threshold == 4096 else 2) and stats.parallel_ranges > prediction, "separate prediction and contact dispatch")
		check(a.cloth.get_positions() == b.cloth.get_positions() and a.cloth.get_particle_velocities() == b.cloth.get_particle_velocities(), "split state")
	a.rig.free()
	b.rig.free()
	# Lowering the prediction threshold alone must not enable contact workers.
	var small := garment(299, ClothMesh3D.SOLVE_AUTO)
	small.cloth.self_collision = true
	small.cloth.auto_split_threshold = 299
	check(small.cloth.advance(DT) == OK, "custom prediction")
	var only: Dictionary = small.cloth.get_simulation_stats()
	check(only.prediction_ranges == 2 and only.parallel_ranges == 2, "prediction only")
	small.rig.free()

func check_held_group() -> void:
	var actor := fixture("skirt", ClothMesh3D.SOLVE_AUTO)
	var outer: ClothMesh3D = actor.cloth
	var inner: ClothMesh3D = actor.lining
	for i in 16:
		drive(actor, i)
	var grids := outer.get_simulation_stats()
	check(grids.grid_cell_m > 0 and grids.source_grid_cell_m > 0 and grids.grid_cell_m != grids.source_grid_cell_m, "different grid sizes")
	outer.frozen = true
	inner.frozen = true
	drive(actor, 16)
	var held := [outer.get_positions(), inner.get_positions()]
	var steps := [outer.get_simulation_stats().steps, inner.get_simulation_stats().steps]
	ClothMesh3D.take_performance_stats()
	for i in 10:
		drive(actor, 16)
	var idle := ClothMesh3D.take_performance_stats()
	check(idle.uploads == 0 and idle.dispatches == 0, "static frozen pair")
	drive(actor, 19)
	check(ClothMesh3D.take_performance_stats().uploads == 2, "frozen pair pose update")
	check(held[0] != outer.get_positions() and held[1] == inner.get_positions(), "held geometry follows bind weights")
	check(steps == [outer.get_simulation_stats().steps,inner.get_simulation_stats().steps], "frozen pair did not step")
	outer.frozen = false
	drive(actor, 20)
	drive(actor, 21)
	check(outer.get_simulation_stats().candidates > 0 and inner.get_simulation_stats().steps == steps[1], "frozen peer still participates")
	print("M55_HELD ", idle.uploads, " ", grids.source_grid_cell_m, " ", grids.grid_cell_m)
	actor.rig.free()

func check_shared_resources() -> void:
	var a := garment(300, 0)
	var b := garment(300, 0)
	var shared: Dictionary = b.cloth.get_simulation_stats()
	check(shared.shared_source_hit and shared.shared_proxy_hit and not b.cloth.is_cache_hit(), "shared runtime proxy")
	check(a.target.mesh != b.target.mesh, "private output")
	var requested := garment(300, 0, false, false)
	check(requested.cloth.request_build() == OK and not requested.cloth.is_building(), "reuse live runtime request")
	check(requested.cloth.advance(0) == OK and requested.cloth.get_simulation_stats().shared_proxy_hit, "attach reused request")
	requested.rig.free()
	var original: PackedVector3Array = a.cloth.get_positions()
	var retained: PackedVector3Array = b.cloth.get_positions()
	pose(b, 9)
	b.cloth.advance(DT)
	check(original == a.cloth.get_positions() and original != b.cloth.get_positions(), "private pose")
	check(retained == original, "published readback stays immutable")
	for kind in ["pins","scale","reduction","weights","rig","skin","weld"]:
		var other := garment(300, 0, false, false)
		var c: ClothMesh3D = other.cloth
		match kind:
			"pins": c.fixed_indices = PackedInt32Array([0,1,2])
			"scale": other.rig.scale = Vector3.ONE * 1.2
			"reduction": c.reduction_distance = 0.04
			"weights":
				var w := PackedFloat32Array()
				w.resize(300)
				w.fill(0.9)
				c.weights = w
			"rig": other.rig.set_bone_name(0, "Different")
			"skin":
				other.target.skin = other.target.skin.duplicate()
				other.target.skin.set_bind_pose(0, Transform3D(Basis.IDENTITY, Vector3(0.01,0,0)))
			"weld": c.weld_distance = 0.0001
		check(c.advance(0) == OK and not c.get_simulation_stats().shared_proxy_hit, "cache separation " + kind)
		other.rig.free()
	check(a.cloth.bake() == OK, "bake to share")
	var bake: ClothBakeData = a.cloth.bake_data
	var clients := []
	for i in 2:
		var actor := garment(300, 0, false, false)
		actor.cloth.bake_data = bake
		check(actor.cloth.advance(0) == OK and actor.cloth.is_cache_hit(), "validated bake")
		check(actor.cloth.get_simulation_stats().shared_proxy_hit == (i == 1), "shared verified bake")
		clients.append(actor)
	var pending := garment(300, 0, false, false)
	check(pending.cloth.request_build() == OK and not pending.cloth.is_building(), "reuse pending proxy")
	pending.cloth.reset_to_pose()
	check(pending.cloth.get_discarded_builds() == 1, "count superseded shared request once")
	pending.cloth.bake_data = bake
	check(pending.cloth.request_build() == OK and not pending.cloth.is_building(), "reuse baked request")
	var data := bake.get_data()
	data[data.size()-1] ^= 1
	bake.set_data(data)
	check(pending.cloth.advance(0) == ERR_BUSY and pending.cloth.get_discarded_builds() == 2, "invalidate pending shared bake")
	pending.rig.free()
	var broken := garment(300, 0, false, false)
	broken.cloth.bake_data = bake
	check(broken.cloth.advance(0) == OK and not broken.cloth.is_cache_hit() and not broken.cloth.get_simulation_stats().shared_proxy_hit, "mutated bake rejected")
	broken.rig.free()
	destroy(clients)
	var source: ArrayMesh = pattern(300).mesh
	source.emit_changed()
	var replaced := garment(300, 0)
	check(not replaced.cloth.get_simulation_stats().shared_source_hit and not replaced.cloth.get_simulation_stats().shared_proxy_hit, "changed mesh invalidates both")
	a.rig.free()
	b.rig.free()
	var still_live := garment(300, 0)
	check(still_live.cloth.get_simulation_stats().shared_proxy_hit, "older generation release")
	replaced.rig.free()
	still_live.rig.free()
	var cold := garment(300, 0)
	check(not cold.cloth.get_simulation_stats().shared_source_hit, "last user releases snapshot")
	cold.rig.free()

func check_variant_lifetime() -> void:
	var anchor := garment(300, 0)
	var turned := garment(300, 0, false, false)
	var c: ClothMesh3D = turned.cloth
	check(c.request_build() == OK and not c.is_building(), "pending live proxy")
	# Find an actual one-ULP scale change caused by a pure rotation.
	var angle := 0.0
	for i in range(1, 180):
		angle = deg_to_rad(i)
		turned.rig.basis = Basis(Vector3.RIGHT, angle)
		if turned.target.global_basis.y.length() != 1.0:
			break
	var length: float = turned.target.global_basis.y.length()
	check(length != 1.0 and is_equal_approx(length, 1.0), "rotated scale control")
	check(c.advance(0) == OK and c.get_simulation_stats().shared_proxy_hit, "pure rotation during cached attach")
	var rotated := garment(300, 0, false, false)
	rotated.rig.basis = turned.rig.basis
	check(rotated.cloth.advance(0) == OK and rotated.cloth.get_simulation_stats().shared_proxy_hit, "rotated live variant")
	rotated.rig.free()
	var resized := garment(300, 0, false, false)
	check(resized.cloth.request_build() == OK, "pending scale control")
	resized.rig.scale = Vector3.ONE * 1.125
	check(resized.cloth.advance(0) == ERR_BUSY and resized.cloth.get_discarded_builds() == 1, "real scale change rejected")
	resized.rig.free()
	turned.rig.free()
	# All requests are issued before the first attachment. A duplicate key
	# must not occupy all eight slots or evict the still-live anchor.
	var actors := []
	for i in 10:
		var actor := garment(300, 0, false, false)
		actor.cloth.fixed_indices = PackedInt32Array([0, 1, 2])
		check(actor.cloth.request_build() == OK, "concurrent cold request")
		if i == 0:
			actor.rig.basis = Basis(Vector3.RIGHT, angle)
		actors.append(actor)
	var deadline := Time.get_ticks_msec() + 3000
	for i in actors.size():
		var worker: ClothMesh3D = actors[i].cloth
		while worker.is_building() and Time.get_ticks_msec() < deadline:
			OS.delay_msec(1)
		check(not worker.is_building() and worker.advance(0) == OK, "attach cold request %d" % i)
		check(worker.get_simulation_stats().shared_proxy_hit == (i != 0), "reuse competing build %d" % i)
	var probe := garment(300, 0)
	check(probe.cloth.get_simulation_stats().shared_proxy_hit, "protect other live variant")
	probe.rig.free()
	destroy(actors)
	anchor.rig.free()

func check_packed_targets() -> void:
	# Two disjoint masks per mesh, two queued poses per target. Preserve
	# UVs and render exactly the final pose, including normals and tangents.
	var arrays: Array = pattern(300).mesh.surface_get_arrays(0)
	var uv := PackedVector2Array()
	var left := PackedFloat32Array()
	var right := PackedFloat32Array()
	for i in 300:
		uv.append(Vector2(i % 20, floori(i / 20.0)) / 20.0)
		left.append(1.0 if i % 20 < 10 else 0.0)
		right.append(1.0 - left[i])
	arrays[Mesh.ARRAY_TEX_UV] = uv
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var actors := []
	for i in 3:
		var actor := garment(300, 0 if i == 0 else 2, false, false)
		actor.target.mesh = mesh
		actor.cloth.weights = left
		actor.cloth.reduction_distance = 0.045
		actor.lining = ClothMesh3D.new()
		actor.lining.update_clock = ClothMesh3D.CLOCK_MANUAL
		actor.lining.solve_mode = actor.cloth.solve_mode
		actor.lining.weights = right
		actor.lining.reduction_distance = 0.045
		actor.target.add_child(actor.lining)
		check(actor.cloth.advance(0) == OK and actor.lining.advance(0) == OK, "shared target masks")
		actors.append(actor)
	for tick in 16:
		for actor in actors:
			pose(actor, tick)
			check(actor.cloth.advance(DT) == OK, "multi-piece step")
		if tick % 2 == 1:
			ClothMesh3D.take_performance_stats()
			ClothMesh3D.flush_pending_mesh_cloths()
			var perf := ClothMesh3D.take_performance_stats()
			check(perf.uploads == 2 and perf.display_dispatches == 1, "single commit per shared target")
			var reference: Array = actors[0].target.mesh.surface_get_arrays(0)
			for i in [1,2]:
				var test: Array = actors[i].target.mesh.surface_get_arrays(0)
				for slot in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_TANGENT, Mesh.ARRAY_TEX_UV]:
					check(reference[slot] == test[slot], "shared target attribute %d" % slot)
				check(actors[i].cloth.get_positions() == actors[0].cloth.get_positions(), "shared target positions")
	destroy(actors)

func check_audit() -> void:
	var actor := garment(300, ClothMesh3D.SOLVE_SERIAL, false, false)
	var c: ClothMesh3D = actor.cloth
	var rig: Skeleton3D = actor.rig
	var target: MeshInstance3D = actor.target
	var profile := ClothProfile.new()
	c.profile = profile
	var rig_driver := ClothRigModifier3D.new()
	rig_driver.profile = profile
	for key in ["angle_limit_stiffness", "angle_gravity_falloff", "restoration_attenuation", "motion_stiffness", "backstop_distance", "animation_pose_ratio", "depth_inertia"]:
		var original: float = profile.get(key)
		profile.set(key, 0.375)
		check(c.get(key) == 0.375 and rig_driver.get(key) == 0.375, "shared parameter " + key)
		profile.set(key, original)
	rig_driver.free()
	for prop in c.get_property_list():
		check(prop.name != &"spring_normal_ratio", "spring-only property")
		if prop.name in [&"angle_recovery_stiffness", &"depth_inertia", &"motion_stiffness"]:
			check(prop.hint == PROPERTY_HINT_RANGE, "inspector range")
	target.position = Vector3(0.4, 0, -0.1)
	target.rotation.y = 0.3
	c.stabilization_time = 0
	c.gravity_falloff = 1
	c.local_inertia = 0
	c.angle_recovery_stiffness = 0
	c.distance_stiffness = 0
	c.prediction = false
	c.anchor_path = "../.."
	check(c.advance(0) == OK and c.advance(DT) == OK and c.get_max_speed() < 0.001, "offset skin and upright gravity")
	for bone in 2:
		rig.set_bone_pose_rotation(bone, Quaternion(Vector3.BACK, PI))
	rig.force_update_all_bone_transforms()
	check(c.advance(DT) == OK and c.get_max_speed() > 0.01, "gravity from rotated skin pins")
	c.gravity = 0
	c.time_scale = 0
	check(c.advance(DT) == OK and c.get_last_steps() == 0, "mesh clock pause")
	c.time_scale = 1
	c.max_steps = 1
	c.add_force(Vector3.BACK, 150.0, ClothMesh3D.VELOCITY_CHANGE_WITHOUT_DEPTH)
	check(c.advance(DT * 3) == OK and c.get_last_steps() == 1 and c.get_discarded_time() > DT and c.get_max_speed() > 1.0, "mesh force and step cap")
	var before := c.get_positions()
	var delta := Transform3D(Basis.IDENTITY, Vector3(50, 0, 0))
	rig.global_transform = delta * rig.global_transform
	c.teleport(delta)
	check(c.advance(0) == OK and c.get_positions() == before, "teleport preserves mesh-local result")
	rig.free()
	check_seam_frames()
	for inertia in [0.0, 0.5, 1.0]:
		var passenger := garment(300, ClothMesh3D.SOLVE_SERIAL, false, false)
		var panel: ClothMesh3D = passenger.cloth
		panel.anchor_path = "../.."
		panel.anchor_inertia = inertia
		panel.gravity = 0
		panel.stabilization_time = 0
		panel.distance_stiffness = 0
		panel.angle_recovery_stiffness = 0
		panel.prediction = false
		check(panel.advance(0) == OK, "bind anchor")
		var start := panel.get_positions()[-1]
		passenger.rig.position.z += 0.01
		check(panel.advance(DT) == OK, "move anchor")
		check(absf(panel.get_positions()[-1].z - start.z + 0.01 * inertia) < 0.0002, "anchor weighting")
		passenger.rig.free()

func check_seam_frames() -> void:
	var mesh := ArrayMesh.new()
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-1, 0, 0), Vector3.UP, Vector3.DOWN, Vector3.DOWN, Vector3.UP, Vector3(1, 0, 0.6)])
	var n := Vector3(0, 0.6, 0.8)
	a[Mesh.ARRAY_NORMAL] = PackedVector3Array([n, n, n, n, Vector3.BACK, Vector3.BACK])
	a[Mesh.ARRAY_TANGENT] = PackedFloat32Array([1,0,0,1, 1,0,0,1, 1,0,0,1, 1,0,0,-1, 1,0,0,-1, 1,0,0,-1])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, Vector2.DOWN, Vector2.ZERO, Vector2.ONE])
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0,1,2,3,4,5])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	var target := MeshInstance3D.new()
	target.mesh = mesh
	add_child(target)
	var c := ClothMesh3D.new()
	c.update_clock = ClothMesh3D.CLOCK_MANUAL
	c.stabilization_time = 0
	target.add_child(c)
	check(c.advance(0) == OK and c.get_particle_count() == 4, "welded seam topology")
	c.preserve_authored_frames = false
	c.add_force(Vector3.BACK, 160.0, ClothMesh3D.VELOCITY_CHANGE_WITHOUT_DEPTH)
	for tick in 8:
		check(c.advance(DT) == OK, "seam step")
	var points := c.get_positions()
	c.frozen = true
	c.preserve_authored_frames = true
	check(c.advance(DT) == OK and points == c.get_positions(), "frozen mode switch")
	if DisplayServer.get_name() != "headless":
		var result := target.mesh.surface_get_arrays(0)
		var normals: PackedVector3Array = result[Mesh.ARRAY_NORMAL]
		var tangents: PackedFloat32Array = result[Mesh.ARRAY_TANGENT]
		check(normals[2].dot(normals[3]) > 0.9999 and normals[1].dot(normals[4]) < 0.9, "smooth seam and split normals")
		check(tangents[11] > 0.9 and tangents[15] < -0.9, "mirrored tangent signs")
		check(normals[2].distance_to(n) > 0.005, "authored normals follow rotation")
	target.free()
