extends AyionphosGIVolume
## Drag rigid mesh nodes or their parents here. Alternatively use the dynamic_gi group.
## Set the participating meshes to Dynamic before baking the static volume.
@export var dynamic_roots: Array[Node3D] = []

var _previous: Array = []
var _active: Array[MeshInstance3D] = []


func _enter_tree() -> void:
	# Include animation and tween changes from this frame.
	RenderingServer.frame_pre_draw.connect(_sync)


func _exit_tree() -> void:
	RenderingServer.frame_pre_draw.disconnect(_sync)
	_active.clear()
	if data and not _previous.is_empty():
		inject_dynamic_meshes(_active)
	_previous.clear()


func _collect(node: Node, seen: Dictionary) -> void:
	if not is_instance_valid(node) or not node.is_inside_tree() or seen.has(node):
		return
	seen[node] = true
	if node is Node3D and not node.is_visible_in_tree():
		return
	if node is MeshInstance3D and node.mesh:
		_active.append(node)
	for child in node.get_children():
		_collect(child, seen)


func _sync() -> void:
	_active.clear()
	if not data or not is_visible_in_tree():
		_previous.clear()
		return
	var seen := {}
	for node in dynamic_roots:
		if is_instance_valid(node):
			_collect(node, seen)
	for node in get_tree().get_nodes_in_group(&"dynamic_gi"):
		if not owner or owner.is_ancestor_of(node):
			_collect(node, seen)

	# Each submission replaces the entire dynamic grid, including removals.
	var state: Array = [data, global_transform, size]
	for item in _active:
		state.append_array([item.get_instance_id(), item.global_transform, item.mesh, item.cast_shadow])
		for i in item.mesh.get_surface_count():
			var mat := item.get_active_material(i)
			state.append(mat)
			if mat is BaseMaterial3D:
				state.append_array([mat.albedo_color, mat.emission_enabled, mat.emission,
					mat.emission_energy_multiplier, mat.emission_intensity])
	if state != _previous:
		inject_dynamic_meshes(_active)
		_previous = state


## Call after editing vertices in place or rebaking into the same resource.
func refresh() -> void:
	_previous.clear()
