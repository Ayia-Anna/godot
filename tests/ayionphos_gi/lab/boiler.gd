extends SceneTree

func _initialize():
	run.call_deferred()

func run():
	var out = OS.get_cmdline_user_args()[0]
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	var room = load("res://Boil/Scenes/L_MainRoom/L_MainRoom.tscn").instantiate()
	root.add_child(room)
	var cam = room.get_node("CameraStudies/C_Wide_20mm")
	cam.make_current()
	var env = room.get_node("Lights/WorldEnvironment").environment
	var boiler = room.get_node("Finished/Furniture/Boiler")
	var vol = room.get_node("Lights/AyionphosGIVolume")
	for n in room.find_children("*", "GPUParticles3D"):
		n.emitting = false
	var gloss = env.ayionphos_gi_max_roughness_glossy
	var rc = env.ayionphos_gi_use_radiance_cache
	print("MODE ", env.ayionphos_gi_mode, " ", gloss, " ", rc, " ", vol.data)
	if not vol.data or env.ayionphos_gi_mode != 2 or not rc or not env.ayionphos_gi_enabled:
		quit(2)
		return
	var home = cam.transform
	var mat = StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color.BLACK
	for k in ["base", "roll", "reverse", "repeat", "black", "nogloss", "nogloss_roll", "norc", "norc_roll", "repeat_end"]:
		cam.transform = home
		if k.ends_with("roll") or k == "reverse":
			cam.rotate_object_local(Vector3.BACK, deg_to_rad(-1.0 if k == "reverse" else 1.0))
		env.ayionphos_gi_max_roughness_glossy = 0.0 if k.begins_with("nogloss") else gloss
		env.ayionphos_gi_use_radiance_cache = false if k.begins_with("norc") else rc
		for n in boiler.find_children("*", "MeshInstance3D"):
			n.material_override = mat if k == "black" else null
		for i in 120:
			await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(out.path_join(k + ".png"))
		print("SHOT ", k)
	# Only the bake changes. Restore the visible materials before drawing each shot.
	var targets = boiler.find_children("*", "MeshInstance3D")
	var sample = ShaderMaterial.new()
	sample.shader = Shader.new()
	sample.shader.code = """
shader_type spatial;
uniform float metal;
uniform vec3 pigment;
void fragment() {
	ALBEDO = pigment;
	METALLIC = metal;
	ROUGHNESS = 0.45;
}
"""
	var reference
	for state in ["saved", "original", "black_bake", "dielectric", "metal"]:
		if state != "saved":
			if state != "original":
				sample.set_shader_parameter("metal", 1.0 if state == "metal" else 0.0)
				sample.set_shader_parameter("pigment", Vector3.ZERO if state == "black_bake" else Vector3(0.72, 0.35, 0.14))
				for part in targets:
					part.material_override = sample
			vol.data = null
			vol.bake(room)
			for part in targets:
				part.material_override = null
			if not vol.data:
				quit(2)
				return
			# Export only the unmodified rebake for review, never overwrite the fixture here.
			if state == "original" and OS.get_environment("AY_GI_EXPORT_BOILER") == "1":
				if ResourceSaver.save(vol.data, out.path_join("rebaked.res"), ResourceSaver.FLAG_COMPRESS) != OK:
					quit(2)
					return
			if state == "dielectric":
				reference = vol.data._get_data()
			if state == "metal":
				print("IDENTICAL_METAL ", reference == vol.data._get_data())
		for i in 120:
			await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(out.path_join(state + ".png"))
		print("METAL ", state)
		if state == "dielectric":
			# Same baked volume and visible materials, only the cache is disabled.
			env.ayionphos_gi_use_radiance_cache = false
			for i in 120:
				await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png(out.path_join("dielectric_norc.png"))
			print("CONTROL dielectric_norc")
			env.ayionphos_gi_use_radiance_cache = rc
		if state == "original":
			for angle in [1, -1]:
				cam.transform = home
				cam.rotate_object_local(Vector3.BACK, deg_to_rad(float(angle)))
				for i in 120:
					await RenderingServer.frame_post_draw
				root.get_texture().get_image().save_png(out.path_join("fresh%d.png" % angle))
			cam.transform = home
	quit()
