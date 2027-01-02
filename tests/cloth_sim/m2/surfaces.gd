extends RefCounted

# Each triangle has its own smooth frame. The reference is rebuilt from
# independent CPU face normals and UV derivatives, with no region uploads.
func build(points: PackedVector3Array, compressed: bool) -> ArrayMesh:
	var result := ArrayMesh.new()
	for surface in 2:
		var data := []
		data.resize(Mesh.ARRAY_MAX)
		var v := points.slice(3 * surface, 3 * surface + 3)
		data[Mesh.ARRAY_VERTEX] = v
		var uv := PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.DOWN]) if surface == 0 else PackedVector2Array([Vector2.RIGHT, Vector2.ONE, Vector2.DOWN])
		data[Mesh.ARRAY_TEX_UV] = uv
		var n := (v[2] - v[0]).cross(v[1] - v[0]).normalized()
		var t := (v[1] - v[0]).normalized() if surface == 0 else (v[1] - v[2]).normalized()
		data[Mesh.ARRAY_NORMAL] = PackedVector3Array([n, n, n])
		var tangent := PackedFloat32Array()
		for i in 3:
			tangent.append_array([t.x, t.y, t.z, -1.0])
		data[Mesh.ARRAY_TANGENT] = tangent
		if surface == 0:
			data[Mesh.ARRAY_INDEX] = PackedInt32Array([0,1,2])
		result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, data, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES if surface == 0 and compressed else 0)
	return result

func save(root: Node, path: String) -> void:
	for i in 3:
		await RenderingServer.frame_post_draw
	var image := root.get_viewport().get_texture().get_image()
	image.save_png(path + ".png")

func run(root: Node3D, camera: Camera3D, wind: ClothWindZone3D, folder: String) -> void:
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 1.5
	camera.far = 10
	camera.position = Vector3(0, -0.5, 3)
	var sun := SpotLight3D.new()
	sun.position = Vector3(-1.2,0.4,2.2)
	sun.light_energy = 6.0
	sun.rotation_degrees = Vector3(-22, -28, 0)
	sun.shadow_enabled = true
	sun.spot_range = 7.0
	root.add_child(sun)
	var screen := MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(6,4)
	screen.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	screen.mesh = quad
	screen.position.z = -0.48
	root.add_child(screen)
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_disabled;
instance uniform float tone = 0.0;
uniform vec3 tint : source_color;
void fragment() {
	ALBEDO = tint * (0.2 + tone);
	NORMAL_MAP = vec3(0.5 + 0.28 * sin(42.0 * UV.x), 0.5 + 0.22 * cos(39.0 * UV.y), 1.0);
}
"""
	var target := MeshInstance3D.new()
	root.add_child(target)
	var points := PackedVector3Array([Vector3(-0.5,0,0), Vector3(0.5,0,0), Vector3(-0.5,-1,0), Vector3(0.5,0,0), Vector3(0.5,-1,0), Vector3(-0.5,-1,0)])
	target.mesh = build(points, true)
	target.set_instance_shader_parameter("tone", 0.8)
	for i in 2:
		var mat := ShaderMaterial.new()
		mat.shader = shader
		mat.set_shader_parameter("tint", Color("20c8be") if i == 0 else Color("f98654"))
		target.set_surface_override_material(i, mat)
	target.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
	var driver := ClothMesh3D.new()
	driver.update_clock = ClothMesh3D.CLOCK_MANUAL
	driver.weld_distance = 0.0001
	target.add_child(driver)
	driver.wind_path = driver.get_path_to(wind)
	wind.strength = 7
	wind.rotation_degrees.y = -152
	for i in 62:
		driver.advance(1.0/90.0)
	print("M2_DISPLACEMENT ",driver.get_positions()[4].distance_to(points[4]))
	var reference := MeshInstance3D.new()
	reference.visible = false
	reference.mesh = build(driver.get_positions(), false)
	root.add_child(reference)
	for i in 2:
		reference.set_surface_override_material(i, target.get_surface_override_material(i))
	reference.set_instance_shader_parameter("tone", 0.8)
	reference.cast_shadow = target.cast_shadow
	for pose in ["center","edge"]:
		camera.position.x = 0 if pose == "center" else 1.71
		target.visible = true
		reference.visible = false
		await save(root, folder.path_join(pose + "_dynamic"))
		target.visible = false
		reference.visible = true
		await save(root, folder.path_join(pose + "_reference"))
		reference.visible = false
		await save(root, folder.path_join(pose + "_empty"))
	camera.position.x = 0
	target.visible = true
	target.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	await save(root, folder.path_join("no_shadow"))
	target.set_instance_shader_parameter("tone", 0.0)
	await save(root, folder.path_join("no_tone"))
