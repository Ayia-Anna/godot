extends Node3D

# Timings are diagnostic. Read back only after the timed range.
func mesh(stride: int) -> ArrayMesh:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var pos := PackedVector3Array()
	var indices := PackedInt32Array()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var normals := PackedVector3Array()
	var uv := PackedVector2Array()
	for y in 32:
		for x in 32:
			var i := y*32+x
			var u := Vector2(float(x)/31,float(y)/31)
			pos.append(Vector3(u.x-0.5,0.5-u.y,0))
			uv.append(u)
			normals.append(Vector3.BACK)
			if x<31 and y<31:
				indices.append_array([i,i+1,i+32,i+1,i+33,i+32])
			for b in stride:
				bones.append(b)
				weights.append(1.0/stride)
	a[Mesh.ARRAY_VERTEX] = pos
	a[Mesh.ARRAY_NORMAL] = normals
	a[Mesh.ARRAY_TEX_UV] = uv
	a[Mesh.ARRAY_INDEX] = indices
	a[Mesh.ARRAY_BONES] = bones
	a[Mesh.ARRAY_WEIGHTS] = weights
	var result := ArrayMesh.new()
	result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,a,[],{},Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS if stride==8 else 0)
	var mat := StandardMaterial3D.new()
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.albedo_color = Color(0.14,0.65,0.8)
	mat.roughness = 0.6
	result.surface_set_material(0,mat)
	return result

func run(folder: String) -> bool:
	var camera := Camera3D.new()
	camera.position = Vector3(0.35,0.2,1.4)
	add_child(camera)
	camera.look_at(Vector3.ZERO)
	var sun := DirectionalLight3D.new()
	sun.light_energy = 0.22
	sun.directional_shadow_max_distance = 4.0
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.rotation_degrees = Vector3(-25,30,0)
	add_child(sun)
	var lamp := OmniLight3D.new()
	lamp.position = Vector3(-1.0,0.9,1.25)
	lamp.light_energy = 6
	lamp.omni_range = 5
	lamp.shadow_enabled = true
	lamp.shadow_bias = 0.02
	add_child(lamp)
	var wall := MeshInstance3D.new()
	wall.mesh = BoxMesh.new()
	wall.scale = Vector3(2.8,2,0.1)
	wall.position.z = -0.25
	add_child(wall)
	var vp := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp,true)
	ClothMesh3D.set_profiling_enabled(true)
	var ok := true
	for stride in [4,8]:
		var reference: PackedVector3Array
		var native_image: Image
		var simulated_image: Image
		for mode in [-1,0,1,2]:
			var rig := Skeleton3D.new()
			add_child(rig)
			var skin := Skin.new()
			for b in stride:
				rig.add_bone("Bone%d"%b)
				skin.add_named_bind("Bone%d"%b,Transform3D.IDENTITY)
			var target := MeshInstance3D.new()
			target.mesh = mesh(stride)
			target.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
			target.skeleton = ".."
			target.skin = skin
			target.position.x = 0.04
			rig.add_child(target)
			var cloth := ClothMesh3D.new()
			cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
			cloth.gpu_skinning = mode>0
			cloth.use_partial_upload = mode==2
			cloth.solve_mode = ClothMesh3D.SOLVE_SERIAL
			var mask := PackedFloat32Array()
			mask.resize(1024)
			for i in range(768,1024):
				mask[i] = 1.0
			cloth.weights = mask
			cloth.blend_weight = 0
			target.add_child(cloth)
			var rows := []
			var tag := "%d_%d"%[stride,mode]
			for tick in 88:
				var start := Time.get_ticks_usec()
				for b in stride:
					var t: float = 0.1*b+tick*0.08
					rig.set_bone_pose_position(b,Vector3(0.03*sin(t),0,0))
					rig.set_bone_pose_rotation(b,Quaternion(Vector3.UP,0.2*cos(t)))
				if mode>=0:
					if tick==12:
						cloth.blend_weight = 1
					if cloth.advance(1.0/90)!=OK:
						return false
				var cpu := Time.get_ticks_usec()-start
				await RenderingServer.frame_post_draw
				var data := ClothMesh3D.take_performance_stats()
				if tick>=28:
					rows.append([cpu,RenderingServer.viewport_get_measured_render_time_gpu(vp)*1000.0,data.upload_bytes])
				if tick==10 or tick==87:
					var shot := get_viewport().get_texture().get_image()
					if shot.save_png(folder.path_join("%s_%02d.png"%[tag,tick]))!=OK:
						return false
					if tick==87 and mode==0:
						simulated_image = shot
					elif tick==87 and mode>0:
						var active_error := simulated_image.compute_image_metrics(shot,false)
						print("M6_ACTIVE ",tag," ",active_error)
						ok = ok and float(active_error.mean)<0.1
					if tick==10:
						if mode<0:
							native_image = shot
						else:
							var error: Dictionary = native_image.compute_image_metrics(shot,false)
							print("M6_IMAGE ",tag," ",error)
							ok = ok and float(error.mean)<0.02
			if mode==0:
				reference = cloth.get_positions()
			elif mode>0:
				var diff := 0.0
				var pts := cloth.get_positions()
				for i in pts.size():
					diff = maxf(diff,pts[i].distance_to(reference[i]))
				ok = ok and pts.size()==1024 and diff<0.00001
			if mode==2:
				var lit := get_viewport().get_texture().get_image()
				target.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				await RenderingServer.frame_post_draw
				var unshadowed := get_viewport().get_texture().get_image()
				unshadowed.save_png(folder.path_join(tag+"_off.png"))
				var delta := lit.compute_image_metrics(unshadowed,false)
				print("M6_SHADOW ",tag," ",delta)
				ok = ok and delta.mean>0.5
			var stats := []
			for i in 3:
				var values := []
				for row in rows:
					values.append(row[i])
				values.sort()
				stats.append([values[29],values[56],values[59]])
			print("M6_UPLOAD ",tag," ",stats)
			cloth.enabled = false
			rig.free()
			await get_tree().process_frame
	ClothMesh3D.set_profiling_enabled(false)
	return ok
