@tool
extends ConfirmationDialog

var plugin: EditorPlugin
var subject: Node
var rig: Skeleton3D
var operation := OptionButton.new()
var search := LineEdit.new()
var tree := Tree.new()
var changes := TextEdit.new()
var note := Label.new()
var map_picker := EditorResourcePicker.new()
var chosen := ""
var start := ""
enum Action { ROOT, TIP, PAIR, EXCLUDE, SKIN, BIND, MIRROR, REMAP, PIN, NO_CONTACT }

func _ready() -> void:
	title = "Cloth bones"
	var box := VBoxContainer.new()
	add_child(box)
	box.add_child(operation)
	search.placeholder_text = "Search bones or profile names"
	box.add_child(search)
	tree.hide_root = true
	tree.custom_minimum_size = Vector2(480,240)
	tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(tree)
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = "BoneMap"
	row.add_child(label)
	map_picker.base_type = "BoneMap"
	map_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(map_picker)
	box.add_child(row)
	changes.custom_minimum_size.y = 86
	changes.placeholder_text = "One pair per line, e.g. OldBone = NewBone"
	box.add_child(changes)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(note)
	search.text_changed.connect(_populate)
	map_picker.resource_changed.connect(func(_r): _populate(search.text))
	tree.item_selected.connect(_choose)
	operation.item_selected.connect(_switch)
	changes.text_changed.connect(_preview)
	confirmed.connect(_accept)
	dialog_hide_on_ok = false

static func skeleton(node: Node) -> Skeleton3D:
	if node is ClothMesh3D:
		if node.update_clock == ClothMesh3D.CLOCK_SKELETON and not node.driver_path.is_empty():
			var driver := node.get_node_or_null(node.driver_path) as ClothRigModifier3D
			if driver:
				return driver.get_skeleton()
		var target := node.get_node_or_null(node.target_path) as MeshInstance3D
		if target and not target.skeleton.is_empty():
			var sk := target.get_node_or_null(target.skeleton) as Skeleton3D
			if sk:
				return sk
	var parent := node.get_parent()
	while parent:
		if parent is Skeleton3D:
			return parent
		if parent is ClothMesh3D:
			return skeleton(parent)
		parent = parent.get_parent()
	return null

func open_for(node: Node) -> void:
	subject = node
	rig = skeleton(node)
	if not rig:
		push_warning("Select a cloth or collider with a Skeleton3D.")
		return
	operation.clear()
	if node is ClothRigModifier3D and node.mode != ClothRigModifier3D.MESH_DRIVER:
		operation.add_item("Root",Action.ROOT)
		operation.add_item("Tip",Action.TIP)
		operation.add_item("Append chain · choose root then tip",Action.PAIR)
		operation.add_item("Toggle excluded branch",Action.EXCLUDE)
		operation.add_item("Toggle fixed bone",Action.PIN)
		operation.add_item("Toggle collider exclusion",Action.NO_CONTACT)
	elif node is ClothMesh3D:
		operation.add_item("Toggle custom skin bone",Action.SKIN)
	elif node is ClothCollider3D:
		operation.add_item("Bind collider",Action.BIND)
		operation.add_item("Mirror collider · skeleton X",Action.MIRROR)
	operation.add_item("Rebind cloth on this skeleton",Action.REMAP)
	search.clear()
	changes.clear()
	_switch(0)
	popup_centered(Vector2i(540,590))

func _switch(index: int) -> void:
	operation.select(index)
	start = ""
	chosen = ""
	changes.visible = operation.get_selected_id() == Action.REMAP
	_populate(search.text)

func _populate(filter: String) -> void:
	if not is_instance_valid(rig):
		return
	tree.clear()
	var top := tree.create_item()
	var items := {}
	var bone_map := map_picker.edited_resource as BoneMap
	var paths := {}
	var pending := Array(rig.get_parentless_bones())
	var cursor := 0
	while cursor < pending.size():
		var i: int = pending[cursor]
		cursor += 1
		var parent := rig.get_bone_parent(i)
		var bone := String(rig.get_bone_name(i))
		var alias := String(bone_map.find_profile_bone_name(bone)) if bone_map and bone_map.profile else ""
		var path := String(paths.get(parent,"")) + "/" + bone
		paths[i] = path
		pending.append_array(Array(rig.get_bone_children(i)))
		if not filter.is_empty() and not (bone + " " + alias).containsn(filter):
			continue
		var item := tree.create_item(items.get(parent,top))
		items[i] = item
		item.set_text(0, bone + ("  ·  " + alias if not alias.is_empty() else ""))
		item.set_tooltip_text(0,path)
		item.set_metadata(0,bone)
	chosen = ""
	_preview()

func _choose() -> void:
	var item := tree.get_selected()
	if not item:
		return
	chosen = str(item.get_metadata(0))
	if operation.get_selected_id() == Action.PAIR and start.is_empty():
		start = chosen
		chosen = ""
	_preview()

static func resolve_name(sk: Skeleton3D, value: String, bone_map: BoneMap) -> String:
	if sk.find_bone(value) >= 0:
		return value
	if bone_map and bone_map.profile and bone_map.profile.find_bone(value) >= 0:
		return String(bone_map.get_skeleton_bone_name(value))
	return ""

static func mirror_transform(sk: Skeleton3D, source: ClothCollider3D, target: String) -> Variant:
	var a := sk.find_bone(source.bone_name)
	var b := sk.find_bone(target)
	if a < 0 or b < 0 or a == b:
		return null
	var dest := sk.get_bone_global_rest(b)
	var origin := sk.get_bone_global_rest(a)
	if not dest.is_finite() or absf(dest.basis.determinant()) < 0.00001 or absf(origin.basis.determinant()) < 0.00001:
		return null
	var mirrored := dest.affine_inverse() * Transform3D(Basis.FLIP_X, Vector3.ZERO) * origin * source.transform
	if not mirrored.is_finite() or absf(mirrored.basis.determinant()) < 0.00001:
		return null
	# Reflect a transverse local axis so the capsule axis, plane normal,
	# sphere scale and all segment lengths are unchanged.
	var correction := Vector3.ONE
	if mirrored.basis.determinant() < 0:
		var axis := source.axis if source.shape == 1 else (1 if source.shape == 2 else 0)
		correction[(axis+1)%3] = -1.0
		mirrored.basis = mirrored.basis * Basis.from_scale(correction)
	return {"transform":mirrored,"center":source.center*correction}

static func validate(sk: Skeleton3D, node: Node, attrs: Dictionary) -> String:
	for field in attrs:
		var list := PackedStringArray([attrs[field]]) if field in ["bone_name","tip_bone_name"] else PackedStringArray(attrs[field])
		if field == "additional_chains" and list.size()%2:
			return "Incomplete chain"
		var seen := {}
		for bone in list:
			if bone.is_empty() and field in ["bone_name","tip_bone_name"]:
				continue
			if sk.find_bone(bone) < 0:
				return "Missing bone " + bone
			if seen.has(bone) and field != "additional_chains":
				return "Duplicate bone " + bone
			seen[bone] = true
	if node is ClothRigModifier3D and node.mode != ClothRigModifier3D.MESH_DRIVER:
		var root := String(attrs.get("bone_name",node.bone_name))
		var tip := String(attrs.get("tip_bone_name",node.tip_bone_name))
		if node.include_descendants:
			if root in attrs.get("excluded_branches",node.excluded_branches):
				return "The root cannot be excluded"
			var included := {}
			var pending := [sk.find_bone(root)]
			while pending:
				var i: int = pending.pop_back()
				if i<0 or sk.get_bone_name(i) in attrs.get("excluded_branches",node.excluded_branches):
					continue
				included[i] = true
				pending.append_array(Array(sk.get_bone_children(i)))
			return validate_flags(sk,node,attrs,included)
		var pairs := PackedStringArray(attrs.get("additional_chains",node.additional_chains))
		if not root.is_empty() and not tip.is_empty():
			pairs.append_array(PackedStringArray([root,tip]))
		var tips := {}
		var roots := {}
		for i in range(0,pairs.size(),2):
			var last := sk.find_bone(pairs[i+1])
			var first := sk.find_bone(pairs[i])
			if first<0 or last<0 or last==first or tips.has(last):
				return "Invalid or duplicate chain"
			var path := []
			var index := last
			while index>=0:
				if roots.get(index,first)!=first:
					return "Overlapping chains with different roots"
				roots[index] = first
				path.append(index)
				if index==first:
					break
				index = sk.get_bone_parent(index)
			if index<0:
				return pairs[i+1] + " is not below " + pairs[i]
			tips[last] = path
		for i in tips:
			for j in tips:
				if i!=j and i in tips[j]:
					return "A chain tip is inside another chain"
		if not root.is_empty() and not tip.is_empty():
			return validate_flags(sk,node,attrs,roots)
	return ""

static func validate_flags(sk: Skeleton3D, node: ClothRigModifier3D, attrs: Dictionary, included: Dictionary) -> String:
	for key in ["fixed_bones","collision_exclusions"]:
		for name in attrs.get(key,node.get(key)):
			if not included.has(sk.find_bone(name)):
				return "Bone outside simulated paths: " + name
	return ""

static func rebind_plan(sk: Skeleton3D, nodes: Array, mapping: Dictionary) -> Dictionary:
	var plan := []
	var destinations := {}
	for name in mapping:
		var target := String(mapping[name])
		if sk.find_bone(target)<0 or destinations.has(target):
			return {"error":"Missing or repeated target " + target}
		destinations[target] = true
	for node in nodes:
		var attrs := {}
		var keys := []
		if node is ClothMesh3D:
			keys = ["custom_skinning_bones"]
		elif node is ClothCollider3D:
			keys = ["bone_name"]
		elif node is ClothRigModifier3D and node.mode != ClothRigModifier3D.MESH_DRIVER:
			keys = ["bone_name","tip_bone_name","additional_chains","excluded_branches","fixed_bones","collision_exclusions"]
		var changed := false
		for key in keys:
			var original = node.get(key)
			if typeof(original)==TYPE_PACKED_STRING_ARRAY:
				var names := PackedStringArray(original)
				for i in names.size():
					names[i] = mapping.get(names[i],names[i])
				attrs[key] = names
			else:
				attrs[key] = StringName(mapping.get(String(original),original))
			changed = changed or attrs[key]!=original
		var problem := validate(sk,node,attrs)
		if not problem.is_empty():
			return {"error":str(node.name) + " · " + problem}
		if changed:
			plan.append([node,attrs])
	return {"edits":plan}

func _plan() -> Dictionary:
	if not is_instance_valid(rig) or not is_instance_valid(subject) or skeleton(subject)!=rig:
		return {"error":"Skeleton changed"}
	var action := operation.get_selected_id()
	if action == Action.REMAP:
		var mapping := {}
		for row in changes.text.split("\n",false):
			var pair := row.split("=")
			if pair.size()!=2:
				return {"error":"Use one source = target per line"}
			var key := pair[0].strip_edges()
			if key.is_empty() or mapping.has(key):
				return {"error":"Repeated or empty source"}
			mapping[key] = resolve_name(rig,pair[1].strip_edges(),map_picker.edited_resource as BoneMap)
		var root := EditorInterface.get_edited_scene_root()
		var nodes := []
		if root:
			for node in [root] + root.find_children("*","",true,false):
				if (node is ClothMesh3D or node is ClothCollider3D or node is ClothRigModifier3D) and skeleton(node)==rig:
					nodes.append(node)
		for node in nodes.duplicate():
			if node is ClothMesh3D or node is ClothRigModifier3D:
				for path in node.collider_paths:
					var collider := node.get_node_or_null(path) as ClothCollider3D
					if not collider:
						return {"error":"Missing collider " + str(path)}
					if not nodes.has(collider):
						nodes.append(collider)
		return rebind_plan(rig,nodes,mapping)
	if chosen.is_empty():
		return {"error":"Choose a bone" if start.is_empty() else start + " → choose a descendant"}
	var attrs := {}
	match action:
		Action.ROOT,Action.BIND:
			attrs.bone_name = StringName(chosen)
		Action.TIP:
			attrs.tip_bone_name = StringName(chosen)
		Action.MIRROR:
			var transform_value = mirror_transform(rig,subject,chosen)
			if transform_value==null:
				return {"error":"Choose a different, valid target bone"}
			return {"mirror":transform_value.transform,"center":transform_value.center}
		Action.PAIR:
			var pairs: PackedStringArray = subject.additional_chains
			pairs.append_array(PackedStringArray([start,chosen]))
			attrs.additional_chains = pairs
		_:
			var key: String = {Action.SKIN:"custom_skinning_bones",Action.EXCLUDE:"excluded_branches",Action.PIN:"fixed_bones",Action.NO_CONTACT:"collision_exclusions"}[action]
			var list: PackedStringArray = subject.get(key)
			if list.has(chosen):
				list.remove_at(list.find(chosen))
			else:
				list.append(chosen)
			attrs[key] = list
	var problem := validate(rig,subject,attrs)
	return {"error":problem} if not problem.is_empty() else {"edits":[[subject,attrs]]}

func _preview() -> void:
	var plan := _plan()
	get_ok_button().disabled = plan.has("error") or plan.get("edits",[1]).is_empty()
	if plan.has("mirror"):
		note.text = "%s → %s   ·   local center %s" % [subject.bone_name,chosen,plan.mirror * plan.center]
	elif plan.has("error"):
		note.text = plan.error
	elif operation.get_selected_id()==Action.REMAP:
		note.text = "%d cloth nodes will change" % plan.edits.size()
	else:
		var i := rig.find_bone(chosen)
		var path := ""
		while i>=0:
			path = "/" + rig.get_bone_name(i) + path
			i = rig.get_bone_parent(i)
		note.text = path

func apply_edits(history: EditorUndoRedoManager, context: Node, edits: Array) -> void:
	history.create_action("Bind cloth bones",UndoRedo.MERGE_DISABLE,context)
	for edit in edits:
		var node: Node = edit[0]
		var attrs: Dictionary = edit[1].duplicate()
		if node is ClothMesh3D:
			attrs.bake_data = null
		elif node is ClothRigModifier3D:
			attrs.initial_pose = {}
		for key in attrs:
			history.add_do_property(node,key,attrs[key])
			history.add_undo_property(node,key,node.get(key))
	history.commit_action()

func _link_mirror(node: Node, mirror: ClothCollider3D) -> void:
	var paths: Array[NodePath] = node.collider_paths.duplicate()
	paths.append(node.get_path_to(mirror))
	node.collider_paths = paths

func _accept() -> void:
	var plan := _plan()
	if plan.has("error"):
		_preview()
		return
	var history := plugin.get_undo_redo()
	if plan.has("mirror"):
		var other := ClothCollider3D.new()
		for field in ["center","axis","centered","reversed","shape","radius","end_radius","segment_length","enabled"]:
			other.set(field,subject.get(field))
		other.name = "Mirror_" + chosen.validate_node_name()
		other.bone_name = chosen
		other.symmetry = 0
		other.center = plan.center
		other.transform = plan.mirror
		var parent := subject.get_parent()
		history.create_action("Mirror cloth collider",UndoRedo.MERGE_DISABLE,subject)
		history.add_do_method(parent,"add_child",other,true)
		history.add_do_method(other,"set_owner",subject.owner)
		var root := EditorInterface.get_edited_scene_root()
		if root:
			for node in [root] + root.find_children("*","",true,false):
				if node == parent or not (node is ClothRigModifier3D or node is ClothMesh3D) or skeleton(node)!=rig:
					continue
				for path in node.collider_paths:
					if node.get_node_or_null(path)==subject:
						history.add_do_method(self,"_link_mirror",node,other)
						history.add_undo_property(node,"collider_paths",node.collider_paths)
						break
		history.add_do_reference(other)
		history.add_undo_method(parent,"remove_child",other)
		history.commit_action()
	elif not plan.edits.is_empty():
		apply_edits(history,subject,plan.edits)
	hide()
