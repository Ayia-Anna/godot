extends "res://perf.gd"

# Keep the perf suite's geometry, motion, lighting and 96-frame warm-up.
# Each proxy owns its mesh and material. Only the shader program is shared.
const MODES := ["builtin", "cached", "realtime", "animated"]
const ORDER := [[0, 1, 3, 2], [1, 2, 0, 3], [2, 3, 1, 0], [3, 0, 2, 1]]
const COUNTS := [1, 10, 50]
const FRAMES := 360
const HZ := 15


func run():
	var vp := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	await load_level("lab")
	setup("hybrid")
	prepare_boxes()
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
uniform float power;
uniform float amplitude;
void fragment() {
	ALBEDO = vec3(0.0);
	EMISSION = vec3(power + amplitude * sin(TIME * 3.0), 0.0, 0.0);
}
"""
	var standard: Array[StandardMaterial3D] = []
	var custom: Array[ShaderMaterial] = []
	for item in boxes:
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color.BLACK
		mat.emission_enabled = true
		mat.emission = Color.RED
		mat.emission_energy_multiplier = 40.0
		standard.append(mat)
		var sm := ShaderMaterial.new()
		sm.shader = shader
		sm.set_shader_parameter("power", 40.0)
		custom.append(sm)

	var empty: Array[MeshInstance3D] = []
	for turn in ORDER.size():
		for j in COUNTS.size():
			var count: int = COUNTS[(j + turn) % COUNTS.size()]
			var active: Array[MeshInstance3D] = []
			active.assign(boxes.slice(0, count))
			for mode_index in ORDER[turn]:
				var mode: String = MODES[mode_index]
				volume.inject_dynamic_meshes(empty)
				for k in count:
					if mode == "builtin":
						active[k].material_override = standard[k]
					else:
						custom[k].set_shader_parameter("amplitude", 8.0 if mode == "animated" else 0.0)
						active[k].material_override = custom[k]
						var policy := AyionphosGIVolume.DYNAMIC_MATERIAL_CACHED if mode == "cached" else AyionphosGIVolume.DYNAMIC_MATERIAL_REALTIME
						volume.set_dynamic_material_update(custom[k], policy, HZ)

				var samples := []
				var before: Dictionary
				var previous := 0
				for i in range(-96, FRAMES):
					if i == 0:
						before = volume.get_dynamic_material_stats()
						previous = Time.get_ticks_usec()
					for item in active:
						item.rotation.y = i * 0.03
						item.position.y = 0.55 + 0.2 * sin(i * 0.13)
					var start := Time.get_ticks_usec()
					volume.inject_dynamic_meshes(active)
					var elapsed := Time.get_ticks_usec() - start
					await RenderingServer.frame_post_draw
					var now := Time.get_ticks_usec()
					if i >= 0:
						samples.append([now - previous, elapsed,
							RenderingServer.viewport_get_measured_render_time_gpu(vp)])
					previous = now
				print("MATERIAL ", JSON.stringify([turn, count, mode, before,
					volume.get_dynamic_material_stats(), samples]))
	volume.inject_dynamic_meshes(empty)
	quit()
