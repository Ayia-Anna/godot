extends SceneTree

const ROOM = "res://Arts/Scenes/L_MainRoom/L_MainRoom.tscn"
const ORIGIN = Vector3(0, 1.13, 0.52)
var out: String


func _initialize():
	run.call_deferred()


func capture(mode, index):
	var img = root.get_texture().get_image()
	if img.save_png(out.path_join("%s_%02d.png" % [mode, index])) != OK:
		quit(1)


func dynamic_test(room, cam):
	var volume = room.get_node("Lights/AyionphosGIVolume")
	if not volume.has_method("inject_dynamic_meshes"):
		push_error("Dynamic voxel injection is missing")
		quit(1)
		return
	# Keep the proxy out of the depth buffer, screen traces and shadow maps.
	var proxy = MeshInstance3D.new()
	proxy.mesh = BoxMesh.new()
	proxy.mesh.size = Vector3(1.0, 0.85, 0.35)
	proxy.layers = 1 << 19
	cam.cull_mask &= ~proxy.layers
	proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	proxy.gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC
	var mat = StandardMaterial3D.new()
	mat.emission_enabled = true
	mat.emission = Color(1, 0, 0)
	proxy.material_override = mat
	room.add_child(proxy)
	proxy.position = Vector3(-0.48, 0.53, -0.93)
	for stage in ["empty", "block", "emit", "move", "clear"]:
		if stage == "move":
			proxy.position.x = 0.48
		mat.emission_energy_multiplier = 0 if stage == "block" else 64
		var meshes: Array[MeshInstance3D] = []
		if stage != "empty" and stage != "clear":
			meshes.append(proxy)
		var begin = Time.get_ticks_usec()
		volume.inject_dynamic_meshes(meshes)
		print("AY_INJECT ", stage, " ", Time.get_ticks_usec() - begin)
		for i in range(96):
			await RenderingServer.frame_post_draw
			if i in [3, 23, 95]:
				capture(stage, i)
	proxy.queue_free()


# Keep consecutive samples across six 16-frame noise cycles. Raw RGB avoids
# PNG overhead and retains outliers that disappear when the image is resized.
func capture_hold(cam, base):
	var file = FileAccess.open(out.path_join("hold.rgb"), FileAccess.WRITE)
	if not file:
		quit(1)
		return
	file.store_32(root.size.x)
	file.store_32(root.size.y)
	for i in range(-128, 216):
		var offset = max(0, min(i - 95, 119 - i))
		cam.basis = base * Basis(Vector3.UP, offset * 0.002)
		await RenderingServer.frame_post_draw
		if i >= 0:
			var img = root.get_texture().get_image()
			img.convert(Image.FORMAT_RGB8)
			file.store_buffer(img.get_data())
	file.close()


func run():
	var args = OS.get_cmdline_user_args()
	out = args[0]
	DirAccess.make_dir_recursive_absolute(out)
	var room = load(ROOM).instantiate()
	root.add_child(room)
	var cam: Camera3D = room.get_node("Camera3D")
	cam.attributes = null
	cam.fov = 70
	cam.position = ORIGIN
	cam.rotation = Vector3(-0.32, 0, 0)
	var base = cam.basis
	var env: Environment = room.get_node("Lights/WorldEnvironment").environment
	var volume = room.get_node("Lights/AyionphosGIVolume")
	if not volume.data or not volume.visible or not env.ayionphos_gi_enabled:
		push_error("Expected enabled AyionphosGI and baked room data")
		quit(1)
		return
	for n in room.find_children("*", "GPUParticles3D"):
		n.visible = false
	var vp = root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	print("AY_DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	for case in args.slice(1):
		var bench = case.begins_with("bench_")
		var mode = case.trim_prefix("bench_")
		env.ayionphos_gi_enabled = mode != "off"
		env.ayionphos_gi_mode = {"live": 0, "baked": 1}.get(mode, 2)
		env.ayionphos_gi_short_range_gi_strength = 0 if mode == "nearoff" else 0.7
		env.ayionphos_gi_max_roughness_glossy = 0 if mode == "glossoff" else 0.4
		env.ayionphos_gi_use_radiance_cache = mode != "rcoff"
		volume.visible = mode != "novolume"
		cam.position = ORIGIN
		cam.basis = base
		if mode == "relight":
			var sun = room.get_node("Lights/Sun")
			for i in range(-128, 192):
				sun.visible = i < 0 or i >= 96
				await RenderingServer.frame_post_draw
				if i >= 0 and i % 96 in [0, 3, 7, 15, 31, 63, 95]:
					capture(mode, i)
			print("AY_RESULT ", JSON.stringify([case, []]))
			continue
		if mode == "hold":
			await capture_hold(cam, base)
			print("AY_RESULT ", JSON.stringify([case, []]))
			continue
		if mode == "dynamic":
			await dynamic_test(room, cam)
			continue
		var times = []
		for i in range(-100, 120 if bench else 32):
			# Same pose on frames 7..18 and 31..20. No optical flow approximation.
			var offset = max(0, min(i - 7, 31 - i))
			if bench:
				offset = 0
			if mode == "strafe":
				cam.position.x = offset * 0.008
			else:
				cam.basis = base * Basis(Vector3.UP, offset * 0.002)
			await RenderingServer.frame_post_draw
			if i >= 0 and bench:
				times.append(RenderingServer.viewport_get_measured_render_time_gpu(vp))
			elif i >= 0:
				capture(mode, i)
		print("AY_RESULT ", JSON.stringify([case, times]))
		if mode == "hybrid":
			cam.basis = base * Basis(Vector3.UP, 1.6)
			for i in range(8):
				await RenderingServer.frame_post_draw
			cam.basis = base
			for i in range(64):
				await RenderingServer.frame_post_draw
				if i in [0, 7, 63]:
					capture("cut", i)
	quit()
