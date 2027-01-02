extends "res://fold.gd"

# The fold and skirt fixtures are shared with M4.5, including bind data,
# thickness and both strokes. Automatic steps use --fixed-fps 90.
var patterns := {}
var output := ""
var viewport_id: RID

func pattern(count: int, variant := 0) -> Dictionary:
	var key := Vector2i(count,variant)
	if patterns.has(key):
		return patterns[key]
	var cols := 20 if count < 400 else int(sqrt(count))
	var rows := ceili(count / float(cols))
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var points := PackedVector3Array()
	var colors := PackedColorArray()
	var ids := PackedInt32Array()
	var weights := PackedFloat32Array()
	var triangles := PackedInt32Array()
	for i in count:
		var x := i % cols
		var y := floori(i / float(cols))
		var u := x / float(cols-1)
		var t := y / float(rows-1)
		var width := 0.26+(0.12-variant*0.04)*t
		points.append(Vector3((u-0.5)*width,0.19-0.38*t,0.012*t*sin(4*TAU*u)))
		colors.append(Color("fbd180") if t>0.93 else Color("26bace").lerp(Color("523d9d"),t))
		ids.append_array([0,1,0,0])
		weights.append_array([1.0-t,t,0,0])
		if x+1<cols and i+cols<count:
			triangles.append_array([i,i+1,i+cols])
			if i+cols+1<count:
				triangles.append_array([i+1,i+cols+1,i+cols])
	a[Mesh.ARRAY_VERTEX]=points
	a[Mesh.ARRAY_COLOR]=colors
	a[Mesh.ARRAY_BONES]=ids
	a[Mesh.ARRAY_WEIGHTS]=weights
	a[Mesh.ARRAY_INDEX]=triangles
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,a)
	var mat := StandardMaterial3D.new()
	mat.cull_mode=BaseMaterial3D.CULL_DISABLED
	mat.vertex_color_use_as_albedo=true
	mat.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.surface_set_material(0,mat)
	var skin := Skin.new()
	for i in 2:
		skin.add_bind(i, Transform3D.IDENTITY)
	patterns[key]={"mesh":mesh,"skin":skin}
	return patterns[key]

func garment(count: int, mode: int, reduced := false, attach := true) -> Dictionary:
	var item := pattern(count)
	var rig := Skeleton3D.new()
	add_child(rig)
	rig.add_bone("Base")
	rig.add_bone("Hem")
	var target := MeshInstance3D.new()
	target.name="Cape"
	target.skeleton=".."
	target.mesh=item.mesh
	target.skin=item.skin
	rig.add_child(target)
	var cloth: ClothMesh3D
	if mode>=0:
		cloth=ClothMesh3D.new()
		cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
		check(cloth.solve_mode==3, "default must be Auto")
		if mode!=3:
			cloth.solve_mode=mode
		if reduced:
			cloth.reduction_distance=0.045
		target.add_child(cloth)
		if attach:
			check(cloth.advance(0)==OK, "bind cape")
			check(cloth.get_particle_count()<count if reduced else cloth.get_particle_count()==count,"proxy count")
	return {"rig":rig,"target":target,"cloth":cloth,"lining":null,"kind":"cape"}

func pose(actor: Dictionary, tick: int) -> void:
	var rig: Skeleton3D=actor.rig
	if actor.kind=="cape":
		rig.set_bone_pose_position(1,Vector3(0.035*sin(tick*0.14),0,0.045*sin(tick*0.21)))
		rig.set_bone_pose_rotation(0,Quaternion(Vector3.UP,0.15*sin(tick*0.12)))
	else:
		var phase := maxf(0,tick-12)*TAU/25.0
		var stroke := 0.026 if tick<37 else 0.034
		rig.set_bone_pose_position(1, Vector3(0,0,-stroke*(1-cos(phase))))

func threshold_probe() -> void:
	for count in [299,300,301,1024,2048,4096,8192]:
		var group := [garment(count,0),garment(count,1),garment(count,3)]
		var times := [[],[],[]]
		for tick in 72:
			for j in 3:
				var i: int=(tick+j)%3
				var actor: Dictionary=group[i]
				var c: ClothMesh3D=actor.cloth
				pose(actor,tick)
				var start := Time.get_ticks_usec()
				var code := c.advance(DT)
				var us := Time.get_ticks_usec()-start
				check(code==OK and c.get_last_steps()==1 and c.get_simulation_stats().queued==0,"direct advance")
				if tick>=12:
					times[i].append(us)
			for i in [1,2]:
				check(group[0].cloth.get_positions()==group[i].cloth.get_positions() and group[0].cloth.get_particle_velocities()==group[i].cloth.get_particle_velocities(),"prediction ranges %d"%count)
		var auto: Dictionary=group[2].cloth.get_simulation_stats()
		check(auto.resolved_mode==(1 if count>=group[2].cloth.auto_split_threshold else 0),"split decision")
		check(group[1].cloth.get_simulation_stats().parallel_ranges>0,"forced split")
		print("M5_SPLIT ",JSON.stringify({"vertices":count,"auto_mode":auto.resolved_mode,"times":times}))
		for actor in group:
			actor.rig.free()

func _ready() -> void:
	# Export templates may disable scene path overrides. Enter the test
	# from the project's own main scene, without changing engine options.
	if "--boundaries" in OS.get_cmdline_user_args():
		get_tree().change_scene_to_file.call_deferred("res://boundaries.tscn")
		return
	viewport_id=get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(viewport_id,true)
	var camera := Camera3D.new()
	camera.projection=Camera3D.PROJECTION_ORTHOGONAL
	camera.size=2.50
	camera.position.z=3
	add_child(camera)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--output="):
			output=arg.trim_prefix("--output=")
	if "--probe" in OS.get_cmdline_user_args():
		threshold_probe()
	if "--bench" in OS.get_cmdline_user_args() or "--quick" in OS.get_cmdline_user_args():
		var quick := "--quick" in OS.get_cmdline_user_args()
		ClothMesh3D.set_profiling_enabled(true)
		await policy_checks()
		for count in ([1,10] if quick else [1,10,30]):
			await lifecycle(count)
			for test in [["native",-1],["cape",0],["reduced",0],["reduced",3],["cape",1],["cape",2],["cape",3],["fold",0],["fold",3],["skirt",0],["skirt",3]]:
				await run_case(count,test[0],test[1],12 if quick else 120)
		ClothMesh3D.set_profiling_enabled(false)
	print("M5_RESULT ",JSON.stringify(failures))
	get_tree().quit(int(not failures.is_empty()))

func arrange(actor: Dictionary,index: int,count: int) -> void:
	var cols := 1 if count==1 else ceili(sqrt(count*16.0/9.0))
	var rows := ceili(count/float(cols))
	get_viewport().get_camera_3d().size=maxf(rows*0.54,cols*0.54*9.0/16)
	actor.rig.position=Vector3((index%cols-(cols-1)*0.5)*0.54,((rows-1)*0.5-floori(index/float(cols)))*0.54,0)

func start_group(count: int, kind: String, mode: int) -> Array:
	var group := []
	for j in count:
		var actor := fixture(kind,mode) if kind in ["fold","skirt"] else garment(300,mode,kind=="reduced",false)
		arrange(actor,j,count)
		for c in [actor.cloth,actor.lining]:
			if c:
				c.update_clock = ClothMesh3D.CLOCK_PROCESS
		for c in [actor.cloth,actor.lining]:
			if c:
				check(c.advance(0)==OK,"attach automatic target "+kind+" "+c.get_diagnostic())
				if actor.kind=="cape":
					check(c.get_particle_count()<300 if kind=="reduced" else c.get_particle_count()==300,"proxy count")
		group.append(actor)
	return group

func destroy(group: Array) -> void:
	for actor in group:
		actor.rig.free()
	group.clear()

func memory_sample() -> Array:
	return [int(Performance.get_monitor(Performance.MEMORY_STATIC)),int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED))]

func run_case(count: int, kind: String, mode: int, samples: int) -> void:
	await get_tree().process_frame
	var group := start_group(count,kind,mode)
	var rows := []
	var particles := 0
	var before := []
	for actor in group:
		if actor.cloth:
			particles+=actor.cloth.get_particle_count()
			before.append(actor.cloth.get_simulation_stats().steps)
		if actor.lining:
			particles+=actor.lining.get_particle_count()
	var work_hash := HashingContext.new()
	work_hash.start(HashingContext.HASH_SHA256)
	var images := []
	var routes := {}
	var point_contacts := 0
	var max_width := 0
	var timed_contacts := 0
	var warmup := 24
	var tag := "%s_%d_%d"%[kind,count,mode]
	ClothMesh3D.take_performance_stats()
	# Keep full readback and image comparisons outside the timed interval.
	var timed_end := warmup+samples
	var worst := 0
	var replay_samples := maxi(samples,54)
	for tick in timed_end+warmup+replay_samples:
		# Replay the initial contact strokes from rest. With zero gravity the
		# lining can settle clear of the outer layer after several cycles.
		if tick==timed_end:
			for i in rows.size():
				if rows[i].frame_us>rows[worst].frame_us:
					worst=i
			for j in count:
				if group[j].cloth:
					check(group[j].cloth.get_simulation_stats().steps==before[j]+timed_end,"timed steps "+tag)
			destroy(group)
			group=start_group(count,kind,mode)
			for j in count:
				if group[j].cloth:
					before[j]=group[j].cloth.get_simulation_stats().steps
		var local_tick := tick if tick<timed_end else tick-timed_end
		var start := Time.get_ticks_usec()
		for j in count:
			pose(group[j],local_tick+j%6)
		await RenderingServer.frame_post_draw
		var render_end := Time.get_ticks_usec()
		var metrics := ClothMesh3D.take_performance_stats()
		if tick>=warmup and tick<timed_end:
			if kind in ["fold","skirt"]:
				timed_contacts+=group[0].cloth.get_simulation_stats().point_face
			var mem := memory_sample()
			metrics["static_bytes"]=mem[0]
			metrics["video_bytes"]=mem[1]
			metrics["draws"]=int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
			metrics["gpu_us"]=RenderingServer.viewport_get_measured_render_time_gpu(viewport_id)*1000.0
			metrics["post_draw_us"]=render_end-start
			rows.append(metrics)
		if tick>=timed_end+warmup:
			for j in count:
				var actor: Dictionary=group[j]
				for c in [actor.cloth,actor.lining]:
					if not c:
						continue
					var stats: Dictionary=c.get_simulation_stats()
					check(stats.accepted==stats.solved and stats.queued==0 and c.get_last_steps()==1,"sequence "+tag)
					check(c.get_effective_weight()>0.9999,"blend "+tag)
					if c==actor.cloth:
						check(stats.steps==before[j]+local_tick+1,"missed automatic tick "+tag)
					var route: int=stats.resolved_mode
					routes[route]=routes.get(route,0)+1
					max_width=maxi(max_width,stats.batch_width)
					point_contacts+=stats.point_face
					work_hash.update(c.get_positions().to_byte_array())
					work_hash.update(c.get_particle_velocities().to_byte_array())
					work_hash.update(var_to_bytes([stats.point_face,stats.edge_edge,stats.intersections,stats.peak_m]))
			var index := local_tick-warmup
			if index in [7,26,43] or absi(index-worst)<=1:
				var img := get_viewport().get_texture().get_image()
				var name := tag+"_"+str(index)+".png"
				check(img.get_size()==Vector2i(1280,720) and img.save_png(output.path_join(name))==OK,"image "+tag)
				if index in [7,26,43]:
					images.append(name)
		await get_tree().process_frame
		if tick>=warmup and tick<timed_end:
			metrics["frame_us"]=Time.get_ticks_usec()-start
	if mode==3:
		check(routes.size()==1 and routes.has(2 if count>1 else 0),"Auto selection "+tag+" "+str(routes))
	if count>1 and mode in [2,3]:
		check(max_width==count,"batch width "+tag+" "+str(max_width))
	if kind in ["fold","skirt"]:
		check(point_contacts>0 and timed_contacts>0,"contacts "+tag)
	var result := {"kind":kind,"count":count,"mode":mode,"rows":rows,"particles":particles,"routes":routes,"width":max_width,"hits":point_contacts,"timed_hits_first":timed_contacts,"state":work_hash.finish().hex_encode(),"images":images,"tag":tag}
	print("M5_CASE ",JSON.stringify(result))
	destroy(group)

func lifecycle(count: int) -> void:
	await get_tree().process_frame
	var start := Time.get_ticks_usec()
	var group := start_group(count,"cape",3)
	var initial := Time.get_ticks_usec()-start
	var cache := []
	var first: ClothMesh3D=group[0].cloth
	for variant in 2:
		first.reset_to_pose()
		group[0].target.mesh=pattern(300,variant).mesh
		first.bake_data=null
		check(first.bake()==OK,"bake")
		cache.append(first.bake_data)
	var swaps := []
	var reuse := []
	for i in 12:
		var variant := i%2
		var cached := i>=6
		var item := pattern(300,variant)
		start=Time.get_ticks_usec()
		for actor in group:
			var c: ClothMesh3D=actor.cloth
			c.reset_to_pose()
			actor.target.mesh=item.mesh
			actor.target.skin=item.skin
			c.bake_data=cache[variant] if cached else null
			check(c.advance(0)==OK and c.is_cache_hit()==cached,"swap generation")
		var cpu := Time.get_ticks_usec()-start
		await RenderingServer.frame_post_draw
		var end := Time.get_ticks_usec()
		swaps.append([cpu,end-start,memory_sample()[0]])
		# Inspect cache flags only after the timed swap and draw.
		var shared := 0
		for actor in group:
			var stats: Dictionary = actor.cloth.get_simulation_stats()
			if stats.shared_source_hit and stats.shared_proxy_hit:
				shared += 1
		check(shared >= count - 1, "sibling swap reuse")
		reuse.append(shared)
		await get_tree().process_frame
	print("M5_SWAP ",JSON.stringify({"count":count,"initial_us":initial,"swaps":swaps,"reuse":reuse}))
	destroy(group)

func policy_checks() -> void:
	var sample := ClothMesh3D.new()
	check(sample.auto_split_threshold==4096,"ordinary cloth default split")
	check(sample.solve_mode==ClothMesh3D.SOLVE_AUTO and ClothMesh3D.SOLVE_SERIAL==0 and ClothMesh3D.SOLVE_PARALLEL==1 and ClothMesh3D.SOLVE_BATCH==2,"mode ids")
	for value in [0,1,2,3]:
		sample.solve_mode=value
		var packed := PackedScene.new()
		check(packed.pack(sample)==OK,"pack policy")
		var loaded := packed.instantiate() as ClothMesh3D
		check(loaded.solve_mode==value,"stored policy")
		loaded.free()
	sample.free()
	await get_tree().process_frame
	var group := start_group(3,"cape",3)
	var first: ClothMesh3D=group[0].cloth
	var before := first.get_simulation_stats()
	check(first.advance(DT)==ERR_UNAVAILABLE and first.get_simulation_stats()==before,"no direct step on process clock")
	first.update_clock = ClothMesh3D.CLOCK_MANUAL
	check(first.advance(DT)==OK and first.get_simulation_stats().queued==0 and first.get_last_steps()==1,"synchronous direct read with peers")
	first.update_clock = ClothMesh3D.CLOCK_PROCESS
	check(first.advance(0)==OK,"rejoin automatic group")
	await RenderingServer.frame_post_draw
	check(group[0].cloth.get_simulation_stats().batch_width==3,"automatic crowd")
	await get_tree().process_frame
	group[2].rig.free()
	group[1].rig.free()
	await RenderingServer.frame_post_draw
	check(group[0].cloth.get_simulation_stats().resolved_mode==0,"return to one")
	group[0].rig.free()
	await get_tree().process_frame
	group=start_group(2,"cape",3)
	group[1].cloth.solve_mode=ClothMesh3D.SOLVE_SERIAL
	await RenderingServer.frame_post_draw
	check(group[0].cloth.get_simulation_stats().resolved_mode==0,"ignore serial peer")
	destroy(group)
	await get_tree().process_frame
	group=[garment(100,3),garment(100,3)]
	for actor in group:
		actor.cloth.update_clock = ClothMesh3D.CLOCK_PROCESS
		check(actor.cloth.advance(0)==OK,"small peer")
	await RenderingServer.frame_post_draw
	for actor in group:
		check(actor.cloth.get_simulation_stats().resolved_mode==0,"avoid tiny batches")
	destroy(group)
	var custom := garment(300,3)
	var piece: ClothMesh3D=custom.cloth
	piece.auto_split_threshold=300
	check(piece.advance(DT)==OK and piece.get_simulation_stats().parallel_ranges>0,"custom split")
	custom.rig.free()
