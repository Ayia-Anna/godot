extends SceneTree

# Dynamic voxel occlusion limits (RC handoff, static wall, no-wall) and
# multi-instance isolation when sharing a single AyionphosGIData resource.

var output: String
var cam: Camera3D
var env: Environment


func _initialize():
	run.call_deferred()


func _user_args() -> PackedStringArray:
	var out := PackedStringArray()
	for a in OS.get_cmdline_user_args():
		if not a.begins_with("--"):
			out.append(a)
	return out


func _surface(color: Color, rough := 1.0) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.emission_intensity = 1.0
	mat.albedo_color = color
	mat.roughness = rough
	mat.metallic = 0.0
	mat.metallic_specular = 0.0
	return mat


func _solid(parent: Node3D, pos: Vector3, sz: Vector3, mat: StandardMaterial3D) -> MeshInstance3D:
	var item := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = sz
	item.mesh = box
	item.material_override = mat
	item.position = pos
	item.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	parent.add_child(item)
	return item


func _build_corridor(parent: Node3D, x_offset: float, with_partition: bool) -> Node3D:
	var room := Node3D.new()
	room.position = Vector3(x_offset, 0.0, 0.0)
	parent.add_child(room)
	var gray := _surface(Color(0.76, 0.76, 0.76), 1.0)
	var wall_mat := _surface(Color(0.32, 0.34, 0.36), 1.0)
	# Enclosed corridor from z = -9.5 to z = +1.0, width 5.6, height 3.6
	_solid(room, Vector3(0.0, -0.1, -4.25), Vector3(5.8, 0.2, 10.8), wall_mat)
	_solid(room, Vector3(0.0, 3.6, -4.25), Vector3(5.8, 0.2, 10.8), wall_mat)
	_solid(room, Vector3(-2.8, 1.75, -4.25), Vector3(0.2, 3.8, 10.8), wall_mat)
	_solid(room, Vector3(2.8, 1.75, -4.25), Vector3(0.2, 3.8, 10.8), wall_mat)
	# Receiver back wall at z = +0.8 (faces -Z)
	_solid(room, Vector3(0.0, 1.75, 0.9), Vector3(5.8, 3.8, 0.2), gray)
	# Far end wall at z = -9.5
	_solid(room, Vector3(0.0, 1.75, -9.5), Vector3(5.8, 3.8, 0.2), wall_mat)
	# Optional opaque static partition wall at z = -4.5 (5.3m from receiver, strictly beyond Clipmap 0 3.46m RC handoff)
	if with_partition:
		_solid(room, Vector3(0.0, 1.75, -4.5), Vector3(5.6, 3.6, 0.35), wall_mat)
	var key := OmniLight3D.new()
	key.light_intensity_lumens = 2.5
	key.position = Vector3(0.0, 2.7, -0.8)
	key.omni_range = 6.0
	key.light_energy = 0.25
	key.light_indirect_energy = 0.2
	key.shadow_enabled = true
	room.add_child(key)
	return room


func _make_proxy(parent: Node3D, x_offset: float) -> MeshInstance3D:
	var red := _surface(Color.BLACK, 1.0)
	red.emission_enabled = true
	red.emission = Color(1.0, 0.08, 0.04)
	red.emission_energy_multiplier = 18.0
	var proxy := _solid(parent, Vector3(x_offset, 1.6, -1.7), Vector3(3.8, 2.6, 0.65), red)
	proxy.gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC
	proxy.layers = 1 << 19
	proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return proxy


func _make_volume(parent: Node3D) -> AyionphosGIVolume:
	var vol := AyionphosGIVolume.new()
	vol.position = Vector3(0.0, 1.75, -4.3)
	vol.size = Vector3(6.4, 4.2, 11.4)
	vol.voxel_size = 0.14
	parent.add_child(vol)
	return vol


func _capture(name: String, settle_frames := 96):
	for i in settle_frames:
		await RenderingServer.frame_post_draw
	var filename := output.path_join(name + ".png")
	if root.get_texture().get_image().save_png(filename) != OK:
		push_error("Failed to save " + filename)
	print("DYN_STATE ", name)


func _cache_checks(vol, proxy: MeshInstance3D, mat: ShaderMaterial) -> bool:
	var pair: Array[MeshInstance3D] = [proxy, proxy.duplicate()]
	var peer := pair[1]
	proxy.get_parent().add_child(peer)
	peer.material_override = mat
	peer.mesh = proxy.mesh
	for i in 12:
		peer.position.x = i * 0.02
		peer.rotation.y = i * 0.1
		vol.inject_dynamic_meshes(pair)
		await RenderingServer.frame_post_draw
	var stats: Dictionary = vol.get_dynamic_material_stats()
	print("SHADER_SHARED ", stats)
	if stats.surfaces != 1 or stats.captures != 1 or stats.pending:
		return false

	vol.set_dynamic_material_update(mat, vol.DYNAMIC_MATERIAL_CACHED)
	mat.set_shader_parameter("power", 9.0)
	for i in 8:
		await RenderingServer.frame_post_draw
	if vol.get_dynamic_material_stats().captures != 1:
		return false
	vol.refresh_dynamic_material(mat)
	for i in 12:
		await RenderingServer.frame_post_draw
	if vol.get_dynamic_material_stats().captures != 2:
		return false

	var other := mat.duplicate() as ShaderMaterial
	peer.material_override = other
	vol.set_dynamic_material_update(other, vol.DYNAMIC_MATERIAL_MANUAL)
	vol.inject_dynamic_meshes(pair)
	if vol.get_dynamic_material_stats().captures != 2:
		return false
	vol.refresh_dynamic_material(other)
	vol.refresh_dynamic_material(mat)
	var previous := 2
	for i in 16:
		await RenderingServer.frame_post_draw
		stats = vol.get_dynamic_material_stats()
		if stats.captures - previous > 1:
			return false
		previous = stats.captures
	print("SHADER_BUDGET ", stats)
	if stats.surfaces != 2 or previous != 4 or stats.pending:
		return false
	vol.set_dynamic_material_update(other, vol.DYNAMIC_MATERIAL_REALTIME, 30)
	for i in 60:
		await RenderingServer.frame_post_draw
	stats = vol.get_dynamic_material_stats()
	print("SHADER_REALTIME ", stats)
	if stats.captures <= 4:
		return false
	# Remove both surfaces with an outstanding request. Late results must not
	# restore their bricks or reference a deleted cache.
	vol.refresh_dynamic_material(mat)
	vol.inject_dynamic_meshes(pair)
	var empty: Array[MeshInstance3D] = []
	vol.inject_dynamic_meshes(empty)
	peer.queue_free()
	for i in 12:
		await RenderingServer.frame_post_draw
	if vol.get_dynamic_material_stats().surfaces != 0:
		return false
	# 4290 triangles cross the 4096-chart boundary of a 512² dynamic batch.
	var dense := QuadMesh.new()
	dense.subdivide_width = 64
	dense.subdivide_depth = 32
	proxy.mesh = dense
	var single: Array[MeshInstance3D] = [proxy]
	vol.inject_dynamic_meshes(single)
	for i in 20:
		await RenderingServer.frame_post_draw
	stats = vol.get_dynamic_material_stats()
	print("SHADER_BATCH ", stats)
	vol.inject_dynamic_meshes(empty)
	return stats.captures == 2 and stats.pending == 0


func run():
	var args := _user_args()
	output = args[0]
	print("DEVICE ", RenderingServer.get_video_adapter_name(), " ", root.size)

	var stage := Node3D.new()
	root.add_child(stage)

	env = Environment.new()
	env.background_intensity = 1.0
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.01, 0.01, 0.02)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.02, 0.02, 0.03)
	env.ambient_light_energy = 0.1
	env.ayionphos_gi_enabled = true
	env.ayionphos_gi_mode = 1 # SEMI_BAKED
	env.ayionphos_gi_max_trace_distance = 16.0
	env.ayionphos_gi_max_roughness_glossy = 0.0
	env.ayionphos_gi_use_radiance_cache = true
	var we := WorldEnvironment.new()
	we.environment = env
	stage.add_child(we)

	cam = Camera3D.new()
	cam.fov = 70.0
	cam.cull_mask &= ~(1 << 19)
	cam.current = true
	stage.add_child(cam)

	var look_wall = func(x_offset: float):
		cam.position = Vector3(x_offset, 1.65, -1.6)
		cam.rotation = Vector3(0.0, PI, 0.0) # Look toward +Z receiver wall at z=+0.8

	# --- Part 1: Corridor WITH static partition wall at z = -4.5 (5.3m from receiver; RC handoff = 3.46m) ---
	var wall_room := _build_corridor(stage, 0.0, true)
	var wall_vol := _make_volume(wall_room)
	wall_vol.bake(wall_room)
	if not wall_vol.data:
		push_error("Failed to bake partition corridor")
		quit(2)
		return
	var proxy := _make_proxy(stage, 0.0)
	look_wall.call(0.0)

	var empty_meshes: Array[MeshInstance3D] = []
	var one_mesh: Array[MeshInstance3D] = [proxy]

	# 1a. Baseline (RC ON, no dynamic emitter)
	env.ayionphos_gi_use_radiance_cache = true
	wall_vol.inject_dynamic_meshes(empty_meshes)
	await _capture("wall_empty_rc", 112)

	# 1b. Emitter BEHIND static wall (z=-6.5 => 7.3m > 5.3m wall > 3.46m handoff), RC ON -> MUST NOT leak through wall
	proxy.position = Vector3(0.0, 1.6, -6.5)
	wall_vol.inject_dynamic_meshes(one_mesh)
	await _capture("behind_wall_rc", 96)

	# 1c. Emitter AFTER RC handoff (z=-3.7 => 4.5m > 3.46m) and before wall (5.3m), RC ON -> bounded by handoff
	proxy.position = Vector3(0.0, 1.6, -3.7)
	wall_vol.inject_dynamic_meshes(one_mesh)
	await _capture("after_handoff_before_wall_rc", 96)

	# 1d. Emitter BEFORE RC handoff (z=-1.6 => 2.4m from receiver < 3.46m) and before wall -> MUST glow red
	proxy.position = Vector3(0.0, 1.6, -1.6)
	wall_vol.inject_dynamic_meshes(one_mesh)
	await _capture("before_handoff_rc", 96)

	# 1e. Baseline with RC OFF
	env.ayionphos_gi_use_radiance_cache = false
	wall_vol.inject_dynamic_meshes(empty_meshes)
	await _capture("wall_empty_norc", 112)

	# 1f. Emitter BEHIND wall (7.3m), RC OFF -> MUST NOT leak through wall
	proxy.position = Vector3(0.0, 1.6, -6.5)
	wall_vol.inject_dynamic_meshes(one_mesh)
	await _capture("behind_wall_norc", 96)
	var original_mat := proxy.material_override
	var wall_shader := ShaderMaterial.new()
	wall_shader.shader = Shader.new()
	wall_shader.shader.code = "shader_type spatial; void fragment() { EMISSION = vec3(18.0, 0.0, 0.0); }"
	proxy.material_override = wall_shader
	wall_vol.inject_dynamic_meshes(one_mesh)
	await _capture("shader_behind_wall")
	proxy.material_override = original_mat

	# 1g. Emitter BEFORE wall (4.5m), RC OFF -> MUST glow red (static SDF reaches 5.3m wall)
	proxy.position = Vector3(0.0, 1.6, -3.7)
	wall_vol.inject_dynamic_meshes(one_mesh)
	await _capture("before_wall_norc", 96)

	wall_vol.queue_free()
	wall_room.queue_free()
	await process_frame
	await process_frame

	# --- Part 2: Corridor WITHOUT static partition wall (open to z = -9.5) ---
	var open_room := _build_corridor(stage, 0.0, false)
	var open_vol := _make_volume(open_room)
	open_vol.bake(open_room)
	if not open_vol.data:
		push_error("Failed to bake open corridor")
		quit(2)
		return

	env.ayionphos_gi_use_radiance_cache = true
	open_vol.inject_dynamic_meshes(empty_meshes)
	await _capture("nowall_empty_rc", 112)
	proxy.position = Vector3(0.0, 1.6, -6.5)
	open_vol.inject_dynamic_meshes(one_mesh)
	await _capture("nowall_far_rc", 96)

	proxy.position = Vector3(0.0, 1.6, -1.6)
	open_vol.inject_dynamic_meshes(one_mesh)
	await _capture("nowall_near_rc", 96)

	env.ayionphos_gi_use_radiance_cache = false
	open_vol.inject_dynamic_meshes(empty_meshes)
	await _capture("nowall_empty_norc", 112)

	proxy.position = Vector3(0.0, 1.6, -6.5)
	open_vol.inject_dynamic_meshes(one_mesh)
	await _capture("nowall_far_norc", 96)

	# --- Part 3: Multi-instance sharing the exact same AyionphosGIData ---
	var shared_data: AyionphosGIData = open_vol.data
	var original_payload: Dictionary = shared_data._get_data()

	var room_b := _build_corridor(stage, 24.0, false)
	var vol_b := _make_volume(room_b)
	vol_b.data = shared_data # Intentionally share the exact same Resource instance

	env.ayionphos_gi_use_radiance_cache = true
	open_vol.inject_dynamic_meshes(empty_meshes)
	vol_b.inject_dynamic_meshes(empty_meshes)

	# 3a. Clean baseline in volume A (x=0) and volume B (x=24)
	look_wall.call(0.0)
	await _capture("multi_a_clean", 96)

	look_wall.call(24.0)
	await _capture("multi_b_clean", 96)

	# 3b. Inject red emitter ONLY into volume A (at x=0, z=-1.6)
	proxy.position = Vector3(0.0, 1.6, -1.6)
	open_vol.inject_dynamic_meshes(one_mesh)
	look_wall.call(0.0)
	await _capture("multi_a_injected", 96)

	# 3c. Inspect volume B (x=24) -> MUST remain completely clean (no bleed from volume A)
	look_wall.call(24.0)
	await _capture("multi_b_isolated", 96)

	# 3d. Remove & free volume B -> volume A MUST remain active and retain its dynamic emitter!
	vol_b.queue_free()
	room_b.queue_free()
	await process_frame
	await process_frame

	look_wall.call(0.0)
	await _capture("multi_a_after_b_free", 96)

	# Repeatedly reuse the same payload, then verify the surviving volume again.
	var peer := _build_corridor(stage, 24.0, false)
	for i in 16:
		var tmp := _make_volume(peer)
		tmp.data = shared_data
		tmp.inject_dynamic_meshes(empty_meshes)
		await RenderingServer.frame_post_draw
		tmp.queue_free()
		await process_frame
	peer.queue_free()
	await _capture("multi_a_after_churn", 96)

	# Same hidden proxy and receiver as multi_a_injected. Submit once, then
	# change the uniform and sampler without moving or resubmitting the mesh.
	var custom := ShaderMaterial.new()
	custom.shader = Shader.new()
	custom.shader.code = """
shader_type spatial;
uniform vec3 light_color;
uniform sampler2D mask_tex : filter_nearest;
void fragment() {
	ALBEDO = vec3(0.0);
	EMISSION = light_color;
	ALPHA = texture(mask_tex, UV).r;
}
"""
	var mask := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	mask.fill(Color.WHITE)
	custom.set_shader_parameter("mask_tex", ImageTexture.create_from_image(mask))
	custom.set_shader_parameter("light_color", Vector3(18, 0.13, 0.056))
	proxy.material_override = custom
	open_vol.inject_dynamic_meshes(one_mesh)
	await _capture("shader_red")
	custom.set_shader_parameter("light_color", Vector3(0, 0, 18))
	await _capture("shader_blue")
	mask.fill(Color.BLACK)
	custom.set_shader_parameter("mask_tex", ImageTexture.create_from_image(mask))
	await _capture("shader_cut")
	mask.fill(Color.WHITE)
	var mask_texture: ImageTexture = custom.get_shader_parameter("mask_tex")
	mask_texture.update(mask)
	await _capture("shader_updated")
	open_vol.inject_dynamic_meshes(empty_meshes)

	# Match the blue-to-empty history with an explicit built-in removal.
	var blue := _surface(Color.BLACK)
	blue.emission_enabled = true
	blue.emission = Color.BLUE
	blue.emission_energy_multiplier = 18.0
	proxy.material_override = blue
	open_vol.inject_dynamic_meshes(one_mesh)
	await _capture("control_blue")
	open_vol.inject_dynamic_meshes(empty_meshes)
	await _capture("control_cut")

	var split := ShaderMaterial.new()
	split.shader = Shader.new()
	split.shader.code = """
shader_type spatial;
uniform float power = 18.0;
varying float local_x;
void vertex() { local_x = VERTEX.x; }
void fragment() {
	EMISSION = local_x < 0.0 ? vec3(power, 0.0, 0.0) : vec3(0.0, 0.0, power);
}
"""
	proxy.material_override = split
	open_vol.inject_dynamic_meshes(one_mesh)
	await _capture("shader_split")
	if open_vol.has_method("get_dynamic_material_stats") and not await _cache_checks(open_vol, proxy, split):
		push_error("Dynamic material cache, budget or invalidation failed")
		quit(2)
		return

	if shared_data._get_data() != original_payload:
		push_error("Shared AyionphosGIData payload mutated during multi-instance test")
		quit(2)
		return

	quit()
