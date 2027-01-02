extends RefCounted

var errors: Array[String] = []
var scores := {}

func require(ok: bool, what: String) -> void:
	if not ok and not errors.has(what):
		errors.append(what)

func bone(parent: Node) -> void:
	var rig := Skeleton3D.new()
	parent.add_child(rig)
	rig.add_bone("Chest")
	rig.reset_bone_poses()
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-0.2, 0, 0), Vector3(0.2, 0, 0), Vector3(0, -0.5, 0)])
	var src := ArrayMesh.new()
	src.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	var target := MeshInstance3D.new()
	target.mesh = src
	rig.add_child(target)
	target.skeleton = NodePath("..")
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.profile = ClothProfile.new()
	cloth.profile.gravity = 0
	cloth.profile.particle_radius = 0.01
	target.add_child(cloth)
	var sphere := ClothCollider3D.new()
	sphere.radius = 0.09
	sphere.position = Vector3(0, -0.5, 0.04)
	cloth.add_child(sphere)
	require(rig.find_bone("Chest") == 0 and target.get_node(target.skeleton) == rig, "skeleton fixture")
	var values := []
	for test in ["disabled","world","named","profile_off","override_on"]:
		cloth.profile.collision_enabled = test not in ["profile_off","override_on"]
		if test == "override_on":
			cloth.collision_enabled = true
		cloth.reset_to_pose()
		sphere.enabled = false
		sphere.bone_name = &"Chest" if test == "named" else &""
		for i in 12:
			require(cloth.advance(1.0 / 90) == OK, "bone tick")
		sphere.enabled = test != "disabled"
		require(cloth.advance(1.0 / 90) == OK, "bone tick")
		var v := cloth.get_positions()[2]
		values.append(v)
		scores[test + "_penetration_mm"] = maxf(0, 0.10 - v.distance_to(sphere.position)) * 1000
	require(values[0].distance_to(values[1]) > 0.05, "sphere negative control")
	require(values[1].distance_to(values[2]) < 0.0002, "bone collider")
	require(values[0].distance_to(values[3]) < 0.0002, "profile collision off")
	require(values[1].distance_to(values[4]) < 0.0002, "per mesh collision override")
	var modifier := ClothRigModifier3D.new()
	modifier.profile = cloth.profile
	modifier.collision_enabled = true
	require(modifier.collision_enabled and not cloth.profile.collision_enabled, "per rig collision override")
	modifier.clear_profile_overrides()
	cloth.clear_profile_overrides()
	require(not modifier.collision_enabled and not cloth.collision_enabled, "resume collision inheritance")
	modifier.free()
	rig.free()

func seam(parent: Node) -> void:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var tip := Vector3(0, -0.5, 0)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-0.5, 0, 0), Vector3.ZERO, tip, Vector3.ZERO, Vector3(0.5, 0, 0), tip])
	var src := ArrayMesh.new()
	src.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	var target := MeshInstance3D.new()
	target.mesh = src
	parent.add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.prediction = false
	cloth.profile = ClothProfile.new()
	cloth.profile.gravity = 0
	cloth.profile.particle_radius = 0.01
	target.add_child(cloth)
	var sphere := ClothCollider3D.new()
	sphere.radius = 0.09
	cloth.add_child(sphere)
	for edge in [false, true]:
		for weld in [-1.0, 0.0, 0.00001]:
			cloth.reset_to_pose()
			if weld < 0:
				var indexed := ArrayMesh.new()
				a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-0.5, 0, 0), Vector3.ZERO, tip, Vector3(0.5, 0, 0)])
				a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 1, 3, 2])
				indexed.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
				target.mesh = indexed
			else:
				target.mesh = src
			var other := 2 if weld < 0 else 5
			cloth.weld_distance = maxf(0.0, weld)
			cloth.edge_collision = edge
			cloth.reset_to_pose()
			var peak := 0.0
			var worst := 0
			for i in 101:
				sphere.position = tip + Vector3(0, 0.16 - 0.0015 * i, 0)
				require(cloth.advance(1.0 / 90) == OK, "seam tick")
				var v := cloth.get_positions()
				var penetration := maxf(0, 0.1 - minf(sphere.position.distance_to(v[2]), sphere.position.distance_to(v[other]))) * 1000
				if penetration > peak:
					peak = penetration
					worst = i
			var label := "shared" if weld < 0 else ("seam" if weld > 0 else "split")
			var gap := cloth.get_positions()[2].distance_to(cloth.get_positions()[other])
			print("edge=", edge, " input=", label, " peak_mm=", peak, " worst=", worst, " gap_mm=", gap * 1000)
			if weld != 0:
				scores[("edge_" if edge else "point_") + ("shared_mm" if weld < 0 else "seam_mm")] = peak
				require(cloth.get_particle_count() == 4,"seam proxy count")
				require(peak <= 0.2, "seam penetration")
				require(gap < 0.0002, "seam gap")
			else:
				require(gap > 0.01, "split control")
	target.free()

class ChestMotion extends SkeletonModifier3D:
	var offset := 0.0

	func _process_modification_with_delta(_delta: float) -> void:
		get_skeleton().set_bone_pose_position(0, Vector3(0, 0, offset))

func clock_case(host: Node) -> void:
	var rig := Skeleton3D.new()
	rig.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
	host.add_child(rig)
	rig.add_bone("Chest")
	var motion := ChestMotion.new()
	rig.add_child(motion)
	var driver := ClothRigModifier3D.new()
	driver.mode = ClothRigModifier3D.MESH_DRIVER
	rig.add_child(driver)
	var meshes: Array[ClothMesh3D] = []
	var shapes: Array[ClothCollider3D] = []
	for i in 2:
		var target := MeshInstance3D.new()
		target.mesh = host.grid(2,2)
		rig.add_child(target)
		var mesh := ClothMesh3D.new()
		mesh.update_clock = ClothMesh3D.CLOCK_MANUAL if i == 1 else ClothMesh3D.CLOCK_SKELETON
		mesh.profile = ClothProfile.new()
		mesh.profile.gravity = 0
		target.add_child(mesh)
		if i == 0:
			mesh.driver_path = mesh.get_path_to(driver)
		var shape := ClothCollider3D.new()
		shape.radius = 0.09
		shape.position = Vector3(-0.3, -0.6, 0)
		if i == 0:
			shape.bone_name = &"Chest"
		mesh.add_child(shape)
		meshes.append(mesh)
		shapes.append(shape)
	var gap := 0.0
	var max_motion := 0.0
	for i in 35:
		motion.offset = 0.18 if i < 15 or i >= 25 else 0.045
		shapes[1].position.z = motion.offset
		require(meshes[1].advance(1.0/90) == OK, "reference motion tick")
		rig.advance(1.0/90)
		await host.get_tree().process_frame
		var point := meshes[0].get_positions()[2]
		max_motion = maxf(max_motion,absf(point.z))
		gap = maxf(gap,point.distance_to(meshes[1].get_positions()[2]))
		require(meshes[0].get_last_steps() == 1,"rig single step")
	var held := meshes[0].get_positions()
	await host.get_tree().process_frame
	require(held == meshes[0].get_positions(), "paused skeleton did not hold")
	require(max_motion > 0.03 and gap < 0.0002,"same-frame modified chest")
	host.stats.animated_gap_m = gap
	rig.free()

func profile_case(host: Node) -> void:
	var profile := ClothProfile.new()
	require(profile.bending == 1.0 and not profile.edge_collision, "default bending and edge collision")
	profile.bending = 0.45
	profile.edge_collision = true
	profile.wind_frequency = 1.6
	profile.motion_wind_strength = 0.5
	for node in [ClothRigModifier3D.new(), ClothMesh3D.new()]:
		node.profile = profile
		require(is_equal_approx(node.bending,0.45) and node.edge_collision, "profile apply")
		node.bending = 1.0
		node.edge_collision = false
		node.wind_frequency = 1.0
		node.gravity = 4.0
		profile.motion_wind_strength += 0.1
		require(is_equal_approx(node.motion_wind_strength,profile.motion_wind_strength), "profile live update")
		var scene := PackedScene.new()
		var path: String = "user://m27_" + node.get_class() + ".tscn"
		require(scene.pack(node) == OK and ResourceSaver.save(scene,path) == OK, "profile save")
		var copy = ResourceLoader.load(path,"PackedScene",ResourceLoader.CACHE_MODE_IGNORE).instantiate()
		require(copy.bending == 1.0 and not copy.edge_collision and copy.wind_frequency == 1.0 and copy.gravity == 4.0, "default override reload")
		require(copy.property_can_revert("bending") and is_equal_approx(copy.property_get_revert("bending"),0.45), "inspector restore")
		copy.clear_profile_overrides()
		require(is_equal_approx(copy.bending,0.45) and copy.edge_collision and is_equal_approx(copy.wind_frequency,1.6), "clear profile overrides")
		copy.free()
		node.free()
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	var target := MeshInstance3D.new()
	var source: ArrayMesh = host.grid()
	target.mesh = source
	host.add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	target.add_child(cloth)
	cloth.owner = target
	require(cloth.advance(1.0/90) == OK,"preview attach")
	if OS.has_feature("editor"):
		var output := target.mesh
		target.propagate_notification(9001) # NOTIFICATION_EDITOR_PRE_SAVE
		require(target.mesh == source and output != source and cloth.advance(0) == ERR_UNCONFIGURED, "pre-save restore")
		var packed := PackedScene.new()
		require(packed.pack(target) == OK, "pack preview")
		var save_path := "user://m27_preview.tscn"
		require(ResourceSaver.save(packed, save_path) == OK,"save preview scene")
		var saved := ResourceLoader.load(save_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
		var from_disk := saved.instantiate() as MeshInstance3D
		require((from_disk.mesh.surface_get_format(0) & Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE) == 0, "dynamic mesh leaked to disk")
		from_disk.free()
		DirAccess.remove_absolute(ProjectSettings.globalize_path(save_path))
		target.propagate_notification(9002) # NOTIFICATION_EDITOR_POST_SAVE
		var loaded := packed.instantiate() as MeshInstance3D
		require(target.mesh == output and loaded.mesh == source, "post-save preview")
		loaded.free()
		target.propagate_notification(9001)
		var changed: ArrayMesh = host.grid(4,4)
		target.mesh = changed
		target.propagate_notification(9002)
		require(target.mesh == changed and cloth.advance(0) == ERR_BUSY, "save external replacement")
	target.free()

func visibility_case(host: Node) -> void:
	var notifier := VisibleOnScreenNotifier3D.new()
	host.add_child(notifier)
	var target := MeshInstance3D.new()
	target.mesh = host.grid()
	target.position.x = 30
	host.add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.camera_culling = 2
	target.add_child(cloth)
	cloth.visibility_notifier = cloth.get_path_to(notifier)
	for i in 6:
		await RenderingServer.frame_post_draw
	cloth.advance(1.0/90)
	require(notifier.is_on_screen() and cloth.get_visibility_state() == 0, "visible notifier outside main bounds")
	notifier.position.x = 30
	for i in 6:
		await RenderingServer.frame_post_draw
	cloth.advance(1.0/90)
	require(not notifier.is_on_screen() and cloth.get_visibility_state() == 2, "notifier cull")
	notifier.free()
	target.free()

func run(host: Node) -> void:
	bone(host)
	seam(host)
	await clock_case(host)
	profile_case(host)
	await visibility_case(host)
	host.stats.review = scores
	for message in errors:
		host.require(false,message)
