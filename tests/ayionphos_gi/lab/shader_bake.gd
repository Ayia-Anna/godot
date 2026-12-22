extends RefCounted

# Three sRGB layers plus a linear blend mask. Each quadrant has a distinct
# reference computed from the quantized input bytes, independently of the GPU.
const LAYERS = [
	[0x924468ff, 0x408090ff, 0x42d090ff, 0xd08020ff],
	[0x32b480ff, 0xc05040ff, 0x8030c0ff, 0x58b088ff],
	[0x7090a0ff, 0x908060ff, 0xb09070ff, 0x506090ff],
	[0x204000ff, 0x804000ff, 0xc09000ff, 0x60d000ff],
]


static func layered() -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = Shader.new()
	mat.shader.code = """
shader_type spatial;
uniform sampler2D base_map : source_color, filter_nearest;
uniform sampler2D paint_map : source_color, filter_nearest;
uniform sampler2D detail_map : source_color, filter_nearest;
uniform sampler2D blend_map : filter_nearest;
uniform float power = 0.0;
void fragment() {
	vec2 weights = texture(blend_map, UV).rg;
	vec3 base = texture(base_map, UV).rgb;
	vec3 paint = texture(paint_map, vec2(1.0 - UV.x, UV.y)).rgb;
	vec3 detail = texture(detail_map, UV.yx).rgb;
	vec3 mixed = mix(base, paint, smoothstep(0.0, 1.0, weights.r));
	ALBEDO = mixed * mix(vec3(1.0), detail, weights.g);
	EMISSION = vec3(power, 0.0, 0.0);
}
"""
	for i in LAYERS.size():
		var image := Image.create(2, 2, false, Image.FORMAT_RGBA8)
		for j in 4:
			image.set_pixel(j % 2, j >> 1, Color.hex(LAYERS[i][j]))
		mat.set_shader_parameter(["base_map", "paint_map", "detail_map", "blend_map"][i],
				ImageTexture.create_from_image(image))
	return mat


static func check_layers(payload: Dictionary) -> bool:
	var raw: PackedByteArray = payload.surface_voxels_zstd.decompress(
			payload.surface_voxels_size, FileAccess.COMPRESSION_ZSTD)
	var seen := {}
	for offset in range(0, raw.size(), 48):
		var xyz := raw.decode_u32(offset)
		var x := xyz & 1023
		var y := (xyz >> 10) & 1023
		if x not in [7, 12] or y not in [7, 12]:
			continue
		var i := int(x == 12) + 2 * int(y == 7)
		var a := Color.hex(LAYERS[0][i]).srgb_to_linear()
		var b := Color.hex(LAYERS[1][i ^ 1]).srgb_to_linear()
		var c := Color.hex(LAYERS[2][[0, 2, 1, 3][i]]).srgb_to_linear()
		var mask := Color.hex(LAYERS[3][i])
		var expected := a.lerp(b, smoothstep(0, 1, mask.r)) * Color.WHITE.lerp(c, mask.g)
		var rgb := raw.decode_u32(offset + 24)
		for channel in 3:
			var actual := (rgb >> (8 * channel)) & 255
			if abs(actual - roundi(expected[channel] * 255)) > 2:
				print("Layer mismatch ", i, " channel ", channel, " got ", actual, " expected ", expected)
				return false
		seen[i] = true
	return seen.size() == 4


static func check_surfaces(probe, fixture, mesh) -> bool:
	var graph := VisualShader.new()
	var color := VisualShaderNodeVec3Constant.new()
	color.constant = Vector3(0, 1, 0)
	graph.add_node(VisualShader.TYPE_FRAGMENT, color, Vector2.ZERO, 2)
	if graph.connect_nodes(VisualShader.TYPE_FRAGMENT, 2, 0, 0, 0) != OK:
		return false
	var visual := ShaderMaterial.new()
	visual.shader = graph
	var standard := StandardMaterial3D.new()
	standard.albedo_color = Color.RED
	var multi := ArrayMesh.new()
	for x in [-0.5, 0.5]:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(x - 0.25, -0.25, 0),
				Vector3(x, 0.25, 0), Vector3(x + 0.25, -0.25, 0)])
		multi.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		multi.surface_set_material(multi.get_surface_count() - 1, standard)
	mesh.mesh = multi
	mesh.material_override = null
	mesh.set_surface_override_material(1, visual)
	probe.data = null
	probe.bake(fixture)
	if not probe.data:
		return false
	var mixed = probe.data._get_data()
	var green := StandardMaterial3D.new()
	green.albedo_color = Color.GREEN
	mesh.set_surface_override_material(1, green)
	probe.data = null
	probe.bake(fixture)
	if not probe.data or probe.data._get_data() != mixed:
		return false
	mesh.material_override = standard
	probe.bake(fixture)
	return probe.data != null and probe.data._get_data() != mixed


static func sample_memory() -> Array:
	var rd := RenderingServer.get_rendering_device()
	return [Performance.get_monitor(Performance.OBJECT_COUNT), OS.get_static_memory_usage(),
			rd.get_memory_usage(RenderingDevice.MEMORY_TOTAL), rd.get_memory_usage(RenderingDevice.MEMORY_BUFFERS),
			rd.get_memory_usage(RenderingDevice.MEMORY_TEXTURES)]


static func benchmark(lab, probe, fixture, mesh):
	var plane := QuadMesh.new()
	plane.subdivide_width = 128
	plane.subdivide_depth = 64
	mesh.mesh = plane
	for kind in ["standard", "shader", "idle"]:
		if kind != "idle":
			mesh.material_override = layered() if kind == "shader" else StandardMaterial3D.new()
		await lab.wait_frames(12)
		print("BAKE_BEGIN ", kind)
		var before := sample_memory()
		var samples := []
		for i in 32:
			if kind == "shader":
				mesh.material_override.set_shader_parameter("power", float(i % 2))
			var elapsed := 0
			if kind != "idle":
				probe.data = null
				var start := Time.get_ticks_usec()
				probe.bake(fixture)
				elapsed = Time.get_ticks_usec() - start
				if not probe.data:
					return false
			var immediate := sample_memory()
			await lab.wait_frames(8)
			samples.append([elapsed, immediate, sample_memory()])
		print("BAKE_COST ", JSON.stringify([kind, before, samples]))
	return true


static func capture_receivers(lab):
	lab.setup("baked")
	var panel = lab.world.panel
	panel.layers = 1 << 19
	panel.position = Vector3(-0.65, 1.5, -1.75)
	panel.mesh.size = Vector3(0.65, 1.1, 0.3)
	var mat := layered()
	for state in ["dark", "custom", "standard", "clear"]:
		if state == "standard":
			var standard := StandardMaterial3D.new()
			standard.albedo_color = Color.BLACK
			standard.emission_enabled = true
			standard.emission = Color.RED
			standard.emission_energy_multiplier = 6
			panel.material_override = standard
		else:
			panel.material_override = mat
			mat.set_shader_parameter("power", 6.0 if state == "custom" else 0.0)
		lab.volume.data = null
		lab.volume.bake(lab.world)
		if not lab.volume.data:
			return false
		await lab.wait_frames(144)
		var image = lab.root.get_texture().get_image()
		if image.save_png(lab.output.path_join("receiver-" + state + ".png")) != OK:
			return false
	return true
