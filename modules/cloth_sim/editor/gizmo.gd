@tool
extends EditorNode3DGizmoPlugin

var show_proxy := false
var show_bounds := false
var show_frames := false

func _init() -> void:
	create_material("shape", Color(0.16, 0.9, 0.81))
	create_material("fixed", Color(1, 0.65, 0.12))
	create_material("excluded", Color(1.0, 0.24, 0.38))
	create_material("motion", Color(0.5, 0.6, 1))

func _get_gizmo_name() -> String:
	return "Cloth"

var preview_key := []
var preview_meshes: Array[Mesh] = []
var preview_data := {}

func _invalidate_preview() -> void:
	for mesh in preview_meshes:
		if mesh.changed.is_connected(_invalidate_preview):
			mesh.changed.disconnect(_invalidate_preview)
	preview_meshes.clear()
	preview_key.clear()
	preview_data.clear()

func _preview(node: ClothMesh3D) -> Dictionary:
	var key := [node.get_instance_id(),node.global_transform,node.weights,node.fixed_indices,node.motion_mask,node.reduction_mode,node.reduction_distance,node.weld_distance]
	var meshes: Array[Mesh] = []
	var paths := PackedStringArray([str(node.target_path)])
	paths.append_array(node.additional_targets)
	for path in paths:
		var part := node.get_node_or_null(NodePath(path)) as MeshInstance3D
		if not part or not part.mesh:
			return {}
		key.append_array([part.get_instance_id(),part.global_transform,part.mesh])
		meshes.append(part.mesh)
	if key!=preview_key:
		_invalidate_preview()
		preview_data = node.get_proxy_preview()
		if not preview_data.is_empty():
			preview_key = key
			preview_meshes = meshes
			for mesh in meshes:
				if not mesh.changed.is_connected(_invalidate_preview):
					mesh.changed.connect(_invalidate_preview)
	return preview_data

func _has_gizmo(node: Node3D) -> bool:
	return node is ClothMesh3D or node is ClothWindZone3D or node is ClothCollider3D or node is ClothRigModifier3D

func _ring(lines: PackedVector3Array, center: Vector3, u: Vector3, v: Vector3) -> void:
	var prev := center + u
	for i in range(1, 25):
		var angle := i * TAU / 24
		var next := center + cos(angle) * u + sin(angle) * v
		lines.append(prev)
		lines.append(next)
		prev = next

func _sphere(lines: PackedVector3Array, center: Vector3, r: float) -> void:
	if r <= 0:
		return
	for i in 3:
		_ring(lines, center, Basis.IDENTITY[i] * r, Basis.IDENTITY[(i + 1) % 3] * r)

func _arrow(lines: PackedVector3Array, origin: Vector3, vector: Vector3) -> void:
	var tip := origin + vector
	var side := vector.cross(Vector3.RIGHT if absf(vector.normalized().x) < 0.8 else Vector3.UP).normalized() * vector.length() * 0.12
	lines.append_array([origin, tip, tip, tip - vector * 0.25 + side, tip, tip - vector * 0.25 - side])

func _collider(c: ClothCollider3D, lines: PackedVector3Array) -> void:
	var a := c.center
	if c.shape == 0:
		_sphere(lines, a, c.radius)
	elif c.shape == 2:
		for i in range(-2, 3):
			lines.append_array([a+Vector3(i,0,-2)*0.25, a+Vector3(i,0,2)*0.25, a+Vector3(-2,0,i)*0.25, a+Vector3(2,0,i)*0.25])
		_arrow(lines, a, Vector3.UP * 0.4)
	else:
		var axis := Basis.IDENTITY[c.axis] * (-1.0 if c.reversed else 1.0)
		if c.centered:
			a -= axis * c.segment_length * 0.5
		var b := a + axis * c.segment_length
		_sphere(lines, a, c.radius)
		_sphere(lines, b, c.end_radius)
		for k in [1,2]:
			for signum in [-1.0,1.0]:
				var side := Basis.IDENTITY[(c.axis+k)%3] * float(signum)
				lines.append_array([a + side*c.radius, b + side*c.end_radius])
	if c.symmetry and absf(c.transform.basis.determinant()) > 0.000001:
		var signs := Vector3.ONE
		if c.symmetry == 4:
			signs = -signs
		else:
			signs[c.symmetry-1] = -1
		var mirror := c.transform.affine_inverse() * Transform3D(Basis.from_scale(signs), Vector3.ZERO) * c.transform
		lines.append_array(mirror * lines)
	if not c.bone_name.is_empty():
		var parent := c.get_parent()
		while parent and not parent is Skeleton3D:
			if parent is ClothMesh3D:
				var driver := parent.get_node_or_null(parent.driver_path) as ClothRigModifier3D if not parent.driver_path.is_empty() else null
				if driver and driver.get_skeleton():
					parent = driver.get_skeleton()
					break
				var target := parent.get_node_or_null(parent.target_path) as MeshInstance3D
				if target and not target.skeleton.is_empty():
					var bound := target.get_node_or_null(target.skeleton) as Skeleton3D
					if bound:
						parent = bound
						break
			parent = parent.get_parent()
		var rig := parent as Skeleton3D
		if rig and rig.find_bone(c.bone_name) >= 0:
			var delta := c.global_transform.affine_inverse() * rig.global_transform * rig.get_bone_global_pose(rig.find_bone(c.bone_name)) * c.transform
			for i in lines.size():
				lines[i] = delta * lines[i]

func _wind(w: ClothWindZone3D, lines: PackedVector3Array) -> void:
	var radial := w.mode == ClothWindZone3D.SPHERE_RADIAL
	var box := w.box_size
	if w.mode == ClothWindZone3D.BOX_DIRECTION:
		var bounds := AABB(-box*0.5,box)
		for i in 8:
			for bit in [1,2,4]:
				if (i & bit) == 0:
					lines.append_array([bounds.get_endpoint(i),bounds.get_endpoint(i | bit)])
	elif w.mode != ClothWindZone3D.GLOBAL_DIRECTION:
		_sphere(lines, Vector3.ZERO, w.radius)
	if radial:
		for i in 3:
			_arrow(lines, Vector3.ZERO, Basis.IDENTITY[i] * w.radius)
			_arrow(lines, Vector3.ZERO, -Basis.IDENTITY[i] * w.radius)
	else:
		_arrow(lines, Vector3.ZERO, Vector3.FORWARD * 0.75)

func _bone_geometry(node: ClothRigModifier3D, lines: PackedVector3Array, fixed: PackedVector3Array, excluded: PackedVector3Array) -> void:
	var rig := node.get_skeleton()
	if not rig or absf(node.global_basis.determinant()) < 0.000001:
		return
	var preview: Dictionary = node.get_bone_preview()
	if preview.is_empty():
		return
	var local := node.global_transform.affine_inverse()
	var points: PackedVector3Array = local * (rig.global_transform * PackedVector3Array(preview.positions))
	for index in preview.edges:
		lines.append(points[index])
	for i in points.size():
		var p := points[i]
		var r: float = preview.radii[i]
		var mark := maxf(r,0.008)
		var u := local.basis.x * mark
		var v := local.basis.y * mark
		if preview.excluded[i]:
			excluded.append_array([p-u-v,p+u+v,p+u-v,p-u+v])
		if preview.fixed[i]:
			fixed.append_array([p-u,p+u,p-v,p+v,p-local.basis.z*mark,p+local.basis.z*mark])
		if r > 0:
			var layer := excluded if preview.excluded[i] else (fixed if preview.fixed[i] else lines)
			for axis in 3:
				_ring(layer,p,local.basis[axis]*r,local.basis[(axis+1)%3]*r)

func _redraw(gizmo: EditorNode3DGizmo) -> void:
	gizmo.clear()
	var node := gizmo.get_node_3d()
	var lines := PackedVector3Array()
	var fixed := PackedVector3Array()
	var excluded := PackedVector3Array()
	var bounds := PackedVector3Array()
	if node is ClothCollider3D:
		_collider(node, lines)
	elif node is ClothWindZone3D:
		_wind(node, lines)
	elif node is ClothRigModifier3D:
		var rig := node.get_parent() as Skeleton3D
		if gizmo.is_selected():
			_bone_geometry(node,lines,fixed,excluded)
		elif rig:
			var names := PackedStringArray([node.bone_name, node.tip_bone_name])
			names.append_array(node.additional_chains)
			if node.include_descendants:
				names.clear()
				var selected_bones: PackedStringArray = node.get_simulation_bones()
				for name in selected_bones:
					var index := rig.find_bone(name)
					var parent := rig.get_bone_parent(index)
					if parent>=0 and selected_bones.has(rig.get_bone_name(parent)):
						names.append(rig.get_bone_name(parent))
						names.append(name)
			for j in range(1,names.size(),2):
				var root := rig.find_bone(names[j-1])
				var bone := rig.find_bone(names[j])
				while root >= 0 and bone >= 0 and bone != root:
					var parent := rig.get_bone_parent(bone)
					if parent < 0:
						break
					lines.append_array([node.to_local(rig.to_global(rig.get_bone_global_pose(parent).origin)),node.to_local(rig.to_global(rig.get_bone_global_pose(bone).origin))])
					bone = parent
	elif (show_proxy or show_bounds or show_frames) and node is ClothMesh3D and gizmo.is_selected():
		var data: Dictionary = _preview(node)
		if not data.is_empty():
			var pos: PackedVector3Array = data.positions
			if show_proxy:
				for i in data.edges:
					lines.append(pos[i])
			for i in pos.size():
				var p := pos[i]
				if data.depth[i] == 0:
					if show_proxy:
						_sphere(fixed, p, 0.008)
				elif show_bounds and i < 256 and data.motion_mask[i]:
					var d: float = data.depth[i]*data.depth[i]
					var curve: Curve = node.profile.max_displacement_curve if node.profile else null
					var back: Curve = node.profile.backstop_curve if node.profile else null
					_sphere(bounds,p,node.max_displacement*(clampf(curve.sample(d),0,16) if curve and curve.point_count else 1.0))
					if node.backstop_radius > 0:
						var shift: float = node.backstop_distance*(clampf(back.sample(d),0,16) if back and back.point_count else 1.0)
						_sphere(fixed,p-data.normals[i]*(node.backstop_radius+shift),node.backstop_radius)
				if show_frames and i<1024:
					_sphere(lines,p,0.002+data.depth[i]*0.004)
					bounds.append_array([p,p+data.normals[i]*0.04])
					fixed.append_array([p,p+data.tangents[i]*0.03])
	if not lines.is_empty():
		gizmo.add_lines(lines, get_material("shape", gizmo))
	if not fixed.is_empty():
		gizmo.add_lines(fixed, get_material("fixed", gizmo))
	if not excluded.is_empty():
		gizmo.add_lines(excluded,get_material("excluded",gizmo))
	if not bounds.is_empty():
		gizmo.add_lines(bounds, get_material("motion", gizmo))
