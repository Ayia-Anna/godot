extends Node3D

const DT := 1.0 / 90.0
const FABRICS := [Color("28c8c2"), Color("fa785b"), Color("a59afa")]
const NAMES := ["Lagoon", "Ember", "Iris"]
var catalog := []
var people := []
var wind := ClothWindZone3D.new()
var failures := []
var metrics := {}
var playing := false
var elapsed := 0.0
var current := 0
var caption: Label
var shared_profile := ClothProfile.new()

func check(ok: bool, text: String) -> void:
	if not ok and text not in failures:
		print("FAILED ", text)
		failures.append(text)

# All four panels live on one surface. Vertex order includes the body
# and the unowned fabric at the waist. A second surface tests the trim.
func pattern(style: int, stride: int) -> Dictionary:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var points := PackedVector3Array()
	var colors := PackedColorArray()
	var faces := PackedInt32Array()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var span := []
	for panel in 4:
		var nx := 13 if panel == 3 or panel == 0 else 5
		var ny := [6, 8, 8, 12][panel] as int
		span.append(points.size())
		for row in ny:
			var t := row / float(ny - 1)
			for column in nx:
				var u := column / float(nx - 1) - 0.5
				var v := Vector3(u * (0.72 - t * 0.16), 0.82 - t * 0.64, (1 - 4*u*u) * sin(t*PI) * 0.08)
				if panel == 1 or panel == 2:
					v = Vector3((0.46 + t * 0.08) * (-1 if panel == 1 else 1) + u * (0.2 + t * 0.08), 0.82 - t * (0.58 + style * 0.11), (1 - 4*u*u) * t * 0.05)
				if panel == 3:
					v = Vector3(u * (0.56 + t * (0.64 + 0.18 * style)), 0.18 - t * (1.08 - 0.15 * style), sin(u * TAU * 4) * t * 0.04)
				var i := points.size()
				points.append(v)
				var color: Color = FABRICS[style].lerp(Color("192a46"), 0.55 * t)
				if row == ny - 1 or (panel == 3 and row == 0) or (panel != 0 and row == ny - 3):
					color = Color("ffd78c")
				colors.append(color)
				for slot in stride:
					bones.append(slot)
					# Deliberately unequal weights make a swapped bind detectable.
					var units := (65536 >> (slot + 1)) if slot + 1 < stride else (65536 >> slot) - 1
					weights.append(units / 65535.0)
				if column + 1 < nx and row + 1 < ny:
					faces.append_array([i, i+1, i+nx, i+1, i+nx+1, i+nx])
	span.append(points.size())
	a[Mesh.ARRAY_VERTEX] = points
	a[Mesh.ARRAY_COLOR] = colors
	a[Mesh.ARRAY_BONES] = bones
	a[Mesh.ARRAY_WEIGHTS] = weights
	a[Mesh.ARRAY_INDEX] = faces
	var flags := Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS if stride == 8 else 0
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, flags)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.roughness = 0.7
	mesh.surface_set_material(0, mat)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-0.12,0.82,0.01),Vector3(0.12,0.82,0.01),Vector3(0,0.64,0.09)])
	a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.BISQUE, Color.BISQUE, Color.BISQUE])
	a[Mesh.ARRAY_INDEX] = null
	a[Mesh.ARRAY_BONES] = bones.slice(0, stride*3)
	a[Mesh.ARRAY_WEIGHTS] = weights.slice(0, stride*3)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, flags)
	mesh.surface_set_material(1, mat)
	var skin := Skin.new()
	for slot in stride:
		skin.add_named_bind("Joint%d" % (stride-1-slot), Transform3D(Basis.IDENTITY, Vector3(0, slot*0.004, 0)))
	return {"mesh":mesh, "skin":skin, "span":span, "style":style}

func person(x: float) -> Dictionary:
	var rig := Skeleton3D.new()
	rig.position.x = x
	rig.rotation.y = 0.17
	rig.scale = Vector3.ONE * 1.125
	add_child(rig)
	for i in 8:
		rig.add_bone("Joint%d" % i)
		rig.set_bone_pose_position(i, Vector3(0.011*i,0,0))
		rig.set_bone_pose_rotation(i, Quaternion(Vector3.UP, i*0.025))
	var target := MeshInstance3D.new()
	target.skeleton = ".."
	rig.add_child(target)
	var pieces := []
	for part in ["Left", "Right", "Skirt"]:
		var piece := ClothMesh3D.new()
		piece.name = part
		piece.update_clock = ClothMesh3D.CLOCK_MANUAL
		target.add_child(piece)
		piece.profile = shared_profile
		piece.wind_path = piece.get_path_to(wind)
		pieces.append(piece)
	return {"rig":rig, "target":target, "pieces":pieces}

func equip(actor: Dictionary, item: Dictionary, background := false, auto_skin := false) -> void:
	for piece in actor.pieces:
		piece.reset_to_pose()
	actor.target.mesh = item.mesh
	actor.target.skin = null if auto_skin else item.skin
	for index in 3:
		var piece: ClothMesh3D = actor.pieces[index]
		var mask := PackedFloat32Array()
		mask.resize(item.span.back()+3)
		for i in range(item.span[index+1], item.span[index+2]):
			mask[i] = 1.0
		piece.weights = mask
		if background:
			check(piece.request_build() == OK, "start worker")

func start(actor: Dictionary) -> void:
	for p in actor.pieces:
		var err: int = p.advance(0)
		check(err == OK, "claim %s %s %s" % [p.name, error_string(err), p.get_diagnostic()])

func _ready() -> void:
	add_child(wind)
	wind.strength = 6
	shared_profile.bending = 0.4
	for style in 3:
		catalog.append(pattern(style, 4 if style == 0 else 8))
	for x in [-1.05, 1.05]:
		var actor := person(x)
		people.append(actor)
		equip(actor, catalog[0])
	var camera := Camera3D.new()
	camera.position = Vector3(0,-0.04,5.3)
	camera.fov = 40
	add_child(camera)
	var light := DirectionalLight3D.new()
	light.rotation = Vector3(-0.4, -0.4, 0)
	add_child(light)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--reference="):
			await verify(arg.trim_prefix("--reference="))
			return
	caption = Label.new()
	caption.position = Vector2(46, 32)
	caption.add_theme_font_size_override("font_size", 24)
	add_child(caption)
	for actor in people:
		stand(actor.rig)
		start(actor)
	wind.strength = 2.2
	playing = true
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--preview="):
			switch_to(1)
			for frame in 60:
				await get_tree().process_frame
			await RenderingServer.frame_post_draw
			get_viewport().get_texture().get_image().save_png(arg.trim_prefix("--preview="))
			get_tree().quit()

func stand(rig: Skeleton3D) -> void:
	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color("b1c7d9")
	metal.metallic = 0.28
	var base := StandardMaterial3D.new()
	base.albedo_color = Color("354661")
	for part in 3:
		var model := MeshInstance3D.new()
		if part == 0:
			model.mesh = SphereMesh.new()
			model.scale = Vector3(0.30, 0.195, 0.32)
			model.position = Vector3(0.04,1.075,-0.03)
		else:
			var shape := CylinderMesh.new()
			shape.height = [0,0.26,0.06][part]
			shape.top_radius = [0,0.074,0.42][part]
			shape.bottom_radius = shape.top_radius
			model.mesh = shape
			model.position = Vector3(0.04, [0,0.89,-1.24][part], -0.08)
		model.material_override = metal if part < 2 else base
		model.skeleton = NodePath()
		rig.add_child(model)
	var label := Label.new()
	label.position = Vector2(385 if rig.position.x < 0 else 763, 671)
	label.text = "01    /    FITTING" if rig.position.x < 0 else "02    /    REFERENCE"
	label.modulate = Color("a8c2d9")
	add_child(label)

func switch_to(index: int) -> void:
	current = index
	equip(people[0], catalog[current], true)

func _process(delta: float) -> void:
	if not playing:
		return
	elapsed += delta
	for actor in people:
		actor.rig.rotation.y = 0.05 + 0.23*sin(elapsed*1.8 + actor.rig.position.x)
		actor.rig.set_bone_pose_position(0, Vector3(0,0.14*sin(elapsed*3.5),0))
		for p in actor.pieces:
			if p.is_building():
				break
			if p.get_particle_count() == 0:
				p.advance(0)
		for p in actor.pieces:
			if p.is_group_leader():
				p.advance(delta)
				break
	caption.text = "CLOTH     /     " + NAMES[current] + "                   1    Lagoon           2    Ember           3    Iris"
	caption.modulate = FABRICS[current].lightened(0.25)

func _unhandled_key_input(event: InputEvent) -> void:
	if playing and event is InputEventKey and event.pressed and event.keycode >= KEY_1 and event.keycode <= KEY_3:
		switch_to(event.keycode - KEY_1)

func verify(reference: String) -> void:
	if ResourceLoader.exists("res://effective.tres"):
		var saved := load("res://effective.tres") as ClothProfile
		metrics.native_profile = saved != null and saved.gravity == 3.0 and saved.damping_curve != null and saved.damping_curve.get_point_position(0).y == 0.25
		check(metrics.native_profile, "effective profile and depth curve")
	if ResourceLoader.exists("res://painted.tscn"):
		var packed := load("res://painted.tscn") as PackedScene
		var painted := packed.instantiate() as MeshInstance3D
		add_child(painted)
		var brush := painted.get_node("Paint") as ClothMesh3D
		brush.update_clock = ClothMesh3D.CLOCK_MANUAL
		check(brush.motion_mask == PackedByteArray([0,1,1]), "exported motion mask")
		check(brush.weights[0] == 0.5 and brush.advance(DT) == OK and brush.is_cache_hit(), "exported brush and bake")
		painted.free()
		metrics.exported_bake = true
	var a: Dictionary = people[0]
	var b: Dictionary = people[1]
	var left: ClothMesh3D = a.pieces[0]
	var right: ClothMesh3D = a.pieces[1]
	var skirt: ClothMesh3D = a.pieces[2]
	var target := a.target as MeshInstance3D
	wind.turbulence = 2
	check(wind.turbulence == 1, "zone turbulence")
	wind.turbulence = 0
	left.wind_turbulence = 2
	check(left.wind_turbulence == 2, "cloth turbulence")
	start(b)
	var twin := b.target.mesh as Mesh
	for index in 3:
		var item: Dictionary = catalog[index]
		equip(a, item, false, index == 2)
		if index == 2:
			target.transform = Transform3D(Basis(Vector3.UP, 0.37), Vector3(0.15, -0.1, 0.05))
		for p in a.pieces:
			p.blend_weight = 0
		await get_tree().process_frame
		await get_tree().process_frame
		var native := target.bake_mesh_from_current_skeleton_pose()
		var expected := PackedVector3Array()
		for surface in 2:
			expected.append_array(native.surface_get_arrays(surface)[Mesh.ARRAY_VERTEX])
		var mat := StandardMaterial3D.new()
		target.set_surface_override_material(1, mat)
		start(a)
		var private_mesh := target.mesh
		check(private_mesh != item.mesh and target.skeleton.is_empty() and target.get_skin_reference() == null and private_mesh != twin, "exclusive output")
		for surface in 2:
			check(private_mesh.surface_get_format(surface) & (Mesh.ARRAY_FORMAT_BONES | Mesh.ARRAY_FORMAT_WEIGHTS | Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS) == 0, "no second skin")
		for i in 24:
			check(left.advance(DT) == OK, "zero blend")
		var actual := skirt.get_positions()
		if actual.size() != expected.size() or actual.is_empty():
			check(false, "output length")
			break
		var peak := 0.0
		for i in actual.size():
			peak = maxf(peak, actual[i].distance_to(expected[i]))
		metrics["skin_%d_m" % index] = peak
		check(peak < 0.00015, "match native %d, %s" % [index,peak])
		for p in a.pieces:
			p.blend_weight = 1
		check(left.is_group_leader() and not right.is_group_leader(), "manual clock owner")
		var prior := skirt.get_submission_count()
		for member in a.pieces:
			check(member.advance(DT) == OK, "manual member advance")
		check(skirt.get_submission_count() == prior + 1, "manual group double step")
		var count := skirt.get_submission_count()
		for i in 50:
			left.advance(DT)
		actual = skirt.get_positions()
		check(skirt.get_submission_count() == count+50, "one submit")
		check(actual[0].distance_to(expected[0]) < 0.00015 and actual[-1].distance_to(expected[-1]) < 0.00015 and actual[-5].distance_to(expected[-5]) > 0.005, "animated and simulated regions")
		var seam := 0.0
		for i in 13:
			seam = maxf(seam, actual[item.span[1]-13+i].distance_to(actual[item.span[3]+i]))
		metrics["seam_%d_m" % index] = seam
		check(seam < 0.00001, "waist seam")
		var old_pose: Vector3 = a.rig.get_bone_pose_position(0)
		a.rig.set_bone_pose_position(0, old_pose + Vector3(0.2,0,0))
		left.advance(DT)
		var first_slot: int = 0 if index == 2 else item.skin.get_bind_count() - 1
		var source_weights: PackedFloat32Array = item.mesh.surface_get_arrays(0)[Mesh.ARRAY_WEIGHTS]
		var expected_shift: float = source_weights[first_slot] * 0.2
		check(absf(skirt.get_positions()[0].x - actual[0].x - expected_shift) < 0.00002, "current pose and remapped slots")
		a.rig.set_bone_pose_position(0, old_pose)
		left.advance(DT)
		var overlap := ClothMesh3D.new()
		overlap.name = "Overlap"
		overlap.update_clock = ClothMesh3D.CLOCK_MANUAL
		target.add_child(overlap)
		check(overlap.advance(0) == ERR_ALREADY_IN_USE and "Left" in overlap.get_diagnostic() and "Overlap" in overlap.get_diagnostic() and str(item.span[1]) in overlap.get_diagnostic(), "overlap report")
		overlap.free()
		left.enabled = false
		check(right.is_group_leader(), "manual clock transfer")
		check(target.mesh == private_mesh and skirt.get_positions()[item.span[2]-1].distance_to(expected[item.span[2]-1]) < 0.00015, "left removed")
		right.pause_mesh_updates = true
		count = right.get_submission_count()
		right.advance(DT)
		check(count == right.get_submission_count(), "shared pause")
		right.pause_mesh_updates = false
		skirt.cull_distance = 0.1
		right.advance(DT)
		check(target.mesh == item.mesh and target.skeleton == NodePath("..") and target.get_skin_reference() != null, "shared cull")
		skirt.cull_distance = 0
		right.advance(DT)
		check(target.mesh == private_mesh and target.get_surface_override_material(1) == mat, "restore material")
		left.enabled = true
		left.advance(0)
		for p in a.pieces:
			p.reset_to_pose()
		check(target.mesh == item.mesh and target.get_skin_reference() != null and target.skin == (null if index == 2 else item.skin), "final restore")
	equip(a, catalog[0])
	check(skirt.bake() == OK, "bake")
	var cache := skirt.bake_data
	if cache:
		check(ResourceSaver.save(cache, "user://m3.res") == OK, "save cache")
		skirt.bake_data = ResourceLoader.load("user://m3.res", "", ResourceLoader.CACHE_MODE_IGNORE)
		check(skirt.request_build() == OK and not skirt.is_building(), "request uses baked proxy")
		check(skirt.advance(DT) == OK and skirt.is_cache_hit(), "load cache")
		skirt.reset_to_pose()
		a.rig.scale = Vector3.ONE * 1.25
		check(skirt.advance(DT) == OK and not skirt.is_cache_hit(), "changed build scale")
		skirt.reset_to_pose()
		a.rig.scale = Vector3.ONE * 1.125
		var broken := cache.duplicate() as ClothBakeData
		var bytes := broken.data
		bytes[bytes.size()-1] ^= 1
		broken.data = bytes
		skirt.bake_data = broken
		check(skirt.advance(DT) == OK and not skirt.is_cache_hit(), "bad checksum")
		skirt.reset_to_pose()
		skirt.bake_data = cache
		var altered := catalog[0].mesh as ArrayMesh
		var changed := ArrayMesh.new()
		for surface in 2:
			var arrays := altered.surface_get_arrays(surface)
			if surface == 0:
				var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
				indices[0] = indices[1]
				arrays[Mesh.ARRAY_INDEX] = indices
			changed.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		target.mesh = changed
		check(skirt.advance(DT) == OK and not skirt.is_cache_hit(), "topology changed")
		skirt.reset_to_pose()
		skirt.bake_data = broken
	# Mutate the same instance after dispatch, before the main thread can
	# accept the result. No later request is needed to invalidate it.
	equip(a, catalog[0])
	check(skirt.request_build() == OK, "fingerprint request")
	var replacement: ArrayMesh = pattern(1, 4).mesh
	target.mesh = replacement
	for i in 90:
		await get_tree().process_frame
		if not skirt.is_building():
			break
	check(skirt.get_discarded_builds() == 1 and skirt.advance(0) == ERR_UNCONFIGURED and target.mesh == replacement, "reject changed source")
	check(skirt.request_build() == OK, "in-place source mutation")
	replacement.emit_changed()
	for i in 90:
		await get_tree().process_frame
		if not skirt.is_building():
			break
	check(skirt.get_discarded_builds() == 2 and skirt.advance(0) == ERR_UNCONFIGURED, "reject changed source with same ID")
	var authored := skirt.bake_data
	for i in 3:
		equip(a, catalog[i], true)
	for i in 180:
		await get_tree().process_frame
		if not left.is_building() and not right.is_building() and not skirt.is_building() and skirt.get_discarded_builds() >= 4 and left.get_discarded_builds() >= 2 and right.get_discarded_builds() >= 2:
			break
	start(a)
	for piece in a.pieces:
		check(not piece.is_cache_hit() and piece.get_particle_count() > 0 and piece.get_discarded_builds() >= 2, "latest async build")
	metrics.discarded = skirt.get_discarded_builds()
	check(skirt.bake_data == authored and left.bake_data == null and right.bake_data == null, "runtime keeps authored bake")
	check(target.mesh != catalog[2].mesh, "async published")
	target.mesh = catalog[2].mesh
	check(right.advance(DT) == ERR_BUSY and left.get_particle_count() == 0 and skirt.get_particle_count() == 0 and left.advance(DT) == ERR_UNCONFIGURED, "whole-group replacement")
	var fresh := ClothMesh3D.new()
	fresh.update_clock = ClothMesh3D.CLOCK_MANUAL
	fresh.weights = skirt.weights
	target.add_child(fresh)
	check(fresh.advance(0) == OK, "replacement releases ownership")
	fresh.free()
	check(b.target.mesh == twin and b.pieces[0].get_particle_count() > 0, "isolated twin")
	for p in a.pieces:
		p.reset_to_pose()
	check(target.mesh == catalog[2].mesh, "latest outfit")
	equip(a, catalog[1])
	start(a)
	target.mesh = catalog[2].mesh
	var new_owner := ClothMesh3D.new()
	new_owner.update_clock = ClothMesh3D.CLOCK_MANUAL
	new_owner.weights = skirt.weights
	target.add_child(new_owner)
	check(new_owner.advance(0) == OK and not left.is_group_leader() and right.get_particle_count() == 0, "new owner retires sleeping group")
	new_owner.free()
	equip(a, catalog[0], true)
	a.rig.free()
	for p in b.pieces:
		p.update_clock = ClothMesh3D.CLOCK_PROCESS
	await get_tree().process_frame
	await get_tree().process_frame
	var before: int = b.pieces[0].get_submission_count()
	await get_tree().process_frame
	metrics.automatic_submits = b.pieces[0].get_submission_count() - before
	check(before > 0 and b.pieces[0].get_submission_count() == before+1 and b.pieces[2].get_particle_count() > 0, "one automatic submission per tick")
	await check_artist_frames()
	reduction(reference)
	print("M3_RESULT ", JSON.stringify({"metrics":metrics,"failures":failures}))
	get_tree().quit(int(not failures.is_empty()))

func grid(nx := 6, ny := 6) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	var vertices := PackedVector3Array()
	var uv := PackedVector2Array()
	var indices := PackedInt32Array()
	for y in ny:
		for x in nx:
			var i := y * nx + x
			vertices.append(Vector3((x / float(nx - 1) - 0.5) * 0.6, -y * 0.6 / (ny - 1), 0))
			uv.append(Vector2(x / float(nx - 1), y / float(ny - 1)))
			if x < nx - 1 and y < ny - 1:
				indices.append_array([i, i + 1, i + nx, i + 1, i + nx + 1, i + nx])
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func reduction(path: String) -> void:
	for level in [0.0, 0.125, 0.25]:
		var node := MeshInstance3D.new()
		node.mesh = grid()
		add_child(node)
		var cloth := ClothMesh3D.new()
		cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
		cloth.reduction_distance = level
		cloth.profile = ClothProfile.new()
		cloth.profile.damping = 0.1
		cloth.profile.bending = 0.35
		node.add_child(cloth)
		if level > 0:
			check(cloth.bake() == OK and cloth.advance(0) == OK and cloth.is_cache_hit(), "baked reduced mapping")
			cloth.reset_to_pose()
		var raw_node := MeshInstance3D.new()
		raw_node.mesh = node.mesh
		add_child(raw_node)
		var raw := ClothMesh3D.new()
		raw.update_clock = ClothMesh3D.CLOCK_MANUAL
		raw.profile = cloth.profile
		raw.reduction_distance = level
		raw_node.add_child(raw)
		var difference := 0.0
		var ref := FileAccess.open(path, FileAccess.READ)
		ref.get_csv_line()
		for frame in 180:
			var line := ref.get_csv_line()
			node.transform = Transform3D(Basis(Vector3.UP, -deg_to_rad(line[4].to_float())), Vector3(line[2].to_float(), 0, -line[3].to_float()))
			if cloth.advance(line[1].to_float()) != OK:
				check(false, "reduction %s" % level)
				break
			raw_node.transform = node.transform
			check(raw.advance(line[1].to_float()) == OK, "raw proxy build")
			var first := raw.get_positions()
			var second := cloth.get_positions()
			for j in first.size():
				difference = maxf(difference, first[j].distance_to(second[j]))
			var full := []
			for v in second:
				full.append_array([v.x, v.y, v.z])
			print("M3_DENSE ", JSON.stringify([level, frame, cloth.get_particle_count(), full]))
		metrics["raw_baked_%s_m" % level] = difference
		check(difference < 0.00001, "baked and runtime proxy differ")
		raw_node.free()
		node.free()

func check_artist_frames() -> void:
	var item := pattern(0, 4)
	var src: ArrayMesh = item.mesh
	var arrays := src.surface_get_arrays(0)
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	for i in arrays[Mesh.ARRAY_VERTEX].size():
		normals.append(Vector3.UP)
		tangents.append_array([1,0,0,-1])
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	item.mesh = ArrayMesh.new()
	item.mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	item.mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, src.surface_get_arrays(1))
	var actor := person(0)
	equip(actor, item)
	var hem: ClothMesh3D = actor.pieces[2]
	# Exercise the explicit face-reconstruction mode with deliberately
	# non-geometric artist normals. The proxy-frame mode has its own test.
	hem.preserve_authored_frames = false
	var paint := hem.weights
	paint[item.span[4]-2] = 0.25
	hem.weights = paint
	get_tree().paused = true
	check(hem.request_build() == OK, "paused request")
	var deadline := Time.get_ticks_msec()+3000
	while hem.is_building() and Time.get_ticks_msec()<deadline:
		OS.delay_msec(1)
	check(not hem.is_building(), "paused manual build retirement")
	start(actor)
	get_tree().paused = false
	var actor_cloth: ClothMesh3D = actor.pieces[0]
	for i in 25:
		actor_cloth.advance(DT)
	await RenderingServer.frame_post_draw
	var frame: Array = actor.target.mesh.surface_get_arrays(0)
	var normal: Vector3 = frame[Mesh.ARRAY_NORMAL][3]
	var tangent: PackedFloat32Array = frame[Mesh.ARRAY_TANGENT]
	var direction := Vector3(tangent[12], tangent[13], tangent[14])
	var expected := Vector3.ZERO
	for slot in 4:
		expected += actor.rig.get_bone_global_pose(3-slot).basis.x * arrays[Mesh.ARRAY_WEIGHTS][slot]
	check(normal.dot(Vector3.UP) > 0.9999 and direction.dot(expected.normalized()) > 0.9999 and tangent[15] == -1, "animated authored frame")
	var seam: int = item.span[3]
	var offset := seam*4
	direction = Vector3(tangent[offset],tangent[offset+1],tangent[offset+2])
	check(frame[Mesh.ARRAY_NORMAL][seam].dot(Vector3.UP)>0.9999 and direction.dot(expected.normalized())>0.9999 and tangent[offset+3]==-1, "pinned seam frame")
	check(absf(frame[Mesh.ARRAY_NORMAL][-1].dot(Vector3.UP)) < 0.95, "cloth normals follow surface")
	var partial: Vector3 = frame[Mesh.ARRAY_NORMAL][-2]
	check(partial.dot(Vector3.UP)>0.78 and partial.dot(Vector3.UP)<0.999, "painted normal")
	hem.blend_weight = 0.001
	actor_cloth.advance(DT)
	await RenderingServer.frame_post_draw
	frame = actor.target.mesh.surface_get_arrays(0)
	check(frame[Mesh.ARRAY_NORMAL][-1].dot(Vector3.UP)>0.9999, "fade near zero")
	actor.rig.free()
