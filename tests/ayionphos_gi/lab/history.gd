extends SceneTree

const ROOM = "res://Arts/Scenes/L_MainRoom/L_MainRoom.tscn"
var world
var cam: Camera3D
var env: Environment
var volume: AyionphosGIVolume
var output: String
var source = ""
var home: Transform3D
var defaults: Dictionary
var file: FileAccess
var count = 0


func _initialize():
	run.call_deferred()


func load_level(level):
	if source == level:
		return
	if world:
		world.queue_free()
		await process_frame
	source = level
	world = load(ROOM if level == "room" else "res://" + level + ".tscn").instantiate()
	root.add_child(world)
	if level == "room":
		cam = world.get_node("Camera3D")
		env = world.get_node("Lights/WorldEnvironment").environment
		volume = world.get_node("Lights/AyionphosGIVolume")
		cam.attributes = null
		cam.fov = 70
		cam.position = Vector3(-1.46, 1.27, -0.78)
		cam.rotation = Vector3(0.172, 16.212, 0)
		for n in world.find_children("*", "GPUParticles3D"):
			n.visible = false
	else:
		cam = world.cam
		env = world.env
		volume = world.gi_volume if level == "gallery" else world.volume
	if not volume.data:
		push_error("Missing baked field in " + level)
		quit(2)
		return
	home = cam.transform
	defaults = {}
	for key in ["ayionphos_gi_max_roughness_glossy", "ayionphos_gi_short_range_gi_strength",
			"ayionphos_gi_bounce_feedback", "ayionphos_gi_short_range_ao_strength", "background_intensity"]:
		defaults[key] = env.get(key)


func setup(mode):
	cam.transform = home
	for key in defaults:
		env.set(key, defaults[key])
	root.use_taa = mode == "taa"
	volume.visible = mode not in ["live", "dark", "novolume"]
	env.ayionphos_gi_enabled = mode != "off"
	env.ayionphos_gi_mode = {"live": 0, "dark": 0, "baked": 1, "nocache": 1}.get(mode, 2)
	env.ayionphos_gi_use_radiance_cache = mode not in ["nocache", "norc"]
	match mode:
		"dark": env.background_intensity = 0
		"nogloss": env.ayionphos_gi_max_roughness_glossy = 0
		"nearoff": env.ayionphos_gi_short_range_gi_strength = 0
		"aooff": env.ayionphos_gi_short_range_ao_strength = 0
		"single": env.ayionphos_gi_bounce_feedback = 0


func wait_frames(n):
	for i in n:
		await RenderingServer.frame_post_draw


func sample():
	var img = root.get_texture().get_image()
	img.convert(Image.FORMAT_RGB8)
	file.store_buffer(img.get_data())
	count += 1


func wall(name):
	var rows = []
	var zs = [-2.03, -2.03 if "-fixed-" in name else -1.97, -2.03, -3.0, 2.0, -3.0, -2.03, -2.03, -1.97, -2.03]
	for i in 73:
		zs.append(-2.27 + i * 0.06)
	for i in zs.size():
		cam.position = Vector3(0.25, 2.25, zs[i])
		cam.look_at(Vector3(0.25, 2.25, 4.975))
		await wait_frames(150 if i <= 10 else 35)
		var img = root.get_texture().get_image()
		var row = []
		for y in 11:
			for x in 15:
				var p = Vector2i(cam.unproject_position(Vector3(-1.65 + x * 0.25, 1.85 + y * 0.14, 4.974)))
				var c = img.get_pixelv(p)
				row.append_array([c.r8, c.g8, c.b8])
		rows.append(row)
		if i < 10:
			sample()
	var table = FileAccess.open(output.path_join(name + ".json"), FileAccess.WRITE)
	table.store_string(JSON.stringify(rows))
	table.close()


func history(name, kind):
	file = FileAccess.open(output.path_join(name + ".rgb"), FileAccess.WRITE)
	count = 0
	if kind in ["wall", "fixed"]:
		await wall(name)
	else:
		if kind == "roof":
			cam.rotation.x = 1.24
		if kind == "wide":
			cam.position = Vector3(0, 1.13, 0.52)
			cam.rotation = Vector3(-0.32, 0, 0)
		var start = cam.transform
		await wait_frames(128)
		if kind in ["still", "wide"]:
			for i in 192:
				await wait_frames(1)
				sample()
		else:
			sample()
			for i in range(1, 49):
				var t = min(i, 48-i) / 24.0
				var axis = Vector3.RIGHT if kind == "roof" else Vector3.UP
				var angle = {"mirror": 0.32, "roof": -1.05}.get(kind, 1.55)
				cam.basis = start.basis * Basis(axis, t * angle)
				await wait_frames(1)
				sample()
			cam.basis = start.basis * Basis(Vector3.UP, 1.65)
			await wait_frames(12)
			cam.transform = start
			for i in 64:
				await wait_frames(1)
				if i in [0, 1, 3, 7, 15, 31, 63]:
					sample()
	file.close()
	print("CHECK ", name, " ", count)


func run():
	var args = Array(OS.get_cmdline_user_args()).filter(func(a): return not a.begins_with("--"))
	output = args[0]
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	for name in args.slice(1):
		var parts = name.split("-")
		await load_level(parts[0])
		setup(parts[2])
		await history(name, parts[1])
	quit()
