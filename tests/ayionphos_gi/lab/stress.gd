extends "res://history.gd"

# Capture compact temporal sequences without replacing full-resolution keyframes.
func record(label: String, n: int, action: Callable):
	var stream = FileAccess.open(output.path_join(label + ".rgb"), FileAccess.WRITE)
	for i in n:
		action.call(i)
		await RenderingServer.frame_post_draw
		var im = root.get_texture().get_image()
		if i in [0, 1, 7, 15, 31, 63, n-1, n/2]:
			im.save_png(output.path_join("%s-%03d.png" % [label, i]))
		im.convert(Image.FORMAT_RGB8)
		im.resize(192,108,Image.INTERPOLATE_BILINEAR)
		stream.store_buffer(im.get_data())
	stream.close()
	print("SEQ ", label, " ", n)


func run():
	output = OS.get_cmdline_user_args()[0]
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	await load_level("lab")
	setup("hybrid")
	var empty: Array[MeshInstance3D] = []
	var proxy = world.proxy
	var meshes: Array[MeshInstance3D] = [proxy]
	var start = proxy.transform
	await wait_frames(128)
	await record("motion", 420, func(i):
		if i < 300:
			proxy.position.x = start.origin.x + 1.4 * sin(2.0*PI*i/100)
			proxy.rotation.y = 0.36*sin(2.0*PI*i/50)
		else:
			proxy.transform = start
		volume.inject_dynamic_meshes(meshes))
	await record("remove", 96, func(i):
		if i == 0:
			volume.inject_dynamic_meshes(empty))
	await record("toggle",192,func(i):
		env.ayionphos_gi_use_radiance_cache = i < 48 or i >= 96)
	await record("scale",192,func(i):
		if i in [0,48,96,144]:
			root.scaling_3d_scale = [1.0,0.731,0.85,1.0][i/48])
	await record("flags", 240, func(i):
		if i%48 == 0:
			proxy.cast_shadow = (i/48)%2
			proxy.material_override.emission_energy_multiplier = 40 if i in [96,144] else 0
			volume.inject_dynamic_meshes(empty if i==192 else meshes))
	proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	proxy.material_override.emission_energy_multiplier = 40
	var mem = []
	var original_mesh = proxy.mesh
	await record("churn",128,func(i):
		if i % 4 == 0:
			proxy.mesh = original_mesh.duplicate()
		proxy.mesh.size = Vector3(0.82 + (i%2)*0.06,0.76,0.36)
		proxy.scale = Vector3.ONE*(0.9+0.4*sin(i*0.13))
		proxy.position.x = -1.2 if i%16 < 8 else 1.2
		volume.inject_dynamic_meshes(meshes)
		if i%16 == 15:
			mem.append([Performance.get_monitor(Performance.OBJECT_COUNT), OS.get_static_memory_usage()]))
	print("MEMORY ", JSON.stringify(mem))
	proxy.mesh = original_mesh
	proxy.transform = start
	volume.inject_dynamic_meshes(empty)
	for spec in [[0.04,0.0,0.0],[0.08,0.05,0.0],[0.16,-0.05,0.32]]:
		var divider = world.get_node("Divider")
		divider.mesh.size.x = spec[0]
		divider.position.x = spec[1]
		divider.rotation.y = spec[2]
		volume.bake(world)
		setup("baked")
		await wait_frames(96)
		proxy.position = Vector3(-0.59,1.3,-1.78)
		proxy.material_override.emission_energy_multiplier = 4.0
		await record("wall%d" % roundi(spec[0]*100),128,func(i):
			if i==0 or i==64:
				volume.inject_dynamic_meshes(empty if i==0 else meshes))
		volume.inject_dynamic_meshes(empty)
	await load_level("gallery")
	setup("baked")
	# Hidden from the main view, facing the mirror. The mirror ROI is compared
	# separately from the diffuse part of the scene.
	var strip = world.floating_orb
	strip.visible = true
	strip.layers = 1 << 19
	strip.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	cam.cull_mask &= ~strip.layers
	strip.mesh = BoxMesh.new()
	strip.mesh.size = Vector3(0.18,2.0,1.6)
	strip.position = Vector3(1.85,1.6,1.1)
	strip.material_override = world._make_mat(Color.BLACK,1.0,0.0,Color.GREEN,8.0)
	var light_meshes: Array[MeshInstance3D] = [strip]
	env.ayionphos_gi_bounce_feedback = 0.0
	for label in ["mirror", "matte"]:
		env.ayionphos_gi_max_roughness_glossy = defaults["ayionphos_gi_max_roughness_glossy"] if label=="mirror" else 0
		await wait_frames(192)
		await record(label,192,func(i):
			if i in [0,48,112]:
				volume.inject_dynamic_meshes(light_meshes if i==48 else empty))
	await load_level("room")
	setup("hybrid")
	await wait_frames(96)
	var center = volume.global_position
	var half = volume.size.x * 0.5
	await record("boundary",128,func(i):
		cam.global_position = center + Vector3(half + 1.5*sin(2*PI*i/128),0,0.4)
		cam.look_at(center))
	# Move the first two proxies symmetrically while changing the number of
	# stationary sources. All emitters stay hidden from the main camera.
	await load_level("lab")
	setup("hybrid")
	var sources: Array[MeshInstance3D] = [world.proxy]
	for j in 3:
		var emitter = world.proxy.duplicate()
		emitter.material_override = world.proxy.material_override.duplicate()
		emitter.material_override.emission = [Color.BLUE, Color.GREEN, Color.YELLOW][j]
		emitter.position = [Vector3(1.05, 0.43, 1.0), Vector3(-1.05, 1.65, 1.0), Vector3(1.05, 1.65, 1.0)][j]
		world.add_child(emitter)
		sources.append(emitter)
	for count in [2, 3, 4]:
		var active: Array[MeshInstance3D] = []
		active.assign(sources.slice(0, count))
		volume.inject_dynamic_meshes(active)
		await wait_frames(128)
		await record("multi%d" % count, 240, func(i):
			var offset = 0.35 * sin(TAU * i / 60.0) if i < 120 else 0.0
			active[0].position.x = -1.05 + offset
			active[1].position.x = 1.05 - offset
			volume.inject_dynamic_meshes(active))
	quit()
