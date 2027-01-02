@tool
extends EditorExportPlugin

const KEY = &"_cloth_selection"

func _get_name() -> String:
	return "ClothSelection"

func _get_customization_configuration_hash() -> int:
	return 1

func _begin_customize_scenes(_platform: EditorExportPlatform, _features: PackedStringArray) -> bool:
	return true

func _customize_scene(scene: Node, _path: String) -> Node:
	var changed := false
	var pending := [scene]
	while pending:
		var node: Node = pending.pop_back()
		if node is ClothMesh3D and node.has_meta(KEY):
			node.remove_meta(KEY)
			changed = true
		pending.append_array(node.get_children())
	return scene if changed else null

static func snapshot(points: PackedVector3Array, normals: PackedVector3Array, triangles: PackedInt32Array, surfaces: Array) -> Dictionary:
	var digest := HashingContext.new()
	digest.start(HashingContext.HASH_SHA256)
	digest.update(var_to_bytes([points, normals, triangles, surfaces]))
	return {id=digest.finish().hex_encode(), points=points.duplicate(), normals=normals.duplicate(), surfaces=surfaces}

static func islands(edges: Array, weights: PackedFloat32Array, pins: PackedInt32Array, vertices: PackedVector3Array) -> PackedInt32Array:
	var seen := PackedByteArray()
	seen.resize(edges.size())
	var roots := PackedInt32Array()
	var fixed := {}
	for pin in pins:
		fixed[pin] = true
	if pins.is_empty():
		var top := -INF
		for i in vertices.size():
			if weights[i] > 0:
				top = maxf(vertices[i].y,top)
		for i in vertices.size():
			if top - vertices[i].y <= 0.00001:
				fixed[i] = true
	for i in edges.size():
		if seen[i] or weights[i] <= 0:
			continue
		var queue := [i]
		var anchored := false
		seen[i] = 1
		while queue:
			var index: int = queue.pop_back()
			anchored = anchored or fixed.has(index)
			for other in edges[index]:
				if not seen[other] and weights[other] > 0:
					queue.append(other)
					seen[other] = 1
		if not anchored:
			roots.append(i)
	return roots

static func project(old: Dictionary, now: Dictionary, input: Array, edges: Array, tolerance: float) -> Dictionary:
	var weights: PackedFloat32Array = input[0]
	var pins: PackedInt32Array = input[1]
	var mask: PackedByteArray = input[2]
	var values := PackedFloat32Array()
	var fixed := PackedInt32Array()
	var limits := PackedByteArray()
	var uncertain := PackedInt32Array()
	var lost := {}
	for pin in pins:
		lost[pin] = true
	# Keep membership stable as successfully transferred pins leave lost.
	var source_pins := lost.duplicate()
	tolerance = maxf(tolerance,0.000001) if is_finite(tolerance) else 0.000001
	var n: int = now.points.size()
	values.resize(n)
	if not mask.is_empty():
		limits.resize(n)
	if old.id == now.id:
		if weights.is_empty():
			values.fill(1.0)
		else:
			values = weights
		return {status="Unchanged geometry", weights=values, pins=pins, mask=mask, lost=[], islands=islands(edges,values,pins,now.points), uncertain=uncertain, mask_errors=0, dropped=0}
	var previous := {}
	for part in old.surfaces:
		previous[part.key] = part
	var mapped := {}
	var moved := false
	var unmatched := 0
	var mask_errors := 0
	for part in now.surfaces:
		var cells := {}
		if previous.has(part.key):
			var src: Dictionary = previous[part.key]
			for j in range(src.first, src.end):
				var key := Vector3i((old.points[j] / tolerance).floor())
				if not cells.has(key):
					cells[key] = []
				cells[key].append(j)
		for i in range(part.first, part.end):
			var point: Vector3 = now.points[i]
			var normal: Vector3 = now.normals[i]
			var key := Vector3i((point / tolerance).floor())
			var best := tolerance * tolerance
			var match_id := -1
			var ambiguous := false
			for x in range(-1, 2):
				for y in range(-1, 2):
					for z in range(-1, 2):
						for j in cells.get(key + Vector3i(x,y,z), []):
							if normal.dot(old.normals[j]) < 0.5:
								continue
							var d := point.distance_squared_to(old.points[j])
							if d > tolerance * tolerance:
								continue
							if match_id >= 0 and absf(d-best) <= 1e-6 * maxf(d,best):
								if (not weights.is_empty() and weights[j] != weights[match_id]) or source_pins.has(j) != source_pins.has(match_id) or (not mask.is_empty() and mask[j] != mask[match_id]):
									ambiguous = true
								continue
							if d > best:
								continue
							best = d
							match_id = j
							ambiguous = false
			if match_id < 0 or ambiguous:
				unmatched += int(match_id < 0)
				mask_errors += int(not mask.is_empty())
				uncertain.append(i)
				continue
			mapped[match_id] = true
			moved = moved or best > 1e-14
			values[i] = 1.0 if weights.is_empty() else weights[match_id]
			if source_pins.has(match_id):
				fixed.append(i)
				lost.erase(match_id)
			if not mask.is_empty():
				limits[i] = mask[match_id]
	var status := "Reordered vertices or changed topology"
	if moved or unmatched or old.points.size() != n or mapped.size() != n:
		status = "Geometry or surface change"
	return {status=status, weights=values, pins=fixed, mask=limits, lost=lost.keys(), islands=islands(edges, values, fixed,now.points), uncertain=uncertain, mask_errors=mask_errors, dropped=old.points.size()-mapped.size()}
