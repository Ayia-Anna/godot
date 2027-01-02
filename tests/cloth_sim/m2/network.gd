extends Node3D

const DT := 1.0 / 90.0

class Skirt:
	var rig := Skeleton3D.new()
	var driver := ClothRigModifier3D.new()
	var points := PackedVector3Array()

	func setup(parent: Node3D, mode: int) -> void:
		parent.add_child(rig)
		rig.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
		var extra := PackedStringArray()
		for col in 6:
			var a := col * PI / 3.0
			for row in 6:
				var i := rig.add_bone("B%d_%d" % [col, row])
				var p := Vector3(0.2 * cos(a), 0, -0.2 * sin(a)) if row == 0 else Vector3.DOWN * 0.12
				if row:
					rig.set_bone_parent(i, i - 1)
				rig.set_bone_rest(i, Transform3D(Basis.IDENTITY, p))
			if col:
				extra.append("B%d_0" % col)
				extra.append("B%d_5" % col)
		rig.reset_bone_poses()
		driver.mode = ClothRigModifier3D.BONE_CLOTH
		driver.bone_name = "B0_0"
		driver.tip_bone_name = "B0_5"
		driver.additional_chains = extra
		driver.connection_mode = mode
		driver.damping = 0.1
		driver.bending = 0.35
		rig.add_child(driver)
		rig.skeleton_updated.connect(capture)

	func capture() -> void:
		points.clear()
		for i in rig.get_bone_count():
			points.append(rig.get_bone_global_pose(i).origin)

	func step(dt: float) -> void:
		rig.reset_bone_poses()
		rig.advance(dt)

var open := Skirt.new()
var loop := Skirt.new()
var cape := MeshInstance3D.new()
var cloth := ClothMesh3D.new()
var camera := Camera3D.new()
var wind := ClothWindZone3D.new()
var failures: Array[String] = []
var stats := {}
var elapsed := 0.0
var checking := false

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

func require(ok: bool, message: String) -> void:
	if not ok and not failures.has(message):
		failures.append(message)

func setup_network() -> void:
	open.setup(self, 3)
	loop.setup(self, 2)
	add_child(cape)
	cape.mesh = grid()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.profile = ClothProfile.new()
	cloth.profile.damping = 0.1
	cloth.profile.bending = 0.35
	cape.add_child(cloth)
	camera.position = Vector3(0, -0.3, 3)
	add_child(camera)
	add_child(wind)

func _ready() -> void:
	setup_network()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--images="):
			checking = true
			open.rig.free()
			loop.rig.free()
			cape.free()
			await preload("res://surfaces.gd").new().run(self, camera, wind, arg.trim_prefix("--images="))
			get_tree().quit()
			return
		if arg.begins_with("--reference="):
			checking = true
			await get_tree().process_frame
			await compare(arg.trim_prefix("--reference="))
			await checks()
			print("M2_RESULT ", JSON.stringify({"failures": failures, "metrics": stats}))
			get_tree().quit(0 if failures.is_empty() else 2)
			return
	demo()

func compare(path: String) -> void:
	var ref := FileAccess.open(path, FileAccess.READ)
	ref.get_csv_line()
	var pins := 0.0
	var strain := 0.0
	for frame in 180:
		var line := ref.get_csv_line()
		var dt := line[1].to_float()
		var pos := Vector3(line[2].to_float(), 0, -line[3].to_float())
		var xf := Transform3D(Basis(Vector3.UP, -deg_to_rad(line[4].to_float())), pos)
		for node in [open.rig, loop.rig, cape]:
			node.transform = xf
		require(cloth.advance(dt) == OK, "mesh attach")
		var p := cloth.get_positions()
		if p.size() != 36:
			require(false, "vertex count")
			return
		open.step(dt)
		loop.step(dt)
		await get_tree().process_frame
		var outputs := [open.rig.to_global(open.points[5]), loop.rig.to_global(loop.points[5]), cape.to_global(p[32])]
		var data := [frame]
		for v in outputs:
			data.append_array([v.x, v.y, -v.z])
		print("M2_FRAME ", JSON.stringify(data))
		var full := []
		for point in p:
			full.append_array([point.x, point.y, point.z])
		print("M2_DENSE ", JSON.stringify(full))
		for i in 6:
			pins = maxf(pins, p[i].distance_to(Vector3((i - 2.5) * 0.12, 0, 0)))
		for i in 30:
			strain = maxf(strain, absf(p[i].distance_to(p[i + 6]) / 0.12 - 1))
	stats.max_pin_m = pins
	stats.max_vertical_strain = strain
	stats.edges = [open.driver.get_connection_lines().size()/2, loop.driver.get_connection_lines().size()/2, cloth.get_edge_count()]
	require(stats.edges[0] == 110 and stats.edges[1] == 126, "open / loop topology")

func checks() -> void:
	var source := cape.mesh
	# Release the private copy before checking shared resource ownership.
	cloth.reset_to_pose()
	require(source != cape.mesh, "restore source")
	source = cape.mesh
	var twin := MeshInstance3D.new()
	twin.mesh = source
	add_child(twin)
	cape.transform = Transform3D.IDENTITY
	var override := StandardMaterial3D.new()
	cape.set_surface_override_material(0, override)
	cape.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
	wind.strength = 8
	cloth.wind_path = cloth.get_path_to(wind)
	for i in 80:
		require(cloth.advance(DT) == OK, "wind step")
	var private_mesh := cape.mesh
	var before := cloth.get_positions()
	stats.wind_displacement_m = before[32].z
	require(before[32].z < -0.02, "directional wind")
	require(twin.mesh == source and private_mesh != source, "shared mesh isolation")
	require(cape.get_surface_override_material(0) == override and cape.cast_shadow == 2, "override and shadow")
	var other := ClothMesh3D.new()
	other.update_clock = ClothMesh3D.CLOCK_MANUAL
	cape.add_child(other)
	require(other.advance(DT) == ERR_ALREADY_IN_USE and cape.mesh == private_mesh, "writer conflict")
	other.free()
	cloth.pause_mesh_updates = true
	cloth.advance(DT)
	require(cloth.get_positions() == before, "skip writing")
	cloth.pause_mesh_updates = false
	camera.position.x = 30
	cloth.advance(DT)
	require(cloth.get_visibility_state() == 0 and cloth.get_last_steps() == 1, "off")
	cloth.camera_culling = 2
	before = cloth.get_positions()
	cloth.advance(DT)
	require(cloth.get_visibility_state() == 2 and cloth.get_last_steps() == 0 and cape.mesh == private_mesh, "keep")
	cape.position.x = 0.2
	camera.position.x = 0
	cloth.advance(DT)
	stats.keep_gap_m = before[32].distance_to(cloth.get_positions()[32])
	require(cloth.get_visibility_state() == 0 and stats.keep_gap_m < 0.0002, "keep reentry")
	cloth.camera_culling = 1
	camera.position.x = 30
	cloth.advance(DT)
	require(cloth.get_visibility_state() == 1 and cape.mesh == source, "reset cull")
	camera.position = Vector3(0.2, 0, 3)
	cloth.advance(DT)
	require(cape.mesh == private_mesh and absf(cloth.get_positions()[32].z) < 0.001, "reset reentry")
	cloth.cull_distance = 4.0
	cloth.fade_ratio = 0.5
	for i in 15:
		cloth.advance(DT)
	stats.fade = []
	for z in [2.0, 2.5, 3.0, 3.5, 4.1]:
		camera.position.z = z
		cloth.advance(DT)
		stats.fade.append(cloth.get_effective_weight())
		require(absf(cloth.get_effective_weight() - clampf((4 - z) / 2, 0, 1)) < 0.001, "distance fade")
	require(cloth.get_visibility_state() == 3 and cape.mesh == source, "distant")
	camera.position.z = 2
	cloth.advance(DT)
	require(cape.mesh == private_mesh and absf(cloth.get_positions()[32].z) < 0.001, "near reentry")
	var replacement := grid(4, 4)
	cape.mesh = replacement
	require(cloth.advance(DT) == ERR_BUSY, "external takeover")
	cloth.enabled = false
	require(cape.mesh == replacement, "external replacement")
	twin.free()
	await bone_cases()
	mesh_cases()
	edge_cases()
	wind_cases()
	await preload("res://review.gd").new().run(self)
	performance()
	await get_tree().process_frame

func mesh_cases() -> void:
	var src := ArrayMesh.new()
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var normal := Vector3.BACK
	var mat := StandardMaterial3D.new()
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.DOWN])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.DOWN])
	a[Mesh.ARRAY_NORMAL] = PackedVector3Array([normal, normal, normal])
	a[Mesh.ARRAY_TANGENT] = PackedFloat32Array([1,0,0,-1, 1,0,0,-1, 1,0,0,-1])
	src.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
	src.surface_set_material(0, mat)
	src.surface_set_name(0, "Compressed")
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.RIGHT, Vector3(1,-1,0), Vector3.DOWN, Vector3.DOWN, Vector3(0,-2,0), Vector3(0,-1.5,0)])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ONE,Vector2.ONE,Vector2.ONE,Vector2.ONE,Vector2.ONE,Vector2.ONE])
	a[Mesh.ARRAY_NORMAL] = null
	a[Mesh.ARRAY_TANGENT] = null
	src.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	var target := MeshInstance3D.new()
	add_child(target)
	target.mesh = src
	var driver := ClothMesh3D.new()
	driver.update_clock = ClothMesh3D.CLOCK_MANUAL
	target.add_child(driver)
	driver.wind_path = driver.get_path_to(wind)
	driver.weld_distance = 0.0001
	for i in 30:
		require(driver.advance(DT) == OK, "multiple surfaces")
	var mesh := target.mesh as ArrayMesh
	require(mesh != src and mesh.get_surface_count() == 2 and mesh.surface_get_name(0) == "Compressed" and mesh.surface_get_material(0) == mat, "surface properties")
	var cpu := driver.get_positions()
	if cpu.size() != 9:
		require(false, "unindexed mapping")
		target.free()
		return
	stats.seam_gap_m = maxf(cpu[1].distance_to(cpu[3]), cpu[2].distance_to(cpu[5]))
	require(driver.get_particle_count() == 6, "multi-surface mapping count")
	require(stats.seam_gap_m < 0.0002 and cpu[5].distance_to(cpu[6]) < 0.0002, "split seam")
	var offset := 0
	for surface in 2:
		var channels := mesh.surface_get_arrays(surface)
		var vertices: PackedVector3Array = channels[Mesh.ARRAY_VERTEX]
		var normals: PackedVector3Array = channels[Mesh.ARRAY_NORMAL]
		var tangents: PackedFloat32Array = channels[Mesh.ARRAY_TANGENT]
		require((mesh.surface_get_format(surface) & Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES) == 0, "still compressed")
		for i in vertices.size():
			var t := Vector3(tangents[4*i], tangents[4*i+1], tangents[4*i+2])
			var n := normals[i]
			require(n.is_normalized() and t.is_normalized() and absf(t.dot(n)) < 0.001 and absf(tangents[4*i+3]) == 1, "finite frame")
			require(vertices[i].distance_to(cpu[offset + i]) < 0.0001, "GPU positions")
			require(mesh.custom_aabb.has_point(vertices[i]), "AABB")
		var face := (vertices[2]-vertices[0]).cross(vertices[1]-vertices[0]).normalized()
		# Both surfaces start with a fixed seam. Vertex 2 is free on each.
		require(normals[0].dot(Vector3.BACK) > 0.999, "fixed seam preserves rest normal")
		require(normals[2].dot(face) > 0.999, "free normal follows deformation")
		offset += vertices.size()
	driver.enabled = false
	require(target.mesh == src, "disable restores mesh")
	var blend := ArrayMesh.new()
	blend.add_blend_shape("Test")
	target.mesh = blend
	driver.enabled = true
	require(driver.advance(DT) == ERR_UNAVAILABLE and target.mesh == blend, "unsupported blend shape")
	target.free()

func edge_cases() -> void:
	var target := MeshInstance3D.new()
	target.mesh = grid(2, 2)
	add_child(target)
	var driver := ClothMesh3D.new()
	driver.update_clock = ClothMesh3D.CLOCK_MANUAL
	driver.profile = ClothProfile.new()
	driver.profile.gravity = 0
	driver.profile.particle_radius = 0.01
	driver.prediction = true
	target.add_child(driver)
	var sphere := ClothCollider3D.new()
	sphere.radius = 0.09
	driver.add_child(sphere)
	for edge in [false, true]:
		driver.edge_collision = edge
		driver.reset_to_pose()
		sphere.enabled = false
		for i in 15:
			driver.advance(DT)
		sphere.enabled = true
		var worst := 0.0
		for i in 61:
			sphere.position = Vector3(-0.14 + i * 0.28 / 60, -0.6, 0.05 + 0.06 * cos(TAU * i / 60))
			driver.advance(DT)
			var p := driver.get_positions()
			var closest := Geometry3D.get_closest_point_to_segment(sphere.position, p[2], p[3])
			worst = maxf(worst, 0.1 - sphere.position.distance_to(closest))
		if edge:
			stats.penetration_m = worst
		else:
			stats.point_only_penetration_m = worst
	require(stats.point_only_penetration_m > 0.05, "point-only negative control")
	sphere.shape = 1
	sphere.segment_length = 0.4
	sphere.centered = true
	sphere.end_radius = 0.09
	stats.axis_displacements = []
	for axis in 3:
		driver.reset_to_pose()
		sphere.axis = axis
		sphere.position = Vector3(-0.3, -0.6, 0)
		sphere.position[axis] += 0.18
		for i in 15:
			driver.advance(DT)
		var gap := driver.get_positions()[2].distance_to(Vector3(-0.3, -0.6, 0))
		stats.axis_displacements.append(gap)
		require(gap > 0.05, "capsule axis %d" % axis)
	target.free()

func performance() -> void:
	var target := MeshInstance3D.new()
	target.mesh = grid(25, 33)
	add_child(target)
	var driver := ClothMesh3D.new()
	driver.update_clock = ClothMesh3D.CLOCK_MANUAL
	target.add_child(driver)
	driver.wind_path = driver.get_path_to(wind)
	driver.bending = 0.35
	driver.edge_collision = true
	var micros := []
	for i in 150:
		target.position.x = 0.08 * sin(i * 0.07)
		var t := Time.get_ticks_usec()
		var err := driver.advance(DT)
		var cost := Time.get_ticks_usec() - t
		require(err == OK and driver.get_last_steps() == 1, "performance tick")
		if i >= 30:
			micros.append(cost)
	micros.sort()
	stats.performance = {"vertices": driver.get_positions().size(), "samples": micros.size(), "p50_us": micros[59], "p95_us": micros[113], "max_us": micros.back()}
	target.free()

func demo() -> void:
	link_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	link_material.albedo_color = Color("fff2c4")
	link_material.no_depth_test = true
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 1.68
	camera.position = Vector3(0, 0.65, 3)
	camera.look_at(Vector3(0, -0.31, 0))
	var sun := SpotLight3D.new()
	sun.position = Vector3(-1.15,2.4,1.6)
	sun.spot_angle = 51
	sun.spot_range = 6
	sun.rotation_degrees = Vector3(-53, -33, 0)
	sun.light_energy = 11
	sun.shadow_enabled = true
	add_child(sun)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("101625")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("c2d5ff")
	env.ambient_light_energy = 0.65
	camera.environment = env
	wind.strength = 4.2
	wind.turbulence = 0.65
	wind.rotation_degrees.y = -36
	var colors := [Color("50e1c7"), Color("ff9573"), Color("9c9cff")]
	for i in 3:
		var x := (i - 1) * 0.95
		var plinth := MeshInstance3D.new()
		var cylinder := CylinderMesh.new()
		cylinder.top_radius = 0.416
		cylinder.bottom_radius = 0.422
		cylinder.height = 0.023
		plinth.mesh = cylinder
		plinth.position = Vector3(x, -0.77, 0)
		var metal := StandardMaterial3D.new()
		metal.albedo_color = Color("28344d")
		plinth.material_override = metal
		add_child(plinth)
		var label := Label.new()
		label.text = ["01    OPEN", "02    LOOP", "03    MESH"][i]
		label.position = Vector2(233 + i * 407, 128)
		label.size.x = 407
		label.position.x -= 203
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.add_theme_font_size_override("font_size", 20)
		label.modulate = colors[i]
		add_child(label)
		if i < 2:
			var skirt: Skirt = [open, loop][i]
			for col in 6:
				var dir := Vector3(cos(col * PI / 3), 0, -sin(col * PI / 3))
				for row in 6:
					var rest := dir * 0.145 if row == 0 else Vector3.DOWN * 0.12 + dir * 0.033
					skirt.rig.set_bone_rest(col * 6 + row, Transform3D(Basis.IDENTITY, rest))
			skirt.driver.reset_to_pose()
			skirt.driver.wind_path = skirt.driver.get_path_to(wind)
			var surface := MeshInstance3D.new()
			surface.mesh = ImmediateMesh.new()
			materials.append(fabric(colors[i]))
			surface.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
			skirt.rig.add_child(surface)
			skirt.rig.skeleton_updated.connect(draw_skirt.bind(skirt, surface, i == 1))
		else:
			cape.material_override = fabric(colors[i])
			cape.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
			cloth.wind_path = cloth.get_path_to(wind)
	var title := Label.new()
	title.text = "CLOTH   /   M2                                   BONE NETWORKS   +   DYNAMIC SURFACES"
	title.position = Vector2(48, 34)
	title.add_theme_font_size_override("font_size", 21)
	add_child(title)
	status = Label.new()
	status.position = Vector2(48, 655)
	status.modulate = Color("b7c9e3")
	add_child(status)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--capture="):
			capture_dir = arg.trim_prefix("--capture=")

var materials: Array[ShaderMaterial] = []
var status: Label
var capture_dir := ""
var ticks := 0
var show_links := true
var show_constraints := false

func fabric(color: Color) -> ShaderMaterial:
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_disabled;
uniform vec4 dye : source_color;
uniform bool links = true;
void fragment() {
	vec2 cell = UV * 5.0;
	vec2 d = abs(fract(cell + 0.5) - 0.5) / max(fwidth(cell), vec2(0.0001));
	float line = 1.0 - smoothstep(0.1, 1.05, min(d.x, d.y));
	float seam = 1.0 - smoothstep(0.002, 0.007, abs(abs(UV.y - 0.5) - 0.468));
	float weave = 0.94 + 0.06 * cos(81.0 * UV.x + 2.0 * sin(15.0 * UV.y));
	ALBEDO = dye.rgb * weave * (0.9 - 0.38 * UV.y);
	if (links) { ALBEDO *= 1.0 - 0.45 * line; }
	ALBEDO = mix(ALBEDO, vec3(0.98,0.91,0.78), seam);
	ROUGHNESS = 0.64;
	if (!FRONT_FACING) { NORMAL = -NORMAL; ALBEDO *= 0.53; }
}
"""
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("dye", color)
	return material

func draw_skirt(skirt: Skirt, surface: MeshInstance3D, closed: bool) -> void:
	var mesh := surface.mesh as ImmediateMesh
	mesh.clear_surfaces()
	mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES, materials[1 if closed else 0])
	for col in (6 if closed else 5):
		for row in 5:
			for offset: Vector2i in [Vector2i.ZERO, Vector2i.DOWN, Vector2i.RIGHT, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
				var c := col + offset.x
				var r := row + offset.y
				var p := skirt.points[(c % 6) * 6 + r]
				mesh.surface_set_normal(Vector3(p.x,0,p.z).normalized())
				mesh.surface_set_uv(Vector2(c, r) / 5.0)
				mesh.surface_add_vertex(p)
	mesh.surface_end()
	if show_constraints:
		mesh.surface_begin(Mesh.PRIMITIVE_LINES, link_material)
		for v in skirt.driver.get_connection_lines():
			mesh.surface_add_vertex(v)
		mesh.surface_end()

var link_material := StandardMaterial3D.new()

func _unhandled_key_input(event: InputEvent) -> void:
	if checking or not event.is_pressed() or event.is_echo():
		return
	if event.keycode == KEY_W:
		wind.enabled = not wind.enabled
	if event.keycode == KEY_SPACE:
		show_links = not show_links
		for mat in [materials[0], materials[1], cape.material_override]:
			mat.set_shader_parameter("links", show_links)
	if event.keycode == KEY_L:
		show_constraints = not show_constraints
	if event.keycode == KEY_R:
		open.driver.reset_to_pose()
		loop.driver.reset_to_pose()
		cloth.reset_to_pose()

func _process(delta: float) -> void:
	if checking or not status:
		return
	ticks += 1
	elapsed += delta
	var a := 2.0 * elapsed
	for i in 3:
		var node: Node3D = [open.rig, loop.rig, cape][i]
		node.position.x = (i - 1) * 0.95 + 0.058 * sin(a)
		node.rotation.y = (-2.08 if i < 2 else -0.32) + 0.32 * sin(1.65 * a)
	open.step(delta)
	loop.step(delta)
	cloth.advance(delta)
	status.text = "W   WIND  %s                 SPACE   GRID             L   LINKS             R   RESET                           90 Hz     /     36 VERTICES PER PANEL" % ("ON " if wind.enabled else "OFF")
	if capture_dir and ticks == 40:
		show_constraints = true
	if capture_dir and ticks == 44:
		show_constraints = false
	if capture_dir and ticks in [42, 120]:
		await RenderingServer.frame_post_draw
		var image := get_viewport().get_texture().get_image()
		image.save_png(capture_dir.path_join("preview_%03d.png" % ticks))
		if ticks == 120:
			get_tree().quit()

func bone_cases() -> void:
	var skirt := Skirt.new()
	skirt.setup(self, 1)
	var rig := skirt.rig
	var driver := skirt.driver
	driver.connection_groups = PackedInt32Array([0, 0, 0, 1, 1, 1])
	driver.wind_path = driver.get_path_to(wind)
	var fork := rig.add_bone("Fork")
	rig.set_bone_parent(fork, 2)
	rig.set_bone_rest(fork, Transform3D(Basis.IDENTITY, Vector3(0.09, -0.12, 0)))
	var paths := driver.additional_chains
	paths.append_array(["B0_0", "Fork"])
	driver.additional_chains = paths
	for i in 45:
		skirt.step(DT)
		await get_tree().process_frame
	stats.bone_wind_m = skirt.points[5].z
	require(skirt.points[5].z < -0.01, "wind path relative to modifier")
	require(driver.get_connection_lines().size() == 2 * (31 + 4 * 16), "automatic layers and fork")
	require(skirt.points[fork].distance_to(skirt.points[2]) > 0.1 and skirt.points[fork].is_finite(), "fork follows carrier")
	driver.camera_culling = 2
	camera.position.x = 20
	var tip := skirt.points[5]
	skirt.step(DT)
	await get_tree().process_frame
	require(driver.get_visibility_state() == 2 and driver.get_last_steps() == 0 and tip.distance_to(skirt.points[5]) < 0.0002, "bone keep")
	camera.position.x = 0
	skirt.step(DT)
	await get_tree().process_frame
	require(driver.get_visibility_state() == 0 and tip.distance_to(skirt.points[5]) < 0.0002, "bone keep reentry")
	driver.camera_culling = 1
	camera.position.x = 20
	skirt.step(DT)
	await get_tree().process_frame
	require(driver.get_visibility_state() == 1 and absf(skirt.points[5].z) < 0.0002, "bone reset")
	camera.position.x = 0
	rig.free()

func wind_tip(driver: ClothMesh3D) -> Vector3:
	driver.reset_to_pose()
	for i in 45:
		driver.advance(DT)
	return driver.get_positions()[32]

func wind_cases() -> void:
	var target := MeshInstance3D.new()
	target.mesh = grid()
	add_child(target)
	var driver := ClothMesh3D.new()
	driver.update_clock = ClothMesh3D.CLOCK_MANUAL
	target.add_child(driver)
	driver.wind_path = driver.get_path_to(wind)
	var local := ClothWindZone3D.new()
	add_child(local)
	local.mode = ClothWindZone3D.BOX_DIRECTION
	local.box_size = Vector3(1, 1, 1)
	local.position.y = -0.3
	local.rotation.y = PI
	local.strength = 3.0
	var path := driver.get_path_to(local)
	driver.additional_wind_paths = [path, path]
	var override := wind_tip(driver)
	local.additive = true
	var mixed := wind_tip(driver)
	local.position.x = 4
	var global := wind_tip(driver)
	stats.wind_zone_z = [override.z, mixed.z, global.z]
	require(override.z > 0.02 and mixed.z < -0.02 and global.z < mixed.z, "overlapping wind priority and addition")
	local.position = Vector3(0, -0.3, -0.5)
	local.additive = false
	local.mode = ClothWindZone3D.SPHERE_RADIAL
	local.radius = 1
	local.turbulence = 0.8
	local.turbulence_seed = 15
	var radial := wind_tip(driver)
	require(radial.z > 0.01 and radial.distance_to(wind_tip(driver)) < 0.00001, "radial wind repeatability")
	local.turbulence_seed = 3
	require(wind_tip(driver).distance_to(radial) > 0.0001, "wind phase")
	local.turbulence = 0
	local.attenuation = Curve.new()
	local.attenuation.add_point(Vector2(0,0))
	local.attenuation.add_point(Vector2(1,0))
	require(absf(wind_tip(driver).z) < 0.0001, "zero radial attenuation")
	local.mode = ClothWindZone3D.SPHERE_DIRECTION
	require(wind_tip(driver).z > 0.02, "explicit sphere direction")
	local.position.x = 3
	local.mode = ClothWindZone3D.BOX_DIRECTION
	require(wind_tip(driver).z < -0.02, "outside explicit box")
	local.mode = ClothWindZone3D.GLOBAL_DIRECTION
	driver.wind_path = path
	driver.additional_wind_paths.clear()
	require(wind_tip(driver).z > 0.02, "explicit global direction")
	driver.distance_reference = path
	driver.cull_distance = 0.25
	driver.fade_ratio = 0.0
	driver.advance(DT)
	require(driver.get_visibility_state() == 3, "distance reference path")
	local.position = Vector3.ZERO
	driver.advance(DT)
	require(driver.get_visibility_state() == 0, "hard distance switch")
	local.free()
	target.free()
