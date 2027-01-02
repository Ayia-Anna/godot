extends MeshInstance3D

func _check_pin() -> bool:
	var rig := Skeleton3D.new()
	add_child(rig)
	rig.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
	for i in 6:
		rig.add_bone("Part%d" % i)
		if i:
			rig.set_bone_parent(i,i-1)
		rig.set_bone_rest(i,Transform3D(Basis.IDENTITY,Vector3.DOWN * 0.2))
	rig.reset_bone_poses()
	var cloth := ClothRigModifier3D.new()
	cloth.bone_name = "Part0"
	cloth.tip_bone_name = "Part5"
	cloth.fixed_bones = ["Part3"]
	rig.add_child(cloth)
	var ok := cloth.build()
	var preview := cloth.get_bone_preview()
	ok = ok and preview.edges.size()==10 and preview.fixed.count(1)==2
	ok = ok and preview.depth[3]==0 and is_equal_approx(preview.depth[4],0.5) and preview.depth[5]==1
	rig.advance(1.0/90)
	await get_tree().process_frame
	rig.set_bone_pose_position(3,Vector3(0.1,-0.2,0))
	rig.advance(1.0/90)
	await get_tree().process_frame
	var links := cloth.get_connection_lines()
	ok = ok and links.size()==10 and is_equal_approx(links[5].x,0.1) and is_equal_approx(links[6].x,0.1)
	rig.reset_bone_poses()
	cloth.fixed_bones = []
	var cleared := cloth.get_bone_preview()
	ok = ok and cleared.fixed.count(1)==1 and is_equal_approx(cleared.depth[3],0.6)
	rig.free()
	print("M7_PIN ",ok)
	return ok

func _ready() -> void:
	var pins_ok := await _check_pin()
	var cloth: ClothMesh3D = $Fabric
	var ok := pins_ok and cloth.fixed_indices == PackedInt32Array([2]) and cloth.motion_mask == PackedByteArray([1,1,0]) and cloth.weights == PackedFloat32Array([1,0.5,1])
	ok = ok and cloth.bake_data != null and cloth.profile.surface_thickness_curve != null
	ok = ok and cloth.has_meta(&"_cloth_selection") == OS.has_feature("editor")
	var source := mesh
	for i in 4:
		ok = cloth.advance(1.0/90)==OK and ok
	cloth.update_clock = ClothMesh3D.CLOCK_PROCESS
	ok = ok and cloth.advance(1.0/90)==ERR_UNAVAILABLE
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	ok = ok and cloth.advance(1.0/90)==OK
	cloth.target_path = NodePath()
	ok = ok and mesh == source
	cloth.target_path = ".."
	ok = ok and cloth.advance(1.0/90)==OK
	if EngineDebugger.is_active():
		await get_tree().create_timer(12.0).timeout
	print("M7_RUNTIME ",ok)
	get_tree().quit(0 if ok else 1)
