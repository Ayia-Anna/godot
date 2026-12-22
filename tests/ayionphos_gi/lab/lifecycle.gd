extends "res://history.gd"


func run():
	var args = Array(OS.get_cmdline_user_args()).filter(func(a): return not a.begins_with("--"))
	output = args[0]
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	await load_level("lab")
	var path = output.path_join("AyionphosGIVolume_aygi.res")
	var original = volume.data._get_data()
	if ResourceSaver.save(volume.data, path) != OK:
		push_error("Cannot persist baked volume")
		quit(2)
		return
	var readback = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if not readback or readback._get_data() != original:
		push_error("Baked volume payload changed during round trip")
		quit(2)
		return
	volume.data = readback
	var a = world.proxy
	var b = a.duplicate()
	world.add_child(b)
	b.material_override = a.material_override.duplicate()
	b.material_override.emission = Color.BLUE
	b.position.x += 0.32
	var start = a.transform
	for name in args.slice(1):
		b.position.x = start.origin.x + 0.32
		b.material_override.emission = Color.BLUE
		a.transform = start
		a.visible = true
		a.material_override.emission = Color.RED
		var meshes: Array[MeshInstance3D] = []
		match name:
			"red", "red2", "green", "outside", "hidden", "scaled":
				meshes.append(a)
				if name == "green":
					a.material_override.emission = Color.GREEN
				if name == "outside":
					a.position.x = 15
				if name == "hidden":
					a.hide()
				if name == "scaled":
					a.scale = Vector3(-1.4, -1.1, -0.8)
					a.rotation.y = 0.78
			"blue", "remaining": meshes.append(b)
			"ab": meshes.assign([a,b])
			"ba": meshes.assign([b,a])
			"right", "split", "reversed", "same", "right_after", "swapped":
				b.position.x = -start.origin.x
				if name == "same":
					b.material_override.emission = Color.RED
				if name == "swapped":
					a.material_override.emission = Color.BLUE
					b.material_override.emission = Color.RED
				if name in ["right", "right_after"]:
					meshes.append(b)
				elif name == "reversed":
					meshes.assign([b,a])
				else:
					meshes.assign([a,b])
		volume.inject_dynamic_meshes(meshes)
		for i in 112:
			await RenderingServer.frame_post_draw
			if i in [0, 7, 31, 111]:
				var filename = output.path_join("%s-%03d.png" % [name,i])
				if root.get_texture().get_image().save_png(filename) != OK:
					push_error("Failed to capture " + filename)
		print("STATE ", name)
	if volume.data._get_data() != original:
		push_error("Dynamic updates modified the static bake")
	quit()

