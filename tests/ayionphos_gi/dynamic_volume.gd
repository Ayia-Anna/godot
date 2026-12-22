extends AyionphosGIVolume
## Optional runtime driver. Attach to a baked volume and assign rigid GI proxies.
## Set each proxy to GI_MODE_DYNAMIC before baking the static scene.

@export var proxies: Array[MeshInstance3D] = []
var previous: Array = []


func _process(_delta: float) -> void:
	if not is_visible_in_tree() or not data:
		previous.clear()
		return
	var state: Array = [global_transform, data]
	var active: Array[MeshInstance3D] = []
	for proxy in proxies:
		if not is_instance_valid(proxy) or not proxy.is_visible_in_tree() or not proxy.mesh:
			continue
		active.append(proxy)
		state.append_array([proxy.get_instance_id(), proxy.global_transform, proxy.mesh, proxy.cast_shadow])
		for i in proxy.mesh.get_surface_count():
			var mat := proxy.get_active_material(i)
			state.append(mat)
			if mat is BaseMaterial3D:
				state.append_array([mat.albedo_color, mat.emission_enabled, mat.emission, mat.emission_energy_multiplier])
	if previous != state:
		inject_dynamic_meshes(active)
		previous = state


func _exit_tree() -> void:
	if data:
		var empty: Array[MeshInstance3D] = []
		inject_dynamic_meshes(empty)
	previous.clear()
