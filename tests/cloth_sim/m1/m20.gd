extends RefCounted

# Exercises the actual SkeletonModifier3D callback, including zero-delta writes.
const STEP := 1.0 / 90.0
const EPS := 0.0002
var host: Node
var results := {}


func _fixture(mu: float):
	var rig = host._new_rig()
	rig.driver.angle_recovery_stiffness = 0
	rig.driver.distance_stiffness = 0
	rig.driver.friction = mu
	return rig


func _passenger(mu: float, speed: float, space: String, turning := false) -> float:
	var rig = _fixture(mu)
	var anchor := Node3D.new()
	host.add_child(anchor)
	rig.driver.anchor_path = rig.driver.get_path_to(anchor)
	var c := ClothCollider3D.new()
	c.shape = 2
	# Start touching. A pre-penetration would eject the tip before the ride.
	c.position.y = -0.6 - rig.driver.particle_radius
	if space == "bone":
		c.bone_name = &"Link0"
		rig.driver.add_child(c)
	else:
		if space == "anchor":
			anchor.add_child(c)
		else:
			host.add_child(c)
		var paths: Array[NodePath] = [rig.driver.get_path_to(c)]
		rig.driver.collider_paths = paths
	await host.get_tree().process_frame
	rig.drive(0, 0, STEP)
	await host.get_tree().process_frame
	var start: Vector3 = rig.positions[3]
	var drift := 0.0
	for i in range(1, 4):
		anchor.position.x = speed * i * STEP
		if turning:
			anchor.rotation.z = 0.12 * i
		rig.drive(anchor.position.x, anchor.rotation_degrees.z, STEP)
		await host.get_tree().process_frame
		var current := anchor.to_local(rig.positions[3])
		drift = maxf(drift, absf(current.x - start.x))
		host._require(rig.driver.get_collider_count() == 1, "missing passenger contact")
	if space == "world":
		c.queue_free()
	rig.skeleton.queue_free()
	anchor.queue_free()
	return drift


func _pivot(mu: float, capsule: bool, overlap := false, centered := false) -> float:
	var rig = _fixture(mu)
	var c := ClothCollider3D.new()
	c.shape = 1 if capsule else 0
	c.radius = 0.06
	c.end_radius = 0.06
	c.segment_length = 0.25
	if centered:
		c.centered = true
		c.center = Vector3.UP * (c.segment_length * 0.5)
	# Separate tangential friction in the proximity shell from direct impact.
	var base := Vector3(0, -0.91 if overlap else -0.935, 0)
	c.rotation.z = -0.12
	c.position = base if capsule else base + c.basis.y * c.segment_length
	rig.driver.add_child(c)
	await host.get_tree().process_frame
	rig.drive(0, 0, STEP)
	await host.get_tree().process_frame
	c.rotation.z = 0
	if not capsule:
		c.position = base + c.basis.y * c.segment_length
	rig.drive(0, 0, STEP)
	await host.get_tree().process_frame
	var speed: float = rig.driver.get_max_speed()
	rig.skeleton.queue_free()
	return speed


func _profile_load(reverse: bool) -> void:
	var path := "user://m20_%d.tscn" % OS.get_process_id()
	var props := ['profile = SubResource("Profile")', '_instance_values = { &"gravity": 5.0, &"damping": 0.8 }']
	if reverse:
		props.reverse()
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string('[gd_scene format=3]\n[sub_resource type="ClothProfile" id="Profile"]\ngravity = 0.0\ndamping = 0.25\n[node name="Cloth" type="ClothRigModifier3D"]\n' + "\n".join(props) + "\n")
	f.close()
	var scene := ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	var node := scene.instantiate() as ClothRigModifier3D
	results["gravity_reversed" if reverse else "gravity_forward"] = node.gravity
	host._require(node.gravity == 5 and is_equal_approx(node.damping, 0.8), "profile load order")
	if node.property_can_revert(&"damping"):
		node.damping = node.property_get_revert(&"damping")
		node.profile.damping = 0.41
		host._require(is_equal_approx(node.damping, 0.41) and node.gravity == 5, "individual revert")
	else:
		host._require(false, "missing inspector revert")
	node.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func run(parent: Node) -> void:
	host = parent
	for speed in [0.0, 8.0, 30.0]:
		var drift := await _passenger(0.25, speed, "bone")
		results["bone_%d" % int(speed)] = drift
		host._require(drift < EPS, "passenger drift")
	results.anchor = await _passenger(0.25, 8.0, "anchor", true)
	results.world = await _passenger(0.25, 8.0, "world")
	results.free = await _passenger(0.0, 30.0, "bone")
	host._require(results.anchor < EPS and results.free < EPS and results.world > 0.01, "collider reference frame")
	results.cap = await _pivot(0.25, true)
	results.sphere = await _pivot(0.25, false)
	results.centered_cap = await _pivot(0.25, true, false, true)
	host._require(absf(results.centered_cap - results.cap) < 0.001, "centered capsule and local offset")
	host._require(results.cap > 0.1 and absf(results.cap - results.sphere) < 0.001, "rotating cap")
	host._require(await _pivot(0, false) < EPS and await _pivot(0, true) < EPS, "friction off")
	results.impact_sphere = await _pivot(0, false, true)
	results.impact_cap = await _pivot(0, true, true)
	host._require(results.impact_sphere > 0.1 and absf(results.impact_sphere - results.impact_cap) < 0.001, "normal impact with friction off")
	_profile_load(false)
	_profile_load(true)
	await _anchor_replay()
	await _profile_direction()
	await _branch_rotation()
	await _multi_parent(ClothRigModifier3D.BONE_CLOTH)
	await _multi_parent(ClothRigModifier3D.BONE_SPRING)
	print("CHAIN_M20 ", JSON.stringify(results))


func _multi_parent(mode: int) -> void:
	# Bone indices alternate between two independent paths. Chain order is reversed.
	var rig = _fixture(0)
	var sk: Skeleton3D = rig.skeleton
	var driver: ClothRigModifier3D = rig.driver
	sk.clear_bones()
	driver.mode = mode
	for i in 8:
		sk.add_bone("B%d" % i)
		if i >= 2:
			sk.set_bone_parent(i, i - 2)
			sk.set_bone_rest(i, Transform3D(Basis.IDENTITY, Vector3.DOWN * 0.2))
	driver.bone_name = &"B3"
	driver.tip_bone_name = &"B7"
	driver.additional_chains = PackedStringArray(["B2", "B6"])
	var samples: Array[Transform3D] = []
	sk.skeleton_updated.connect(func():
		samples.clear()
		for i in 8:
			samples.append(sk.get_bone_global_pose(i))
	)
	sk.reset_bone_poses()
	await host.get_tree().process_frame
	sk.advance(STEP)
	await host.get_tree().process_frame
	driver.add_force(Vector3.RIGHT, 140)
	sk.advance(3 * STEP)
	await host.get_tree().process_frame
	var cached: Array[Transform3D] = []
	for i in range(2, 8):
		cached.append(samples[i % 2].affine_inverse() * samples[i])
	host._require(cached[4].origin.x > 0.02 and cached[5].origin.x > 0.02, "missing multi-root force")
	driver.set_frozen(true)
	sk.position.x = 40 # Cross the floating-origin threshold during the freeze.
	var worst := 0.0
	var rotation_error := 0.0
	for frozen in [true, false]:
		driver.set_frozen(frozen)
		sk.reset_bone_poses()
		sk.set_bone_pose_position(0, Vector3(-0.9, 0.5, 0.12))
		sk.set_bone_pose_rotation(0, Quaternion(Vector3.RIGHT, 0.7))
		sk.set_bone_pose_position(1, Vector3(0.4, 0.15, -0.25))
		sk.set_bone_pose_rotation(1, Quaternion(Vector3.BACK, -1.1))
		sk.advance(1.0 if frozen else 0)
		await host.get_tree().process_frame
		for i in range(2, 8):
			var local := samples[i % 2].affine_inverse() * samples[i]
			var expected := cached[i - 2]
			worst = maxf(worst, local.origin.distance_to(expected.origin))
			rotation_error = maxf(rotation_error, local.basis.x.distance_to(expected.basis.x))
			rotation_error = maxf(rotation_error, local.basis.y.distance_to(expected.basis.y))
		host._require(driver.get_last_steps() == 0, "catch-up after freeze")
	results["root_gap_%d" % mode] = worst
	results["basis_gap_%d" % mode] = rotation_error
	host._require(worst < EPS and rotation_error < EPS, "per-parent transport")
	sk.advance(STEP)
	await host.get_tree().process_frame
	host._require(driver.get_last_steps() == 1 and driver.get_max_speed() < 8, "per-parent resume")
	# The root is new but its path passes through B3, already owned by the first chain.
	driver.additional_chains = PackedStringArray(["B1", "B5"])
	sk.reset_bone_poses()
	driver.add_force(Vector3.RIGHT, 150)
	sk.advance(3 * STEP)
	await host.get_tree().process_frame
	host._require(absf(samples[7].origin.x) < EPS, "overlapping path")
	sk.queue_free()


func _profile_direction() -> void:
	var profile := ClothProfile.new()
	profile.gravity_direction = Vector3(0, 0, 7)
	var rig = _fixture(0)
	var driver: ClothRigModifier3D = rig.driver
	driver.profile = profile
	driver.clear_profile_overrides()
	await host.get_tree().process_frame
	rig.drive(0, 0, STEP)
	await host.get_tree().process_frame
	host._require(rig.positions[3].z > 0.0003, "profile gravity acceleration")
	driver.gravity_direction = Vector3.LEFT
	profile.gravity_direction = Vector3.DOWN
	host._require(driver.gravity_direction == Vector3.LEFT, "direction override")
	driver.gravity_direction = driver.property_get_revert(&"gravity_direction")
	profile.gravity_direction = Vector3.ZERO
	host._require(driver.gravity_direction == Vector3.ZERO, "direction revert")
	profile.gravity_direction = Vector3.RIGHT
	driver.gravity_direction = Vector3.DOWN
	driver.gravity = 0
	var saved := PackedScene.new()
	var path := "user://m20_saved_%d.tscn" % OS.get_process_id()
	host._require(saved.pack(driver) == OK and ResourceSaver.save(saved, path) == OK, "save profile scene")
	var loaded := ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	var copy := loaded.instantiate() as ClothRigModifier3D
	host._require(copy.gravity_direction == Vector3.DOWN and copy.gravity == 0 and copy.profile.gravity_direction == Vector3.RIGHT, "profile disk reload")
	copy.clear_profile_overrides()
	host._require(copy.gravity_direction == Vector3.RIGHT and copy.gravity == 5, "clear after reload")
	copy.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	rig.skeleton.queue_free()


func _anchor_replay() -> void:
	var file := FileAccess.open(host.reference.get_base_dir().path_join("anchor.csv"), FileAccess.READ)
	if not file:
		host._require(false, "missing anchor reference")
		return
	file.get_csv_line()
	var anchors: Array[Node3D] = []
	var pair := []
	for i in 2:
		var rig = host._new_rig()
		var anchor := Node3D.new()
		host.add_child(anchor)
		var floor_shape := ClothCollider3D.new()
		floor_shape.shape = 2
		floor_shape.position.y = -0.585
		anchor.add_child(floor_shape)
		var paths: Array[NodePath] = [rig.driver.get_path_to(floor_shape)]
		rig.driver.collider_paths = paths
		rig.driver.anchor_path = rig.driver.get_path_to(anchor)
		rig.driver.gravity = 5
		rig.driver.stabilization_time = 0.1
		rig.driver.prediction = true
		rig.driver.friction = 0.25
		pair.append(rig)
		anchors.append(anchor)
	await host.get_tree().process_frame
	for i in 100:
		var row := file.get_csv_line()
		if row.size() != 7 or row[0].to_int() != i:
			host._require(false, "invalid anchor reference")
			return
		anchors[1].position.x = row[2].to_float()
		for j in 2:
			if i == 0:
				pair[j].driver.reset_to_pose()
			pair[j].drive(anchors[j].position.x, 0, row[1].to_float())
		await host.get_tree().process_frame
		var data := {"frame": i}
		for j in 2:
			var local := anchors[j].to_local(pair[j].positions[3])
			data["rest" if j == 0 else "moving"] = [local.x, local.y, local.z]
			host._require(pair[j].driver.get_last_steps() == 1 and pair[j].driver.get_collider_count() == 1, "anchor timing")
		print("CHAIN_ANCHOR ", JSON.stringify(data))
	for j in 2:
		pair[j].skeleton.queue_free()
		anchors[j].queue_free()

func _branch_rotation() -> void:
	# Opposite branches bend in opposite directions under one vertical force.
	# Averaging both rotations must cancel the swing at the common root.
	for reverse in [false, true]:
		await _branch_case(reverse, 0.0)
		await _branch_case(reverse, 0.16)

func _branch_case(reverse: bool, drop: float) -> void:
	var rig = _fixture(0)
	var sk: Skeleton3D = rig.skeleton
	sk.set_bone_parent(2, 0)
	sk.set_bone_rest(1, Transform3D(Basis.IDENTITY, Vector3(-0.12, -drop, 0)))
	sk.set_bone_rest(2, Transform3D(Basis.IDENTITY, Vector3(0.12, -drop, 0)))
	sk.reset_bone_poses()
	rig.driver.root_rotation_weight = 1
	rig.driver.tip_bone_name = &"Link2" if reverse else &"Link1"
	rig.driver.additional_chains = PackedStringArray(["Link0", "Link1" if reverse else "Link2"])
	await host.get_tree().process_frame
	sk.advance(STEP)
	await host.get_tree().process_frame
	if drop:
		rig.driver.add_force(Vector3.UP, 2 * drop / (STEP * STEP))
	else:
		rig.driver.add_force(Vector3.DOWN, 150)
	sk.advance(STEP)
	await host.get_tree().process_frame
	if drop:
		host._require(rig.positions[1].y > 0.14 and rig.positions[2].y > 0.14, "both swings past 90 degrees")
	else:
		host._require(rig.positions[1].y < -0.01 and rig.positions[2].y < -0.01, "branch response")
	host._require(rig.rotations[0].angle_to(Quaternion.IDENTITY) < 0.001, "symmetric branch rotation")
	sk.queue_free()
