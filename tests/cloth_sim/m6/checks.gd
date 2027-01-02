extends Node3D

var failures := 0

func verify(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		push_error(what)

func panel(stride := 0, morph := -1, frames := false) -> ArrayMesh:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var points := PackedVector3Array([Vector3.ZERO,Vector3.RIGHT,Vector3.DOWN,Vector3(1,-1,0)])
	a[Mesh.ARRAY_VERTEX] = points
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0,1,2,1,3,2])
	var mesh := ArrayMesh.new()
	var shapes := []
	if morph >= 0:
		mesh.add_blend_shape("Raise")
		mesh.blend_shape_mode = morph
		var b := []
		b.resize(Mesh.ARRAY_MAX)
		var changed := points.duplicate()
		for i in points.size():
			changed[i] = (points[i] if morph == Mesh.BLEND_SHAPE_MODE_NORMALIZED else Vector3.ZERO) + Vector3.FORWARD * 0.125
		b[Mesh.ARRAY_VERTEX] = changed
		if frames:
			var normals := PackedVector3Array()
			var rest := PackedFloat32Array()
			var rotated := PackedFloat32Array()
			for i in 4:
				normals.append(Vector3.BACK)
				rest.append_array([1,0,0,-1])
				rotated.append_array([0,1,0,-1] if i%2==0 else [-1,0,0,-1])
			a[Mesh.ARRAY_NORMAL] = normals
			b[Mesh.ARRAY_NORMAL] = normals
			a[Mesh.ARRAY_TANGENT] = rest
			b[Mesh.ARRAY_TANGENT] = rotated
		shapes.append(b)
	if stride:
		var bones := PackedInt32Array()
		var weights := PackedFloat32Array()
		for i in 4:
			for j in stride:
				bones.append(j)
				weights.append(1.0 / stride)
		a[Mesh.ARRAY_BONES] = bones
		a[Mesh.ARRAY_WEIGHTS] = weights
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,a,shapes,{},Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS if stride == 8 else 0)
	return mesh

func rendering(stride: int, morph: int) -> void:
	var rig := Skeleton3D.new()
	var skin := Skin.new()
	add_child(rig)
	for i in stride:
		rig.add_bone("Joint%d" % i)
		skin.add_named_bind("Joint%d" % i, Transform3D.IDENTITY)
		rig.set_bone_pose_position(i, Vector3(0.02 * i,0,0))
	var target := MeshInstance3D.new()
	var src := panel(stride,morph)
	target.mesh = src
	if stride:
		target.skin = skin
		target.skeleton = ".."
	rig.add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.use_partial_upload = true
	cloth.gpu_skinning = stride > 0
	cloth.gravity = 0
	cloth.blend_weight = 0
	target.add_child(cloth)
	for weight in [0.0,0.5,1.0]:
		if morph >= 0:
			target.set_blend_shape_value(0,weight)
		var err := cloth.advance(1.0/90)
		verify(err == OK,"attach %d %d %s %s" % [stride,morph,error_string(err),cloth.get_diagnostic()])
		if err != OK:
			break
		var points := cloth.get_positions()
		verify(absf(points[0].x - maxf(0,stride-1)*0.01)<0.0002,"bind order")
		if morph >= 0:
			verify(absf(points[0].z + weight*0.125)<0.0001,"live shape")
		if stride:
			verify(target.skin != skin and target.skin.get_bind_count()==stride+1 and not target.skeleton.is_empty(),"private skin")
			verify(target.mesh.surface_get_arrays(0)[Mesh.ARRAY_BONES].size()==4*stride,"native weights retained")
	cloth.blend_weight = 1
	verify(cloth.advance(1.0/90)==OK,"rigid slot")
	if stride and morph==-1:
		rig.set_bone_pose_scale(0,Vector3.ZERO)
		verify(cloth.advance(1.0/90)==OK and target.skin.get_bind_name(stride)=="Joint1","fallback rigid bind")
		rig.set_bone_pose_scale(0,Vector3.ONE)
		verify(cloth.advance(1.0/90)==OK and target.skin.get_bind_name(stride)=="Joint0","restored rigid bind")
	# Dummy storage explicitly discards skin-region writes. Read the real
	# buffer back on Vulkan, in all three executables.
	if stride and target.mesh!=src and RenderingServer.get_rendering_device()!=null:
		var gpu_bones: PackedInt32Array=target.mesh.surface_get_arrays(0)[Mesh.ARRAY_BONES]
		verify(gpu_bones[2*stride]==stride and gpu_bones[0]==0,"rigid free and native fixed binding")
	cloth.enabled = false
	verify(target.mesh==src and (not stride or target.skin==skin),"restore")
	if morph >= 0:
		verify(target.get_blend_shape_value(0)==1.0,"track retained")
	rig.free()

func rotated_shape(stride: int, gpu: bool) -> void:
	var rig := Skeleton3D.new()
	add_child(rig)
	var skin := Skin.new()
	for i in stride:
		rig.add_bone("Joint%d"%i)
		skin.add_named_bind("Joint%d"%i,Transform3D.IDENTITY)
		rig.set_bone_pose_rotation(i,Quaternion(Vector3.UP,PI/2))
	var target := MeshInstance3D.new()
	var src := panel(stride,Mesh.BLEND_SHAPE_MODE_NORMALIZED,true)
	target.mesh = src
	if stride:
		target.skin = skin
		target.skeleton = ".."
	rig.add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.gravity = 0
	cloth.stabilization_time = 0
	cloth.gpu_skinning = gpu
	target.add_child(cloth)
	var base: PackedVector3Array
	for weight in [0.0,0.5,1.0]:
		target.set_blend_shape_value(0,weight)
		var err := cloth.advance(1.0/90)
		verify(err==OK and target.mesh!=src,"morph frame %d %s %s"%[stride,gpu,cloth.get_diagnostic()])
		if err!=OK:
			break
		var points := cloth.get_positions()
		if weight==0:
			base = points
		for i in 4:
			# Map the captured +Z offset to the -Z shape used by panel().
			var axis := Vector3.LEFT if stride and i<2 else Vector3.FORWARD
			verify((points[i]-base[i]).distance_to(axis*weight*0.125)<0.0002,"reference center slot vs native morph %d"%i)
		if RenderingServer.get_rendering_device()!=null:
			var a := target.mesh.surface_get_arrays(0)
			var t: PackedFloat32Array = a[Mesh.ARRAY_TANGENT]
			for i in 2:
				var d := Vector3(t[i*4],t[i*4+1],t[i*4+2])
				verify(absf(d.length()-1)<0.001 and absf(d.dot(a[Mesh.ARRAY_NORMAL][i]))<0.001 and t[i*4+3]<0,"unit orthogonal morph tangent and sign")
	rig.free()

func rigid_frame(gpu: bool) -> Array:
	var rig := Skeleton3D.new()
	add_child(rig)
	var skin := Skin.new()
	var matrix := Basis(Vector3.UP,0.5).scaled(Vector3(-0.6,1.4,0.8))
	for i in 4:
		rig.add_bone("Joint%d"%i)
		skin.add_named_bind("Joint%d"%i,Transform3D(matrix if i==0 else Basis.IDENTITY,Vector3.ZERO))
	var target := MeshInstance3D.new()
	target.mesh = panel(4,Mesh.BLEND_SHAPE_MODE_NORMALIZED,true)
	target.skin = skin
	target.skeleton = ".."
	rig.add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.gravity = 0
	cloth.stabilization_time = 0
	cloth.gpu_skinning = gpu
	target.add_child(cloth)
	target.set_blend_shape_value(0,0.5)
	verify(cloth.advance(1.0/90)==OK,"mirrored slot zero")
	var a := target.mesh.surface_get_arrays(0)
	var t: PackedFloat32Array = a[Mesh.ARRAY_TANGENT]
	var basis := matrix if gpu else Basis.IDENTITY
	# Reapply the same xyz multiplication and unchanged w as skeleton.glsl.
	var frame := [(basis*a[Mesh.ARRAY_NORMAL][2]).normalized(),(basis*Vector3(t[8],t[9],t[10])).normalized(),t[11]]
	rig.free()
	return frame

func joined_skin(gpu: bool, mixed: bool) -> void:
	var rig := Skeleton3D.new()
	rig.name = "JoinedRig"
	add_child(rig)
	var skin := Skin.new()
	for i in 4:
		rig.add_bone("Joint%d"%i)
		skin.add_named_bind("Joint%d"%i,Transform3D.IDENTITY)
	var a := MeshInstance3D.new()
	var b := MeshInstance3D.new()
	b.position.x = 3
	b.rotation.y = PI/2
	for node in [a,b]:
		add_child(node)
		if mixed and node==a:
			node.mesh = panel()
		else:
			node.mesh = panel(4)
			node.skin = skin
			node.skeleton = node.get_path_to(rig)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.gravity = 0
	cloth.stabilization_time = 0
	cloth.prediction = false
	cloth.local_inertia = 1
	cloth.local_angular_speed_limit = 0
	cloth.animation_pose_ratio = 0
	cloth.gpu_skinning = gpu
	a.add_child(cloth)
	cloth.additional_targets = PackedStringArray([str(cloth.get_path_to(b))])
	verify(cloth.advance(1.0/90)==OK,"join skinned rig")
	var turn := Quaternion(Vector3.RIGHT,0.4)
	for i in 4:
		rig.set_bone_pose_rotation(i,turn)
	var err := cloth.advance(1.0/90)
	verify(err==OK,"joined rotation "+cloth.get_diagnostic())
	var points := cloth.get_positions()
	if points.size()==8:
		verify(points[2].distance_to(Vector3.DOWN if mixed else turn*Vector3.DOWN)<0.001,"primary skin frame")
		verify(points[6].distance_to(b.transform*(turn*Vector3.DOWN))<0.001,"rotated secondary skin frame")
	else:
		verify(false,"joined skin output")
	if mixed:
		cloth.solve_mode = ClothMesh3D.SOLVE_BATCH
		verify(cloth.advance(1.0/90)==OK and cloth.get_simulation_stats().queued==1,"queued secondary")
		var solved: int = cloth.get_simulation_stats().solved
		var prior_name := rig.name
		rig.name = "MissingJointRig"
		ClothMesh3D.flush_pending_mesh_cloths()
		verify(cloth.get_simulation_stats().solved==solved and cloth.get_simulation_stats().queued==0,"discard stale secondary rig")
		rig.name = prior_name
	cloth.enabled = false
	verify((mixed or a.get_node_or_null(a.skeleton)==rig) and b.get_node_or_null(b.skeleton)==rig,"restore sibling skeleton paths")
	a.free()
	b.free()
	rig.free()

func morph_after_simulation() -> void:
	var a := MeshInstance3D.new()
	add_child(a)
	a.mesh = panel(0,Mesh.BLEND_SHAPE_MODE_RELATIVE)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.gravity = 0
	cloth.stabilization_time = 0
	a.add_child(cloth)
	verify(cloth.advance(1.0/90)==OK,"shape rest")
	for i in 16:
		var weight := float(i)/15.0
		a.set_blend_shape_value(0,weight)
		verify(cloth.advance(1.0/90)==OK,"shape animation")
		for v in cloth.get_positions():
			verify(absf(v.z+weight*0.125)<0.00001,"shape added exactly once after simulation")
	a.free()

func multiple_targets() -> void:
	var a := MeshInstance3D.new()
	var b := MeshInstance3D.new()
	var first := panel()
	var second := panel()
	a.mesh = first
	b.mesh = second
	b.position.x = 1
	add_child(a)
	add_child(b)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	a.add_child(cloth)
	cloth.additional_targets = PackedStringArray([str(cloth.get_path_to(b))])
	cloth.reduction_mode = 1
	cloth.reduction_distance = 0.05
	cloth.weld_distance = 0.0001
	cloth.normal_alignment = 1
	var preview := cloth.get_proxy_preview()
	verify(not preview.is_empty() and preview.positions.size()==6,"shared seam")
	verify(cloth.bake()==OK,"joined bake")
	verify(cloth.request_build()==OK,"background join")
	for n in 240:
		if not cloth.is_building():
			break
		await get_tree().process_frame
	verify(cloth.advance(1.0/90)==OK and cloth.get_positions().size()==8,"two output mappings")
	verify(a.mesh!=first and b.mesh!=second,"publish both")
	verify(cloth.is_cache_hit(),"joined bake load")
	var other := ClothMesh3D.new()
	other.update_clock = ClothMesh3D.CLOCK_MANUAL
	b.add_child(other)
	verify(other.advance(0)==ERR_ALREADY_IN_USE,"exclusive secondary")
	other.free()
	a.scale = Vector3(-1,1,1)
	b.scale = a.scale
	b.position.x = -1
	verify(cloth.advance(1.0/90)==OK,"reflected joined surface")
	a.scale = Vector3(-1.1,1.1,1.1)
	b.scale = a.scale
	b.position.x = -1.1
	verify(cloth.advance(1.0/90)==OK,"continuous scale")
	for v in cloth.get_positions():
		verify(v.is_finite(),"finite reflected point")
	cloth.additional_targets = PackedStringArray()
	verify(a.mesh==first and b.mesh==second,"release both")
	verify(cloth.advance(0)==OK and b.mesh==second,"detach secondary")
	a.free()
	b.free()

func curved_rig(mirror: bool, twist: bool) -> Array:
	var rig := Skeleton3D.new()
	add_child(rig)
	rig.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
	if mirror:
		rig.scale = Vector3(-1,1,1)
	for i in 6:
		rig.add_bone("J%d"%i)
		if i%3:
			rig.set_bone_parent(i,i-1)
		var p := Vector3.RIGHT * (0.2 if i==3 else 0.0)
		if i%3:
			p = Vector3(0,-0.15,0.06 if i==5 else 0.0)
		rig.set_bone_rest(i,Transform3D(Basis.IDENTITY,p))
	rig.reset_bone_poses()
	var driver := ClothRigModifier3D.new()
	driver.mode = ClothRigModifier3D.BONE_CLOTH
	driver.bone_name = "J0"
	driver.tip_bone_name = "J2"
	driver.additional_chains = PackedStringArray(["J3","J5"])
	driver.connection_mode = 1
	driver.gravity = 0
	driver.stabilization_time = 0
	driver.local_inertia = 0
	driver.prediction = false
	driver.joint_rotation_blend = 1
	driver.surface_twist = twist
	rig.add_child(driver)
	verify(driver.capture_initial_pose(),"prepared curved rest")
	var samples := []
	rig.skeleton_updated.connect(func():
		samples.clear()
		for i in 6:
			samples.append(rig.get_bone_global_pose(i))
	)
	for step in 5:
		rig.reset_bone_poses()
		if step>=3:
			rig.set_bone_pose_position(3,Vector3(0.2,0,0.08))
		rig.advance(1.0/90)
		await get_tree().process_frame
		if step==2:
			for i in 6:
				verify(samples[i].origin.distance_to(rig.get_bone_global_rest(i).origin)<0.0001,"signed rest hinge")
	var result := samples.duplicate()
	rig.free()
	return result

func rig_checks() -> void:
	var normal := await curved_rig(false,true)
	var reflected := await curved_rig(true,true)
	var line := await curved_rig(false,false)
	for i in 6:
		verify(normal[i].origin.distance_to(reflected[i].origin)<0.0001,"mirror curved pose")
	verify(normal[2].basis.get_rotation_quaternion().angle_to(line[2].basis.get_rotation_quaternion())>0.001,"leaf face rotation")
	var rig := Skeleton3D.new()
	add_child(rig)
	rig.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
	for i in 5:
		rig.add_bone("Bone%d"%i)
		if i:
			rig.set_bone_parent(i,[0,0,1,1,3][i])
			rig.set_bone_rest(i,Transform3D(Basis.IDENTITY,Vector3(0.1 if i==3 else 0.0,-0.1,0)))
	rig.reset_bone_poses()
	var modifier := ClothRigModifier3D.new()
	modifier.mode = ClothRigModifier3D.BONE_CLOTH
	modifier.bone_name = "Bone0"
	modifier.include_descendants = true
	modifier.excluded_branches = PackedStringArray(["Bone3"])
	var collider := ClothCollider3D.new()
	collider.center = Vector3(0.2,0,0)
	collider.symmetry = 1
	modifier.add_child(collider)
	modifier.self_collision = true
	modifier.keep_on_disable = true
	rig.add_child(modifier)
	verify(modifier.get_simulation_bones()==PackedStringArray(["Bone0","Bone1","Bone2"]),"exclude branch")
	verify(not modifier.replace_bones({"Bone0":"Missing"}) and modifier.bone_name=="Bone0","atomic remap")
	verify(modifier.capture_initial_pose() and modifier.initial_pose.size()==3,"capture reusable pose")
	rig.advance(1.0/90)
	await get_tree().process_frame
	verify(modifier.get_last_steps()==1,"subtree advance")
	verify(modifier.get_collider_count()==2,"mirror sample")
	modifier.active = false
	rig.position.x = 0.1
	modifier.active = true
	rig.advance(1.0/90)
	await get_tree().process_frame
	rig.scale = Vector3(-1.15,1.15,1.15)
	rig.advance(1.0/90)
	await get_tree().process_frame
	verify(is_finite(modifier.get_max_speed()),"finite rescale")
	rig.free()

func shared_keep() -> void:
	var target := MeshInstance3D.new()
	add_child(target)
	var mesh := ArrayMesh.new()
	for x in [0,2]:
		var data := panel().surface_get_arrays(0)
		var points: PackedVector3Array = data[Mesh.ARRAY_VERTEX]
		for i in points.size():
			points[i].x += x
		data[Mesh.ARRAY_VERTEX] = points
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,data)
	target.mesh = mesh
	var pieces: Array[ClothMesh3D] = []
	for side in 2:
		var piece := ClothMesh3D.new()
		piece.update_clock = ClothMesh3D.CLOCK_MANUAL
		piece.keep_on_disable = true
		piece.solve_mode = ClothMesh3D.SOLVE_SERIAL
		var w := PackedFloat32Array()
		for i in 8:
			w.append(1 if i/4==side else 0)
		piece.weights = w
		target.add_child(piece)
		pieces.append(piece)
		verify(piece.advance(0)==OK,"attach shared")
	verify(pieces[0].advance(1.0/90)==OK,"initial shared")
	var private_mesh := target.mesh
	var prior: int = pieces[0].get_simulation_stats().steps
	pieces[0].enabled = false
	verify(pieces[1].advance(1.0/90)==OK and target.mesh==private_mesh,"shared remains active")
	pieces[0].enabled = true
	verify(pieces[1].advance(1.0/90)==OK and pieces[0].get_simulation_stats().steps==prior,"shared resume")
	verify(pieces[1].advance(1.0/90)==OK and pieces[0].get_simulation_stats().steps==prior+1,"shared resumed once")
	target.free()

func lifecycle() -> void:
	shared_keep()
	var a := MeshInstance3D.new()
	add_child(a)
	var src := panel()
	a.mesh = src
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.keep_on_disable = true
	cloth.use_project_clock = true
	var events := []
	cloth.build_completed.connect(func(ok): events.append("built" if ok else "failed"))
	cloth.mesh_changed.connect(func(on): events.append("attached" if on else "released"))
	cloth.pre_simulation.connect(func(): events.append("pre"))
	cloth.post_simulation.connect(func(): events.append("post"))
	a.add_child(cloth)
	var zone := ClothWindZone3D.new()
	zone.additive = true
	add_child(zone)
	cloth.discover_wind = true
	cloth.wind_path = cloth.get_path_to(zone)
	ProjectSettings.set_setting("physics/cloth_sim/frequency",60)
	ProjectSettings.set_setting("physics/cloth_sim/max_steps",2)
	verify(cloth.advance(0.1)==OK and cloth.get_last_steps()==2,"project budget")
	await get_tree().process_frame
	verify(events==["built","attached","pre","post"],"main-thread ordering %s"%[events])
	events.clear()
	ProjectSettings.set_setting("physics/cloth_sim/time_scale",0.0)
	verify(cloth.advance(0.1)==OK and cloth.get_last_steps()==0,"global pause")
	ProjectSettings.set_setting("physics/cloth_sim/time_scale",1.0)
	cloth.enabled = false
	verify(a.mesh==src,"Keep detaches")
	a.position.x = 5
	cloth.enabled = true
	verify(cloth.advance(0.1)==OK and cloth.get_last_steps()==0,"Keep resumes")
	zone.free()
	await get_tree().process_frame
	verify(not events.has("built"),"Keep retains solver")
	cloth.use_project_clock = false
	cloth.frequency = 120
	verify(cloth.advance(1.0/60)==OK and cloth.get_last_steps()==2,"node override")
	var output := a.mesh
	cloth.reset_to_pose()
	verify(a.mesh==src and cloth.advance(1.0/60)==OK and a.mesh==output,"reset restores source and reuses writer")
	ProjectSettings.set_setting("physics/cloth_sim/time_scale",0.0)
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL_UNSCALED
	verify(cloth.advance(1.0/120)==OK and cloth.get_last_steps()==1,"unscaled ignores global pause")
	ProjectSettings.set_setting("physics/cloth_sim/time_scale",1.0)
	a.free()

func wind_output(auto: bool, explicit: bool) -> Vector3:
	var target := MeshInstance3D.new()
	target.mesh = panel()
	add_child(target)
	var zone := ClothWindZone3D.new()
	zone.strength = 10
	zone.turbulence = 0
	zone.additive = true
	add_child(zone)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.gravity = 0
	cloth.wind_influence = 1
	cloth.stabilization_time = 0
	cloth.discover_wind = auto
	target.add_child(cloth)
	if explicit:
		cloth.wind_path = cloth.get_path_to(zone)
	for i in 10:
		verify(cloth.advance(1.0/90)==OK,"wind sample")
	var tip := cloth.get_positions()[3]
	zone.free()
	target.free()
	return tip

func staged() -> void:
	var target := MeshInstance3D.new()
	add_child(target)
	var grid := PlaneMesh.new()
	grid.orientation = PlaneMesh.FACE_Z
	grid.subdivide_width = 8
	grid.subdivide_depth = 8
	target.mesh = grid
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.reduction_mode = 1
	cloth.reduction_distance = 0.26
	target.add_child(cloth)
	var preview := cloth.get_proxy_preview()
	verify(not preview.is_empty() and preview.positions.size()<100,"staged simplification")
	verify(cloth.bake()==OK and cloth.advance(1.0/90)==OK and cloth.is_cache_hit(),"staged cache")
	verify(cloth.get_particle_count()==preview.positions.size(),"staged particle count")
	target.free()

func custom_skin() -> void:
	var rig := Skeleton3D.new()
	add_child(rig)
	rig.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
	rig.add_bone("Pin")
	rig.add_bone("Guide")
	rig.set_bone_rest(1,Transform3D(Basis.IDENTITY,Vector3.DOWN))
	rig.reset_bone_poses()
	var target := MeshInstance3D.new()
	target.mesh = panel()
	rig.add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.gravity = 0
	cloth.stabilization_time = 0
	cloth.prediction = false
	cloth.max_displacement = 0.001
	cloth.motion_stiffness = 1
	cloth.custom_skinning_bones = PackedStringArray(["Guide"])
	target.add_child(cloth)
	verify(cloth.advance(0)==OK,"custom binding")
	rig.set_bone_pose_position(1,Vector3(0,-1,0.08))
	for i in 4:
		verify(cloth.advance(1.0/90)==OK,"sample custom joint")
	var result := cloth.get_positions()
	verify(result[0].z==0 and result[2].z>0.07,"custom joint affects movable proxy")
	cloth.blend_weight = 0
	verify(cloth.advance(1.0/90)==OK and absf(cloth.get_positions()[2].z)<0.00001,"custom zero blend returns to native pose")
	rig.free()

func partner_lifetime() -> void:
	var actors: Array[Skeleton3D] = []
	for side in 2:
		var rig := Skeleton3D.new()
		actors.append(rig)
		add_child(rig)
		rig.position.z = side*0.003
		rig.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
		for i in 6:
			rig.add_bone("J%d"%i)
			if i%3:
				rig.set_bone_parent(i,i-1)
			rig.set_bone_rest(i,Transform3D(Basis.IDENTITY,Vector3(0.2*(i/3),0,0) if not i%3 else Vector3.DOWN*0.15))
		rig.reset_bone_poses()
		var driver := ClothRigModifier3D.new()
		driver.mode = ClothRigModifier3D.BONE_CLOTH
		driver.bone_name = "J0"
		driver.tip_bone_name = "J2"
		driver.additional_chains = PackedStringArray(["J3","J5"])
		driver.connection_mode = 1
		driver.surface_twist = true
		driver.frequency = 90 if side==0 else 60
		rig.add_child(driver)
		rig.advance(1.0/60)
	await get_tree().process_frame
	var first := actors[0].get_child(0) as ClothRigModifier3D
	var other := actors[1].get_child(0) as ClothRigModifier3D
	first.collision_partner = first.get_path_to(other)
	other.set_frozen(true)
	actors[0].advance(1.0/90)
	await get_tree().process_frame
	verify(first.get_last_steps()>0 and is_finite(first.get_max_speed()),"held partner across clocks")
	actors[1].free()
	actors[0].advance(1.0/90)
	await get_tree().process_frame
	verify(first.get_last_steps()>0 and is_finite(first.get_max_speed()),"partner deletion")
	actors[0].free()

func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--render-probe="):
			var probe := preload("res://render_probe.gd").new()
			add_child(probe)
			var ok: bool = await probe.run(arg.trim_prefix("--render-probe="))
			print("M6_RENDER ",ok)
			get_tree().quit(int(not ok))
			return
	custom_skin()
	await partner_lifetime()
	var no_wind := wind_output(false,false)
	var automatic := wind_output(true,false)
	verify(no_wind.distance_to(automatic)>0.00001,"automatic wind")
	verify(automatic.distance_to(wind_output(true,true))<0.00001,"wind deduplication")
	verify(automatic.distance_to(wind_output(false,true))<0.00001,"explicit wind")
	staged()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--trace="):
			var replay := preload("res://replay.gd").new()
			add_child(replay)
			verify(await replay.run(arg.trim_prefix("--trace=")), "reference replay")
			replay.free()
	await rig_checks()
	await lifecycle()
	morph_after_simulation()
	if RenderingServer.get_rendering_device()!=null:
		var cpu := rigid_frame(false)
		var shader := rigid_frame(true)
		verify(cpu[0].distance_to(shader[0])<0.001 and cpu[1].distance_to(shader[1])<0.001 and cpu[2]==shader[2],"rigid inverse cancels nonuniform mirrored bind")
	rotated_shape(0,false)
	for gpu in [false,true]:
		rotated_shape(4,gpu)
		joined_skin(gpu,false)
		joined_skin(gpu,true)
	for instance in [ClothProfile.new(),ClothRigModifier3D.new(),ClothMesh3D.new()]:
		for info in instance.get_property_list():
			if info.name in ["teleport_mode","normal_axis"]:
				instance.set(info.name,2)
				verify(info.hint==PROPERTY_HINT_ENUM and typeof(instance.get(info.name))==TYPE_INT and instance.get(info.name)==2,"enum round trip")
		if instance is Node:
			instance.free()
	await multiple_targets()
	await get_tree().process_frame
	for stride in [0,4,8]:
		for mode in [-1,Mesh.BLEND_SHAPE_MODE_NORMALIZED,Mesh.BLEND_SHAPE_MODE_RELATIVE]:
			rendering(stride,mode)
	await get_tree().process_frame
	print("M6_OK" if failures==0 else "M6 failures %d" % failures)
	get_tree().quit(failures)
