extends SceneTree

func _initialize():
	run.call_deferred()

func run():
	var out = OS.get_cmdline_user_args()[0]
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	var room = load("res://Boil/Scenes/L_MainRoom/L_MainRoom.tscn").instantiate()
	root.add_child(room)
	var env = room.get_node("Lights/WorldEnvironment").environment
	var sun = room.get_node("Lights/Sun")
	var volume = room.get_node("Lights/AyionphosGIVolume")
	for lamp in room.find_children("*", "Light3D"):
		lamp.visible = lamp == sun
	for n in room.find_children("*", "GPUParticles3D"):
		n.emitting = false
	var cam = Camera3D.new()
	root.add_child(cam)
	cam.near = 0.02
	cam.fov = 45
	cam.look_at_from_position(Vector3(-0.89, 0.535, 0.48), Vector3(-1.81, 0.34, -0.204))
	cam.make_current()
	var black = StandardMaterial3D.new()
	black.albedo_color = Color.BLACK
	# Enclose only the baked field. Overlap the six slabs even at the corners.
	var shell = Node3D.new()
	room.add_child(shell)
	for axis in 3:
		for side in [-1, 1]:
			var wall = MeshInstance3D.new()
			var box = BoxMesh.new()
			var size = Vector3(1.05, 0.84, 2.35)
			var pos = Vector3(-1.71, 0.335, -0.48)
			pos[axis] += side * (size[axis] * 0.5 + 0.06)
			size[axis] = 0.14
			size[(axis + 1) % 3] += 0.34
			size[(axis + 2) % 3] += 0.34
			box.size = size
			wall.mesh = box
			wall.material_override = black
			shell.add_child(wall)
			wall.global_position = pos
	var feedback = env.ayionphos_gi_bounce_feedback
	if not env.ayionphos_gi_enabled or not env.ayionphos_gi_use_radiance_cache or feedback <= 0:
		quit(2)
		return
	for state in ["open", "sealed", "dark", "zero", "repeat"]:
		if state == "open" or state == "sealed":
			shell.visible = state == "sealed"
			volume.data = null
			volume.bake(room)
			shell.visible = false
			if not volume.data:
				quit(2)
				return
			print("BAKE ", state, " ", volume.data.get_voxel_size(), " ", hash(volume.data._get_data()))
		sun.visible = state != "dark"
		env.ayionphos_gi_bounce_feedback = 0.0 if state == "zero" else feedback
		for frame in 120:
			await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(out.path_join(state + ".png"))
		print("SHOT ", state)
	quit()
