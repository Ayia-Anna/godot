@tool
extends EditorPlugin

var ui
var valid := true

func _enter_tree() -> void:
	if "--assemble" in OS.get_cmdline_user_args():
		_test.call_deferred()
	elif "--live" in OS.get_cmdline_user_args():
		_live.call_deferred()

func _live() -> void:
	await get_tree().create_timer(0.7).timeout
	ui = get_tree().get_first_node_in_group(&"_cloth_sim_editor")
	var debug = ui.debugger_tools
	EditorInterface.play_main_scene()
	for i in 80:
		await get_tree().create_timer(0.1).timeout
		for id in debug.panels:
			var session: EditorDebuggerSession = debug.get_session(id)
			if not session.is_active():
				continue
			var panel: Dictionary = debug.panels[id]
			if panel.picker.item_count == 0:
				panel.refresh.pressed.emit()
				continue
			verify(panel.path.text=="Fabric" and panel.picker.get_item_text(0)=="Fabric","listed cloth")
			panel.watch.button_pressed = true
			if not panel.sample.is_empty():
				verify(panel.sample.points.size()==3 and panel.sample.radii.size()==3 and panel.sample.fixed.count(1)==1 and panel.sample.clock==3 and panel.sample.links.size()>=4,"live geometry")
				panel.watch.button_pressed = false
				verify(panel.sample.is_empty(),"sampler stop")
				print("M7_DEBUG ",valid)
				EditorInterface.stop_playing_scene()
				await get_tree().create_timer(0.4).timeout
				_import_obj()
				get_tree().quit()
				return
			session.send_message("cloth_sim:sample",[panel.path.text])
	EditorInterface.stop_playing_scene()
	push_error("Debugger timeout")
	get_tree().quit(1)

func _import_obj() -> void:
	var file := "res://panel.obj"
	var target := MeshInstance3D.new()
	add_child(target)
	target.mesh = load(file)
	var cloth := ClothMesh3D.new()
	target.add_child(cloth)
	ui._edit(cloth)
	ui._check_selection()
	var original: Vector3 = ui.vertices[0]
	ui._apply_attributes(PackedFloat32Array([1,1,1]), PackedInt32Array([0]), PackedByteArray([0,1,1]))
	var source := FileAccess.open(file,FileAccess.WRITE)
	source.store_string("o panel\nv 0 0 0\nv 1 0 0\nv 0 -1 0\nf 2 3 1\n")
	source.close()
	EditorInterface.get_resource_filesystem().reimport_files([file])
	target.mesh = ResourceLoader.load(file,"",ResourceLoader.CACHE_MODE_IGNORE)
	ui._check_selection()
	verify(ui._changed() and ui.vertices.size()==3 and ui.vertices[0]!=original,"OBJ drift")
	ui._weight_action(11)
	ui._accept_projection()
	ui.review.hide()
	var id := cloth.fixed_indices[0]
	verify(id!=0 and ui.vertices[id]==original and cloth.motion_mask[id]==0,"OBJ reimport")
	print("M7_OBJ ",valid)
	ui._edit(null)
	target.free()

func verify(ok: bool, label: String) -> void:
	if not ok:
		valid = false
		push_error("M7 " + label)

func _rig(shared: ClothProfile) -> void:
	var rig := Skeleton3D.new()
	add_child(rig)
	for bone in ["Base","Tail","Fork","Whisker"]:
		var id := rig.add_bone(bone)
		if id%2:
			rig.set_bone_parent(id,id-1)
		rig.set_bone_rest(id,Transform3D(Basis.IDENTITY,Vector3.DOWN if id%2 else Vector3(id-1,0,0)))
	rig.reset_bone_poses()
	var mod := ClothRigModifier3D.new()
	rig.add_child(mod)
	mod.bone_name = "Base"
	mod.tip_bone_name = "Tail"
	mod.fixed_bones = ["Base"]
	mod.collision_exclusions = ["Tail"]
	mod.profile = shared
	var col := ClothCollider3D.new()
	mod.add_child(col)
	col.bone_name = "Tail"
	col.position = Vector3(0.2,0.4,0)
	col.shape = 1
	var skin := ClothMesh3D.new()
	rig.add_child(skin)
	skin.custom_skinning_bones = ["Base"]
	skin.profile = shared
	ui._edit(mod)
	ui.bone_paint.select(1)
	var camera := Camera3D.new()
	rig.add_child(camera)
	camera.position.z = 4
	var pixel := camera.unproject_position(Vector3(-1,-1,0))
	verify(ui._bone_overlay(camera,pixel) and mod.fixed_bones.has("Tail") and ui._bone_overlay(camera,pixel) and not mod.fixed_bones.has("Tail"),"viewport pin/unpin")
	ui._edit(null)
	var tools = ui.rig_tools
	tools.open_for(mod)
	tools._populate("fork")
	verify(tools.tree.get_root().get_child_count()==1,"filter")
	tools.hide()
	var map := BoneMap.new()
	map.profile = SkeletonProfileHumanoid.new()
	map.set_skeleton_bone_name("LeftHand","Whisker")
	verify(tools.resolve_name(rig,"LeftHand",map)=="Whisker","humanoid mapping")
	col.center = Vector3(0.1,0.12,0.17)
	for shape in [0,1,2]:
		col.shape = shape
		for axis in 3:
			col.axis = axis
			col.rotation = Vector3(0.4,0.6,0.7)
			var reflection: Dictionary = tools.mirror_transform(rig,col,"Whisker")
			var reflected: Transform3D = rig.get_bone_global_rest(3)*reflection.transform
			var ideal := Transform3D(Basis.FLIP_X,Vector3.ZERO)*rig.get_bone_global_rest(1)*col.transform
			var main := axis if shape==1 else (1 if shape==2 else 0)
			verify(reflected.basis.determinant()>0 and reflected.basis.get_scale().is_equal_approx(Vector3.ONE),"mirror basis")
			verify((reflected*Vector3(reflection.center)).is_equal_approx(ideal*col.center) and reflected.basis[main].is_equal_approx(ideal.basis[main]),"mirror center and axis")
	col.shape = 1
	col.axis = 1
	col.rotation = Vector3.ZERO
	var mirrored: Transform3D = tools.mirror_transform(rig,col,"Whisker").transform
	verify((rig.get_bone_global_rest(3) * mirrored).origin.is_equal_approx(Vector3(0.8,-0.6,0)),"mirror rest")
	var nodes := [mod,col,skin]
	var bad: Dictionary = tools.rebind_plan(rig,nodes,{"Tail":"Unknown"})
	verify(bad.has("error") and mod.bone_name==&"Base" and col.bone_name==&"Tail","missing target")
	verify(tools.rebind_plan(rig,nodes,{"Tail":"Whisker"}).has("error"),"invalid descendant")
	var plan: Dictionary = tools.rebind_plan(rig,nodes,{"Base":"Fork","Tail":"Whisker"})
	verify(plan.has("edits") and plan.edits.size()==3 and mod.capture_initial_pose(),"preflight")
	var history: EditorUndoRedoManager = ui.get_undo_redo()
	var stack := history.get_history_undo_redo(history.get_object_history_id(mod))
	tools.apply_edits(history,mod,plan.edits)
	verify(mod.initial_pose.is_empty() and col.bone_name==&"Whisker" and mod.fixed_bones.has("Fork") and mod.collision_exclusions.has("Whisker") and skin.custom_skinning_bones.has("Fork"),"batch")
	verify(stack.undo() and not mod.initial_pose.is_empty() and mod.bone_name==&"Base" and col.bone_name==&"Tail" and skin.custom_skinning_bones.has("Base"),"undo batch")
	verify(stack.redo() and mod.replace_bones({"Fork":"Base","Whisker":"Tail"}) and mod.collision_exclusions.has("Tail"),"redo and native rebind")
	stack.undo()
	tools.open_for(col)
	tools._switch(1)
	tools.chosen = "Whisker"
	tools._accept()
	var copy := mod.get_child(1) as ClothCollider3D
	verify(copy.bone_name == &"Whisker" and copy.transform.is_equal_approx(mirrored) and copy.center.is_equal_approx(Vector3(0.1,0.12,-0.17)),"capsule")
	rig.set_bone_pose_position(3,Vector3.DOWN*2)
	verify((rig.get_bone_global_pose(3)*copy.transform).origin.is_equal_approx(Vector3(0.8,-1.6,0)),"pose")
	verify(stack.undo() and mod.get_child_count()==1,"undo mirror")
	mod.additional_chains = ["Fork","Whisker"]
	mod.connection_mode = 3
	var data := mod.get_bone_preview()
	verify(data.positions.size()==4 and data.edges.size()>4 and data.fixed.count(1)==2 and data.excluded.count(1)==1,"preview network")
	var lines := PackedVector3Array()
	var fixed := PackedVector3Array()
	var excluded := PackedVector3Array()
	ui.gizmos._bone_geometry(mod,lines,fixed,excluded)
	verify(lines.size()>data.edges.size() and fixed.size()>6 and excluded.size()>4,"gizmo radii and marks")
	ui._edit(mod)
	for id in [ui.ProfileAction.HAIR,ui.ProfileAction.SKIRT,ui.ProfileAction.CAPE,ui.ProfileAction.SPRING]:
		ui._profile_action(id)
		var first := mod.profile
		verify(first!=shared and first.resource_name in ["Hair","Skirt","Cape","Spring"] and first.particle_speed_limit<=4,"template")
		ui._profile_action(id)
		var second := mod.profile
		var curve: String = "spring_contact_limit_curve" if id==ui.ProfileAction.SPRING else "angle_limit_curve"
		verify(first!=second and first.get(curve)!=null and first.get(curve)!=second.get(curve),"independent curves")
		verify(stack.undo() and mod.profile==first and stack.undo() and mod.profile==shared,"undo templates")
	ui._edit(null)
	rig.free()

func geometry(points: Array) -> ArrayMesh:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array(points)
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,a)
	return mesh

func _test() -> void:
	ui = get_tree().get_first_node_in_group(&"_cloth_sim_editor")
	var shared := ClothProfile.new()
	shared.surface_thickness_curve = Curve.new()
	shared.surface_thickness_curve.add_point(Vector2.ZERO)
	shared.surface_thickness_curve.add_point(Vector2.ONE)
	_rig(shared)
	var target := MeshInstance3D.new()
	target.name = "Demo"
	add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.name = "Fabric"
	target.add_child(cloth)
	cloth.owner = target
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.profile = shared
	ui._edit(cloth)
	ui.view = Camera3D.new()
	target.add_child(ui.view)
	ui.view.position.z = 3
	ui.cursor = ui.view.unproject_position(Vector3(0.05,-0.05,0))
	var front := [Vector3.ZERO,Vector3.RIGHT,Vector3.DOWN]
	var back := [Vector3.ZERO,Vector3.DOWN,Vector3.RIGHT]
	var layer := [Vector3(0,0,-0.001),Vector3(1,0,-0.001),Vector3(0,-1,-0.001)]
	target.mesh = geometry(front+[Vector3(-0.000001,0,0),Vector3.LEFT,Vector3.UP])
	ui._check_selection()
	verify(ui.adjacent[0].has(4) and not ui.connected[0].has(4),"smooth near seam only")
	cloth.weld_distance = 0
	ui._check_selection()
	verify(not ui.adjacent[0].has(4),"weld off")
	cloth.weld_distance = 0.00001
	target.mesh = geometry(front+back+layer)
	var extra := MeshInstance3D.new()
	extra.name = "Layer"
	target.add_child(extra)
	extra.mesh = geometry(front)
	cloth.additional_targets = ["../Layer"]
	ui.through.button_pressed = true
	ui._weight_action(12)
	ui.world_radius.value = 0.3
	ui.strength.value = 0.3
	ui._dab(false)
	ui._finish_stroke()
	verify(cloth.weights.size()==12 and cloth.weights.count(1.0)==11 and ui._surface_ids().size()==1,"connected brush on thin layers")
	ui._weight_action(12)
	ui.through.button_pressed = false
	cloth.additional_targets = []
	target.mesh = geometry(front+layer)
	ui._weight_action(5)
	ui._apply_attributes(PackedFloat32Array([1,1,1,1,1,1]), PackedInt32Array([0]), PackedByteArray())
	ui._weight_action(11)
	verify(ui.preview.result.islands.has(3),"unanchored island")
	ui.review.hide()
	target.mesh = geometry(front+back)
	ui._weight_action(5)
	ui._apply_attributes(PackedFloat32Array([1,1,1,1,1,1]), PackedInt32Array([0]), PackedByteArray([0,1,1,1,1,1]))
	target.mesh = geometry(back+front)
	ui._weight_action(11)
	verify(ui.preview.result.pins==PackedInt32Array([3]) and ui.preview.result.mask[3]==0,"opposed normals")
	ui.review.hide()
	target.mesh = geometry(front+front)
	ui._weight_action(5)
	ui._apply_attributes(PackedFloat32Array([1,1,1,1,1,1]), PackedInt32Array([0]), PackedByteArray([0,1,1,1,1,1]))
	target.mesh = geometry(front)
	ui._weight_action(11)
	verify(ui.preview.result.uncertain.has(0) and ui.preview.result.lost.has(0) and ui.preview.result.mask_errors==1 and ui.preview.result.dropped>0,"seam ambiguity")
	ui.review.hide()
	ui._weight_action(5)
	ui._apply_attributes(PackedFloat32Array([1,1,0.5]), PackedInt32Array([0]), PackedByteArray([0,1,1]))
	target.mesh.surface_set_material(0,StandardMaterial3D.new())
	ui._check_selection()
	verify(not ui._changed(),"material only")
	target.mesh = geometry([Vector3.RIGHT,Vector3.DOWN,Vector3.ZERO])
	ui._reimported([])
	ui._check_selection()
	verify(ui._changed(),"same-count drift")
	ui._dab(false)
	verify(cloth.weights[2]==0.5 and cloth.fixed_indices[0]==0,"blocked stroke")
	ui._weight_action(11)
	verify(ui.preview.result.status.begins_with("Reordered") and ui.preview.result.uncertain.is_empty(),"reorder")
	ui._accept_projection()
	ui.review.hide()
	var history: EditorUndoRedoManager = ui.get_undo_redo()
	var stack := history.get_history_undo_redo(history.get_object_history_id(cloth))
	verify(cloth.fixed_indices[0]==2 and cloth.weights[1]==0.5 and cloth.motion_mask[2]==0 and not ui._changed(),"project")
	verify(stack.undo() and cloth.fixed_indices[0]==0 and ui._changed() and stack.redo() and not ui._changed(),"undo reproject")
	ui._bake()
	verify(cloth.bake_data!=null,"bake")
	target.set_script(load("res://run.gd"))
	var packed := PackedScene.new()
	verify(packed.pack(target)==OK and ResourceSaver.save(packed,"res://demo.tscn")==OK,"save")
	ui._edit(null)
	target.free()
	print("M7_ASSEMBLE ",valid)
