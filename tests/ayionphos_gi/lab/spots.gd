extends SceneTree

var dest: String

func _initialize():
	run.call_deferred()


func shot(name, frames):
	for i in frames:
		await RenderingServer.frame_post_draw
	if root.get_texture().get_image().save_png(dest.path_join(name + ".png")) != OK:
		push_error("Capture failed " + name)
	print("SHOT ", name)


func load_room(path):
	var room = load(path).instantiate()
	root.add_child(room)
	for dust in room.find_children("*", "GPUParticles3D"):
		dust.visible = false
	return room


func bake(room, name):
	var volume = room.get_node("Lights/AyionphosGIVolume")
	volume.data = null
	volume.bake(room)
	if not volume.data:
		push_error("Missing bake " + name)
		return
	print("BAKE ", name, " ", volume.data.get_voxel_size(), " ", hash(volume.data._get_data()))


# Independent geometry diagnostic, not a display-brightness prediction.
# Cosine-weighted hemisphere over static mesh triangles, one sun visibility test.
func geometry(room):
	var faces := PackedVector3Array()
	for obj in room.find_children("*", "MeshInstance3D"):
		if not obj.is_visible_in_tree() or not obj.mesh or obj.gi_mode != GeometryInstance3D.GI_MODE_STATIC:
			continue
		var mat = obj.get_active_material(0)
		if mat is BaseMaterial3D and mat.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA:
			continue
		faces.append_array(obj.global_transform * obj.mesh.get_faces())
	var tree := TriangleMesh.new()
	tree.create_from_faces(faces)
	return tree


func reference(tree, room, cam, key, uv):
	var surface = tree.intersect_ray(cam.global_position, cam.project_ray_normal(uv * Vector2(root.size)))
	if not surface:
		push_error("Missing geometry at " + key)
		return
	var normal: Vector3 = surface.normal
	var origin = surface.position + normal * 0.002
	var sun = room.get_node("Lights/Sun").global_basis.z
	var rotate = Basis(Quaternion(Vector3.UP, normal))
	var lit := 0
	var energy := 0.0
	for j in 256:
		var radius = sqrt((j + 0.5) / 256.0)
		var phi = j * 2.39996323
		var ray = rotate * Vector3(radius * cos(phi), sqrt(1.0 - radius * radius), radius * sin(phi))
		var hit = tree.intersect_ray(origin, ray)
		if hit and hit.normal.dot(sun) > 0 and not tree.intersect_ray(hit.position + hit.normal * 0.002, sun):
			lit += 1
			energy += hit.normal.dot(sun)
	print("GEOMETRY ", key, " ", lit, " ", energy / 256.0)


func run():
	dest = OS.get_cmdline_user_args()[0]
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	var room = load_room("res://Boil/Scenes/L_MainRoom/L_MainRoom.tscn")
	var cam = Camera3D.new()
	room.add_child(cam)
	cam.near = 0.02
	cam.make_current()
	var caps = []
	var paper = []
	for obj in room.get_node("Finished").find_children("*", "MeshInstance3D"):
		var path = str(obj.get_path())
		if "/ChartQuiver/Chart" in path:
			paper.append(obj)
		if "/Herbarium/Tincture" in path and obj.gi_mode == GeometryInstance3D.GI_MODE_STATIC:
			if obj.get_active_material(0).resource_path.ends_with("/Frost.tres"):
				caps.append(obj)
	if caps.size() != 2 or paper.size() != 4:
		push_error("Missing Frost or chart surfaces")
		quit(2)
		return
	var black := StandardMaterial3D.new()
	black.albedo_color = Color.BLACK
	# Leave the camera materials intact. Only the baked field varies.
	var frost = caps[0].get_active_material(0)
	var muted = frost.duplicate()
	var shader := Shader.new()
	shader.code = frost.shader.code.replace("+ fluid;", "+ fluid;\n EMISSION = vec3(0.0);")
	if shader.code == frost.shader.code:
		push_error("Frost control failed")
		quit(2)
		return
	muted.shader = shader
	for prop in frost.shader.get_shader_uniform_list():
		muted.set_shader_parameter(prop.name, frost.get_shader_parameter(prop.name))
	for state in ["original", "muted", "paper"]:
		var saved = {}
		if state == "muted":
			for obj in caps:
				saved[obj] = obj.get_surface_override_material(0)
				obj.set_surface_override_material(0, muted)
		if state == "paper":
			for obj in paper:
				saved[obj] = obj.material_override
				obj.material_override = black
		bake(room, state)
		for obj in saved:
			if state == "muted":
				obj.set_surface_override_material(0, saved[obj])
			else:
				obj.material_override = saved[obj]
		if state != "paper":
			cam.fov = 57
			cam.look_at_from_position(Vector3(1.06, 1.31, 1.83), Vector3(1.15, 0.89, 2.73))
			await shot("bottle-" + state, 120)
		if state != "muted":
			cam.fov = 54
			cam.look_at_from_position(Vector3(-0.22, 1.33, 0.31), Vector3(-1.5, 0.93, -2.22))
			await shot("chart-" + state, 120)
			if state == "original":
				reference(geometry(room), room, cam, "paper", Vector2(538, 378) / Vector2(1152, 648))
	room.queue_free()
	await process_frame

	room = load_room("res://Arts/Scenes/L_MainRoom/L_MainRoom.tscn")
	cam = room.get_node("Camera3D")
	cam.attributes = null
	cam.fov = 70
	cam.make_current()
	var env = room.get_node("Lights/WorldEnvironment").environment
	var feedback = env.ayionphos_gi_bounce_feedback
	bake(room, "whitebox")
	var tree = geometry(room)
	for view in ["cabinet", "bed"]:
		if view == "cabinet":
			env.ayionphos_gi_mode = 2
			cam.position = Vector3(0, 1.13, 0.52)
			cam.rotation = Vector3(-0.32, 0, 0)
		else:
			env.ayionphos_gi_mode = 1
			cam.position = Vector3(-1.46, 1.27, -0.78)
			cam.rotation = Vector3(0.172, 16.212, 0)
			cam.basis = cam.basis * Basis(Vector3.UP, 0.775)
		var pixel = Vector2(925, 39) if view == "cabinet" else Vector2(495, 509)
		reference(tree, room, cam, view, pixel / Vector2(960, 540))
		for state in ["original", "zero"]:
			env.ayionphos_gi_bounce_feedback = feedback if state == "original" else 0.0
			await shot(view + "-" + state, 128)
	quit()
