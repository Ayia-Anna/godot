extends Node3D

var cam: Camera3D
var env: Environment
var volume: AyionphosGIVolume
var key: OmniLight3D
var floor_mesh: MeshInstance3D
var panel: MeshInstance3D
var proxy: MeshInstance3D
var door: MeshInstance3D
var materials: Array[StandardMaterial3D] = []
var roughnesses = [0.02, 0.18, 0.31, 0.36, 0.41, 0.85]


func surface(color: Color, rough: float, metal := 0.0) -> StandardMaterial3D:
	var mat = StandardMaterial3D.new()
	mat.emission_intensity = 1.0
	mat.albedo_color = color
	mat.roughness = rough
	mat.metallic = metal
	return mat


func solid(pos: Vector3, size: Vector3, mat: StandardMaterial3D, sphere := false) -> MeshInstance3D:
	var item = MeshInstance3D.new()
	if sphere:
		var ball = SphereMesh.new()
		ball.radius = size.x / 2
		ball.height = size.x
		item.mesh = ball
	else:
		var mesh = BoxMesh.new()
		mesh.size = size
		item.mesh = mesh
	item.material_override = mat
	item.position = pos
	item.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	add_child(item)
	return item


func _ready():
	env = Environment.new()
	env.background_intensity = 1.0
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.07, 0.09, 0.14)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.15, 0.17, 0.21)
	env.ambient_light_energy = 0.35
	env.ayionphos_gi_enabled = true
	env.ayionphos_gi_mode = 2
	env.ayionphos_gi_max_trace_distance = 14.0
	var world = WorldEnvironment.new()
	world.environment = env
	add_child(world)
	cam = Camera3D.new()
	cam.position = Vector3(0, 1.42, 3.15)
	cam.rotation.x = -0.16
	cam.fov = 70
	cam.current = true
	add_child(cam)
	var white = surface(Color(0.78, 0.78, 0.78), 0.92)
	floor_mesh = solid(Vector3(0, -0.06, 0), Vector3(7, 0.12, 7), surface(Color(0.55, 0.48, 0.41), 0.36))
	solid(Vector3(0, 1.7, -2.6), Vector3(7, 3.4, 0.15), white)
	solid(Vector3(-3.35, 1.7, 0), Vector3(0.15, 3.4, 6), surface(Color(0.84, 0.19, 0.12), 1))
	solid(Vector3(3.35, 1.7, 0), Vector3(0.15, 3.4, 6), surface(Color(0.12, 0.49, 0.84), 1))
	solid(Vector3(0, 3.4, 0), Vector3(7, 0.15, 7), white)
	# Wall between two bays; measure light leaking to the back wall on the right.
	solid(Vector3(0, 1.6, -1.56), Vector3(0.08, 3.2, 2.08), white).name = "Divider"
	for i in roughnesses.size():
		var mat = surface(Color(0.87, 0.84, 0.76), roughnesses[i], 0.93 if i < 5 else 0.0)
		materials.append(mat)
		solid(Vector3((i-2.5)*1.03, 0.43, 0), Vector3.ONE * 0.86, mat, true)
	var glow = surface(Color.WHITE, 0.8)
	glow.emission_enabled = true
	glow.emission = Color(1.0, 0.42, 0.11)
	glow.emission_energy_multiplier = 5
	panel = solid(Vector3(-1.4, 2.55, -2.46), Vector3(1.7, 0.38, 0.07), glow)
	key = OmniLight3D.new()
	key.light_intensity_lumens = 4 * PI * PI
	key.position = Vector3(-1.2, 2.45, 0.94)
	key.omni_range = 8
	key.light_indirect_energy = 1.0 / PI
	key.light_energy = 6
	key.shadow_enabled = true
	add_child(key)
	door = solid(Vector3(0, 0.77, 0.8), Vector3(0.48, 1.54, 0.10), white)
	door.gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC
	door.visible = false
	var red = surface(Color.BLACK, 1)
	red.emission_enabled = true
	red.emission = Color.RED
	red.emission_energy_multiplier = 40
	proxy = solid(Vector3(-1.05, 0.43, 1.0), Vector3(0.82, 0.76, 0.36), red)
	proxy.gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC
	proxy.layers = 1 << 19
	cam.cull_mask &= ~proxy.layers
	proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	volume = AyionphosGIVolume.new()
	volume.position = Vector3(0, 1.65, 0.3)
	volume.size = Vector3(7.2, 3.8, 6.8)
	volume.voxel_size = 0.10
	add_child(volume)
	volume.bake(self)
	if not volume.data:
		push_error("No static voxel data")
		get_tree().quit(2)
		return
	configure("sweep")


func configure(kind):
	if kind == "yawdiff":
		kind = "diffuse"
	floor_mesh.material_override.roughness = 1.0 if kind == "diffuse" else 0.36
	floor_mesh.material_override.metallic_specular = 0.0 if kind == "diffuse" else 0.5
	key.visible = true
	key.light_energy = 6
	door.visible = kind == "door"
	for i in materials.size():
		var m = materials[i]
		m.metallic = 0.0 if kind == "diffuse" or i == 5 else 0.93
		m.roughness = 1.0 if kind == "diffuse" else roughnesses[i]
		m.metallic_specular = 0 if kind == "diffuse" else 0.5
	proxy.position.x = -1.05
	proxy.material_override.emission_energy_multiplier = 0 if kind == "block" else 40
	var meshes: Array[MeshInstance3D] = []
	if kind in ["emit", "block", "remove", "move", "wall"]:
		proxy.position = Vector3(-0.49, 1.3, -1.78) if kind == "wall" else Vector3(-1.05, 0.43, 1.0)
		meshes.append(proxy)
	volume.inject_dynamic_meshes(meshes)
	DisplayServer.window_set_title("GI Lab  /  " + kind + "     1 Sweep   2 Diffuse   3 Emit   4 Block   5 Wall   G GI")


func animate_case(kind, i):
	if kind in ["relight", "yawlight"]:
		key.visible = i < 0 or i >= 32
	elif kind == "door":
		door.position.x = -1.1 + 2.2 * clamp(i / 36.0, 0.0, 1.0)
		var meshes: Array[MeshInstance3D] = [door]
		volume.inject_dynamic_meshes(meshes)
	elif i == 0 and kind in ["remove", "move"]:
		var meshes: Array[MeshInstance3D] = []
		if kind == "move":
			proxy.position.x = 1.05
			meshes.append(proxy)
		volume.inject_dynamic_meshes(meshes)


func _unhandled_key_input(event):
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode >= KEY_1 and event.keycode <= KEY_5:
			configure(["sweep","diffuse","emit","block","wall"][event.keycode - KEY_1])
		elif event.keycode == KEY_G:
			env.ayionphos_gi_enabled = not env.ayionphos_gi_enabled
