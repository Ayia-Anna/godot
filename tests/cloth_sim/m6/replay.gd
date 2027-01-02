extends Node

var rigs: Array[Skeleton3D] = []
var tips := PackedVector3Array([Vector3.ZERO,Vector3.ZERO,Vector3.ZERO])

func capture(i: int) -> void:
	tips[i] = rigs[i].to_global(rigs[i].get_bone_global_pose(3).origin)

func run(path: String) -> bool:
	var csv := FileAccess.open(path,FileAccess.READ)
	if not csv:
		return false
	csv.get_csv_line()
	for i in 3:
		var rig := Skeleton3D.new()
		rigs.append(rig)
		rig.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
		add_child(rig)
		for b in 4:
			rig.add_bone("Link%d"%b)
			if b:
				rig.set_bone_parent(b,b-1)
				rig.set_bone_rest(b,Transform3D(Basis.IDENTITY,Vector3.DOWN*0.2))
		rig.reset_bone_poses()
		var driver := ClothRigModifier3D.new()
		driver.mode = ClothRigModifier3D.BONE_CLOTH
		driver.bone_name = "Link0"
		driver.tip_bone_name = "Link3"
		driver.movement_smoothing = 0.4
		driver.world_linear_speed_limit = 5
		driver.particle_speed_limit = 4
		driver.world_angular_speed_limit = 720
		driver.damping = 0.1
		driver.animation_pose_ratio = 0.5*i
		rig.add_child(driver)
		rig.skeleton_updated.connect(capture.bind(i))
	await get_tree().process_frame
	var ok := true
	for rate in [30,60,90,120]:
		var squares := [0.0,0.0,0.0]
		var peaks := [0.0,0.0,0.0]
		var worst := [0,0,0]
		for frame in 180:
			var row := csv.get_csv_line()
			if row.size()!=13 or int(row[0])!=rate or int(row[1])!=frame:
				return false
			for rig in rigs:
				var driver := rig.get_child(0) as ClothRigModifier3D
				rig.position.x = float(row[3])
				rig.rotation_degrees.z = float(row[4])
				rig.reset_bone_poses()
				rig.set_bone_pose_rotation(1,Quaternion(Vector3.BACK,deg_to_rad(float(row[5]))))
				driver.time_scale = float(row[6])
				if frame==0 or frame==130:
					driver.reset_to_pose()
				rig.advance(float(row[2]))
			await get_tree().process_frame
			for i in 3:
				var expected := Vector3(float(row[7+2*i]),float(row[8+2*i]),0)
				var error := expected.distance_to(tips[i])
				squares[i] += error*error
				if error>peaks[i]:
					peaks[i] = error
					worst[i] = frame
		for i in 3:
			var rms := sqrt(squares[i]/180.0)
			print("M6_TRACE ",rate," ",i*0.5," ",rms," ",peaks[i]," ",worst[i])
			ok = ok and rms<=0.025 and peaks[i]<=0.06
	return ok
