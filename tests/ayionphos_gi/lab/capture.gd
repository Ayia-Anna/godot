extends SceneTree

# Only use the local GI Lab snapshot.
const ROOM = "res://Arts/Scenes/L_MainRoom/L_MainRoom.tscn"
var out: String
var cam: Camera3D
var env: Environment
var origin: Transform3D
var fixture


func _initialize():
	run.call_deferred()


func pose(kind: String, i: int):
	cam.transform = origin
	var step = max(0, 24 - abs(i - 24))
	if kind == "slow":
		cam.basis = origin.basis * Basis(Vector3.UP, step * 0.00035)
	elif kind == "brake":
		cam.basis = origin.basis * Basis(Vector3.UP, 0.06 * pow(step / 24.0, 3))
	elif kind.begins_with("yaw"):
		cam.basis = origin.basis * Basis(Vector3.UP, step * 0.0025)
	elif kind == "slide":
		cam.position.x += step * 0.0015
	elif kind == "cut" and i >= 0 and i < 8:
		cam.basis = origin.basis * Basis(Vector3.UP, 1.65)
	elif kind == "near" and i >= 0:
		cam.position.z -= step * 0.012


func run():
	var args = Array(OS.get_cmdline_user_args()).filter(func(a): return not a.begins_with("--"))
	out = args[0]
	if args[1] == "room":
		var room = load(ROOM).instantiate()
		root.add_child(room)
		cam = room.get_node("Camera3D")
		env = room.get_node("Lights/WorldEnvironment").environment
		cam.attributes = null
		cam.position = Vector3(-0.057, 0.27, -0.995)
		cam.rotation = Vector3(-0.755, 0, 0)
		cam.fov = 70
		for n in room.find_children("*", "GPUParticles3D"):
			n.visible = false
	else:
		fixture = load("res://lab.tscn").instantiate()
		root.add_child(fixture)
		cam = fixture.cam
		env = fixture.env
	origin = cam.transform
	var gloss = env.ayionphos_gi_max_roughness_glossy
	var viewport = root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(viewport, true)
	print("LAB_DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	for scenario in args.slice(2):
		var kind = scenario.get_slice("-", 0)
		var variant = scenario.get_slice("-", 1)
		env.ayionphos_gi_enabled = variant != "off"
		env.ayionphos_gi_mode = {"live": 0, "baked": 1}.get(variant, 2)
		env.ayionphos_gi_max_roughness_glossy = 0 if variant == "nogloss" else gloss
		env.ayionphos_gi_use_radiance_cache = variant != "norc"
		if fixture:
			fixture.configure(kind)
		var file = FileAccess.open(out.path_join(scenario + ".rgb"), FileAccess.WRITE)
		if not file:
			quit(2)
			return
		var times = []
		for i in range(-112, 256 if kind == "still" else 80):
			pose(kind, i)
			if fixture:
				fixture.animate_case(kind, i)
			await RenderingServer.frame_post_draw
			if i >= -48 and i < 0:
				times.append(RenderingServer.viewport_get_measured_render_time_gpu(viewport))
			if i >= 0:
				var img = root.get_texture().get_image()
				if i == 0:
					file.store_32(img.get_width())
					file.store_32(img.get_height())
					img.save_png(out.path_join(scenario + ".png"))
				img.convert(Image.FORMAT_RGB8)
				file.store_buffer(img.get_data())
		file.close()
		print("LAB_RESULT ", JSON.stringify([scenario, times]))
	quit()

