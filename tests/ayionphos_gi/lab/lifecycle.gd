extends "res://history.gd"

const BakeTests = preload("res://shader_bake.gd")


# Only the first and last triangles lie inside the volume. The dense version
# forces a second 1024 x 1024 capture at the minimum 8 x 8 tile size.
func chart_mesh(dense: bool) -> ArrayMesh:
	var vertices := PackedVector3Array()
	var colors := PackedColorArray()
	for x in ([-0.5, 4.0, 0.5] if dense else [-0.5, 0.5]):
		var center := Vector3(x, 0, 0)
		for offset in [Vector3(-0.25, -0.25, 0), Vector3(0, 0.25, 0), Vector3(0.25, -0.25, 0)]:
			vertices.append(center + offset)
			colors.append(Color.RED if x < 0 else Color.GREEN)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_COLOR] = colors
	if dense:
		var indices := PackedInt32Array()
		indices.resize(16385 * 3)
		for i in indices.size():
			indices[i] = 3 + i % 3
		for i in 3:
			indices[i] = i
			indices[16384 * 3 + i] = 6 + i
		arrays[Mesh.ARRAY_INDEX] = indices
	var result := ArrayMesh.new()
	result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return result


func check_shader_bake() -> bool:
	var fixture := Node3D.new()
	root.add_child(fixture)
	var probe := AyionphosGIVolume.new()
	probe.size = Vector3.ONE * 2.0
	probe.voxel_size = 0.1
	fixture.add_child(probe)
	var mesh := MeshInstance3D.new()
	mesh.mesh = BoxMesh.new()
	mesh.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	fixture.add_child(mesh)
	var standard := StandardMaterial3D.new()
	standard.albedo_color = Color.RED
	standard.emission_enabled = true
	standard.emission = Color.BLUE
	standard.emission_energy_multiplier = 4.0
	mesh.material_override = standard
	probe.bake(fixture)
	var expected = probe.data._get_data()
	var custom := ShaderMaterial.new()
	custom.shader = Shader.new()
	custom.shader.code = """
shader_type spatial;
uniform float power;
uniform float metal;
void fragment() {
	ALBEDO = vec3(1.0, 0.0, 0.0);
	METALLIC = metal;
	EMISSION = vec3(0.0, 0.0, power);
}
"""
	custom.set_shader_parameter("power", 4.0)
	mesh.material_override = custom
	probe.data = null
	probe.bake(fixture)
	var matches = probe.data != null and probe.data._get_data() == expected
	print("Shader bake matches red StandardMaterial3D with blue HDR emission: ", matches)
	# Pure metal must still occlude and emit exactly like the same black emitter.
	var black := standard.duplicate() as StandardMaterial3D
	black.albedo_color = Color.BLACK
	mesh.material_override = black
	probe.bake(fixture)
	var black_data = probe.data._get_data()
	var metal_ok = black_data != expected
	var mask := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	mask.fill(Color.BLUE)
	var tex := ImageTexture.create_from_image(mask)
	var mapped := standard.duplicate() as StandardMaterial3D
	mapped.metallic = 1.0
	mapped.metallic_texture = tex
	mapped.metallic_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_BLUE
	var orm := ORMMaterial3D.new()
	orm.orm_texture = tex
	orm.albedo_color = Color.RED
	orm.emission_enabled = true
	orm.emission = Color.BLUE
	orm.emission_energy_multiplier = 4.0
	standard.metallic = 1.0
	custom.set_shader_parameter("metal", 1.0)
	for material in [standard, mapped, orm, custom]:
		mesh.material_override = material
		probe.data = null
		probe.bake(fixture)
		if not probe.data or probe.data._get_data() != black_data:
			print("Metal diffuse or emission mismatch: ", material.get_class())
			metal_ok = false
	print("Metal bake preserves geometry and HDR emission: ", metal_ok)
	standard.metallic = 0.0
	custom.set_shader_parameter("metal", 0.0)
	mesh.material_override = custom
	# No frame boundary or material replacement between parameter writes and bake.
	custom.set_shader_parameter("power", 0.0)
	probe.bake(fixture)
	var dark = probe.data._get_data()
	custom.set_shader_parameter("power", 4.0)
	probe.bake(fixture)
	var restored = probe.data._get_data() == expected
	standard.emission_enabled = false
	mesh.material_override = standard
	probe.bake(fixture)
	var uniforms_ok = restored and dark != expected and dark == probe.data._get_data()
	print("Shader bake immediate uniform update: ", uniforms_ok)
	mesh.material_override = custom
	mesh.mesh = QuadMesh.new()
	var image := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	image.set_pixel(0, 0, Color.RED)
	image.set_pixel(1, 0, Color.GREEN)
	image.set_pixel(0, 1, Color.BLUE)
	image.set_pixel(1, 1, Color.TRANSPARENT)
	custom.shader.code = """
shader_type spatial;
uniform sampler2D pattern : filter_nearest;
void fragment() {
	vec4 texel = texture(pattern, UV);
	ALBEDO = texel.rgb;
	ALPHA = texel.a;
}
"""
	custom.set_shader_parameter("pattern", ImageTexture.create_from_image(image))
	probe.data = null
	probe.bake(fixture)
	var pattern_ok := probe.data != null and check_pattern(probe.data._get_data())
	print("Shader bake preserves UV orientation and alpha cutout: ", pattern_ok)
	image.fill(Color.TRANSPARENT)
	custom.set_shader_parameter("pattern", ImageTexture.create_from_image(image))
	probe.bake(fixture)
	var cleared := probe.data == null
	print("Fully transparent rebake clears previous geometry: ", cleared)
	# A clipped mesh must not clear its opaque neighbor, even with HDR emission.
	var neighbor := MeshInstance3D.new()
	neighbor.mesh = BoxMesh.new()
	neighbor.material_override = standard
	neighbor.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	fixture.add_child(neighbor)
	custom.shader.code = """
shader_type spatial;
uniform float coverage;
void fragment() {
	ALBEDO = vec3(0.0, 1.0, 0.0);
	EMISSION = vec3(8.0);
	ALPHA = coverage;
}
"""
	custom.set_shader_parameter("coverage", 0.49)
	probe.bake(fixture)
	var mixed_ok = probe.data != null and probe.data._get_data() == dark
	neighbor.free()
	custom.set_shader_parameter("coverage", 0.51)
	probe.data = null
	probe.bake(fixture)
	mixed_ok = mixed_ok and probe.data != null
	print("Shader bake mixed alpha coverage: ", mixed_ok)
	custom.shader.code = """
shader_type spatial;
void fragment() { ALBEDO = COLOR.rgb; }
"""
	mesh.mesh = chart_mesh(false)
	probe.data = null
	probe.bake(fixture)
	var small = probe.data._get_data()
	var voxels: PackedByteArray = small.surface_voxels_zstd.decompress(
			small.surface_voxels_size, FileAccess.COMPRESSION_ZSTD)
	var seen := {}
	for offset in range(0, voxels.size(), 48):
		seen[voxels.decode_u32(offset + 24)] = true
	mesh.mesh = chart_mesh(true)
	probe.data = null
	probe.bake(fixture)
	var batches_ok = seen.has(0xff) and seen.has(0xff00) and probe.data != null and probe.data._get_data() == small
	print("Shader bake indexed atlas rollover: ", batches_ok)
	mesh.mesh = QuadMesh.new()
	mesh.material_override = BakeTests.layered()
	probe.data = null
	probe.bake(fixture)
	var layers_ok := probe.data != null and BakeTests.check_layers(probe.data._get_data())
	print("Layered linear albedo: ", layers_ok)
	var surfaces_ok := BakeTests.check_surfaces(probe, fixture, mesh)
	print("Mixed VisualShader surfaces: ", surfaces_ok)
	var alpha_ok := BakeTests.check_transparency(probe, fixture, mesh)
	var cost_ok = await BakeTests.benchmark(self, probe, fixture, mesh)
	fixture.free()
	return matches and metal_ok and pattern_ok and cleared and uniforms_ok and mixed_ok and batches_ok and layers_ok and surfaces_ok and alpha_ok and cost_ok


func check_pattern(payload: Dictionary) -> bool:
	# SurfaceVoxelGPU stores packed XYZ at byte 0 and the +Z face RGB at byte 24.
	var voxels: PackedByteArray = payload.surface_voxels_zstd.decompress(
			payload.surface_voxels_size, FileAccess.COMPRESSION_ZSTD)
	var colors := {}
	for offset in range(0, voxels.size(), 48):
		var xyz := voxels.decode_u32(offset)
		var xy := Vector2i(xyz & 1023, (xyz >> 10) & 1023)
		colors[xy] = voxels.decode_u32(offset + 24)
	return colors.get(Vector2i(7, 12)) == 0x0000ff and colors.get(Vector2i(12, 12)) == 0x00ff00 \
			and colors.get(Vector2i(7, 7)) == 0xff0000 and not colors.has(Vector2i(12, 7))


func run():
	var args = Array(OS.get_cmdline_user_args()).filter(func(a): return not a.begins_with("--"))
	output = args[0]
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)
	if not await check_shader_bake():
		push_error("Custom material bake mismatch")
		quit(2)
		return
	print("SHADER_BAKE_OK")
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
	if not await BakeTests.capture_receivers(self):
		push_error("Shader receiver capture failed")
		quit(2)
		return
	quit()

