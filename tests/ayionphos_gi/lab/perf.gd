extends "res://history.gd"

# No texture readbacks during timing. Each round visits all tests in a rotated order.
var boxes: Array[MeshInstance3D] = []


func prepare_boxes():
	if not boxes.is_empty() and is_instance_valid(boxes[0]):
		return
	boxes.clear()
	for i in 50:
		var item = world.proxy.duplicate()
		item.mesh = BoxMesh.new()
		item.mesh.size = Vector3(0.32, 0.5, 0.25)
		item.position = Vector3((i%10 - 4.5)*0.52, 0.45, (i/10 - 2)*0.72)
		world.add_child(item)
		boxes.append(item)


func run():
	var args = Array(OS.get_cmdline_user_args()).filter(func(a): return not a.begins_with("--"))
	output = args[0]
	var vp = root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	var cases = args.slice(1)
	for turn in 3:
		for j in cases.size():
			var name = cases[(j + turn * 7) % cases.size()]
			var parts = name.split("-")
			await load_level(parts[0])
			setup(parts[2])
			var kind = parts[1]
			var active: Array[MeshInstance3D] = []
			if source == "lab":
				prepare_boxes()
				active.assign(boxes.slice(0, int(kind.trim_prefix("inject"))))
				volume.inject_dynamic_meshes(active)
			if source == "room":
				cam.position = Vector3(0, 1.13, 0.52)
				cam.rotation = Vector3(-0.32, 0, 0)
			var base = cam.transform
			var samples = []
			var previous = Time.get_ticks_usec()
			for i in range(-96, 120):
				var cpu = 0
				match kind:
					"pan": cam.basis = base.basis * Basis(Vector3.UP, 0.55*sin(i*PI/60))
					"cut": cam.basis = base.basis * Basis(Vector3.UP, 1.65 if i%24 >= 12 else 0.0)
					"toggle": env.ayionphos_gi_enabled = i%24 < 12
				if kind.begins_with("inject"):
					for item in active:
						item.rotation.y = i * 0.03
						item.position.y = 0.55 + 0.2 * sin(i * 0.13)
					var start = Time.get_ticks_usec()
					volume.inject_dynamic_meshes(active)
					cpu = Time.get_ticks_usec() - start
				await RenderingServer.frame_post_draw
				var now = Time.get_ticks_usec()
				if i >= 0:
					samples.append([RenderingServer.viewport_get_measured_render_time_gpu(vp),
						RenderingServer.viewport_get_measured_render_time_cpu(vp), cpu, now - previous])
				previous = now
			var memory = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)
			print("PERF ", JSON.stringify([name, turn, memory, samples]))
	quit()
