extends Node3D

const DT := 1.0 / 90.0
const NX := 5
const ROWS := 6
const COUNT := ROWS * NX
const FRAMES := 64
var failures := []
var actors := []
var elapsed := 0.0
var demo_tick := 0
var reference := {}
var playing := true

func check(ok: bool, label: String) -> void:
	if not ok and not failures.has(label):
		failures.append(label)
		print("FAILED ", label)

# A pinned lining and an animated outer panel. In the fold case they
# also share a continuous strip across the shoulder.
func panel(rig: Skeleton3D, layers: Array, mode: int) -> ClothMesh3D:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var points := PackedVector3Array()
	var colors := PackedColorArray()
	var ids := PackedInt32Array()
	var weights := PackedFloat32Array()
	var triangles := PackedInt32Array()
	var pins := PackedInt32Array()
	for layer in layers:
		for y in ROWS:
			for x in NX:
				var i := points.size()
				var u := x / float(NX - 1) - 0.5
				var t := y / float(ROWS - 1)
				if layer == 0:
					points.append(Vector3(0.42*u, 0.15 - t*0.36, 0))
				else:
					points.append(Vector3(u*(0.23+0.12*t), 0.20-t*0.37, 0.032))
				if layer == 0 or y == 0:
					pins.append(i)
				colors.append(Color("fac577") if y == ROWS-1 else (Color("22749b") if layer == 0 else Color("f06456").lerp(Color("ad3966"), t)))
				ids.append_array([layer,0,0,0])
				weights.append_array([1,0,0,0])
				if x+1 < NX and y+1 < ROWS:
					triangles.append_array([i,i+1,i+NX,i+1,i+NX+1,i+NX])
	if layers.size() == 2:
		for i in NX-1:
			triangles.append_array([i,i+COUNT,i+1,i+1,i+COUNT,i+COUNT+1])
	a[Mesh.ARRAY_INDEX] = triangles
	a[Mesh.ARRAY_VERTEX] = points
	a[Mesh.ARRAY_BONES] = ids
	a[Mesh.ARRAY_WEIGHTS] = weights
	a[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	var mat := StandardMaterial3D.new()
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.vertex_color_use_as_albedo = true
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.surface_set_material(0, mat)
	var target := MeshInstance3D.new()
	target.name = "Outer" if layers.has(1) else "Lining"
	target.skeleton = ".."
	target.mesh = mesh
	var skin := Skin.new()
	for i in 2:
		skin.add_bind(i, Transform3D.IDENTITY)
	target.skin = skin
	rig.add_child(target)
	var cloth := ClothMesh3D.new()
	cloth.name = "Cloth"
	cloth.fixed_indices = pins
	cloth.update_clock = ClothMesh3D.CLOCK_MANUAL
	cloth.solve_mode = mode
	cloth.prediction = false
	cloth.profile = ClothProfile.new()
	cloth.profile.gravity = 0
	cloth.profile.local_inertia = 0
	cloth.profile.world_inertia = 0
	cloth.profile.angle_recovery_stiffness = 0
	cloth.profile.bending = 0
	cloth.profile.damping = 0.8
	target.add_child(cloth)
	check(cloth.advance(0) == OK, "attach " + cloth.get_diagnostic())
	return cloth

func fixture(kind: String, mode: int, enabled := true) -> Dictionary:
	var rig := Skeleton3D.new()
	add_child(rig)
	rig.add_bone("Base")
	rig.add_bone("Fold")
	var single := kind == "fold"
	var cloth := panel(rig, [0,1] if single else [1], mode)
	var lining: ClothMesh3D
	if single:
		cloth.self_collision = enabled
	else:
		lining = panel(rig, [0], mode)
		cloth.collision_partner = cloth.get_path_to(lining)
		cloth.sync_mode = 2 if enabled else 0
	return {"rig":rig, "cloth":cloth, "lining":lining, "kind":kind}

func drive(actor: Dictionary, tick: int) -> void:
	var rig: Skeleton3D = actor.rig
	var cloth: ClothMesh3D = actor.cloth
	if actor.kind == "remove":
		if tick == 13:
			actor.lining.frozen = true
		if tick == 15:
			actor.lining.frozen = false
		if tick == 21:
			actor.lining.get_parent().free()
			actor.lining = null
		if tick == 22:
			actor.lining = panel(rig, [0], cloth.solve_mode)
			check(cloth.get_node_or_null(cloth.collision_partner) == actor.lining, "rebind")
	if actor.kind=="remove" and tick==13:
		actor.frozen_steps = actor.lining.get_simulation_stats().steps
	var phase := maxf(0, tick-12) * TAU / 25.0
	var stroke := 0.026 if tick<37 else 0.034
	rig.set_bone_pose_position(1, Vector3(0,0,-stroke*(1-cos(phase))))
	check(cloth.advance(DT) == OK, "step " + cloth.get_diagnostic())
	if actor.lining != null and actor.lining.is_group_leader():
		check(actor.lining.advance(DT) == OK, "independent lining")

func capture(actor: Dictionary, tick: int) -> Dictionary:
	var cloth: ClothMesh3D = actor.cloth
	var stats := cloth.get_simulation_stats()
	var positions := cloth.get_positions()
	var velocities := cloth.get_particle_velocities()
	var error := 0.0
	for i in range(positions.size()-COUNT+NX, positions.size()):
		var p := positions[i]
		check(p.is_finite() and absf(p.x) <= 0.21 and p.y >= -0.21 and p.y <= 0.15, "inside lining")
		error = maxf(error, 0.01 - p.z)
	if actor.lining != null:
		positions.append_array(actor.lining.get_positions())
		velocities.append_array(actor.lining.get_particle_velocities())
	for v in velocities:
		check(v.is_finite(), "finite velocity")
	check(stats.accepted == stats.solved and stats.queued == 0, "sequence")
	return {"frame":tick, "positions":Marshalls.raw_to_base64(positions.to_byte_array()), "velocities":Marshalls.raw_to_base64(velocities.to_byte_array()), "gap_mm":error*1000, "stats":stats}

func replay(kind: String, mode: int) -> void:
	var actor := fixture(kind, maxi(0,mode) % 3, mode >= 0)
	actor.cloth.measure_residual = true
	if mode == 3:
		actor.cloth.candidate_capacity = 3
	var peak := 0.0
	var contacts := 0
	for tick in FRAMES:
		drive(actor, tick)
		ClothMesh3D.flush_pending_mesh_cloths()
		var data := capture(actor,tick)
		if mode >= 0 and data.stats.candidates > 0:
			check(data.stats.residual_measured, "residual capture")
		if kind=="remove":
			if tick in [13,14,15]:
				check(actor.lining.get_simulation_stats().steps==actor.frozen_steps, "partner held or rebased")
			if tick==21:
				check(data.stats.candidates==0, "partner detached")
			if tick==22 and mode>=0:
				check(data.stats.candidates>0, "partner restored during contact")
		data.kind = kind
		data.mode = mode
		peak = maxf(peak,data.gap_mm)
		contacts += data.stats.point_face
		print("M4_TRACE ",JSON.stringify(data))
	print("case ",kind," ",mode," peak ",peak," contacts ",contacts)
	actor.rig.free()

func _ready() -> void:
	var camera := Camera3D.new()
	camera.position = Vector3(0,0,1.05)
	camera.fov = 48
	add_child(camera)
	if "--verify" in OS.get_cmdline_user_args():
		for kind in ["fold","skirt","remove"]:
			for mode in [-1,0,1,2,3]:
				replay(kind,mode)
		review_checks()
		await queue_checks()
		large_panel()
		for count in [1, 3]:
			for mode in [0,2]:
				await benchmark(count,mode)
		print("M4_RESULT ", JSON.stringify(failures))
		get_tree().quit(int(not failures.is_empty()))
		return
	label_at("Cloth contact   /   04", 640, 38, 26, Color("eaf5fc"))
	label_at("Space   pause or resume        •        R   reset", 640, 650, 16, Color("90a7c0"))
	for i in 3:
		var actor := fixture("fold" if i == 1 else "skirt", 2, i > 0)
		actor.rig.position.x = (i-1)*0.49
		actors.append(actor)
		var x := 640+397*(i-1)
		label_at(["Collision off","Self collision","Two layers"][i],x,132,22,Color("eaf5fc"))
		actor.caption = label_at("",x,565,18,Color("ffd590"))
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--preview="):
			while demo_tick < 23:
				await get_tree().process_frame
			await RenderingServer.frame_post_draw
			get_viewport().get_texture().get_image().save_png(arg.trim_prefix("--preview="))
			get_tree().quit()

func label_at(value: String, x: int, y: int, size_px: int, color: Color) -> Label:
	var label := Label.new()
	label.text = value
	label.position = Vector2(x-198,y)
	label.size.x = 396
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size",size_px)
	label.add_theme_color_override("font_color",color)
	add_child(label)
	return label

func _unhandled_key_input(event: InputEvent) -> void:
	if actors.is_empty() or not event.is_pressed() or event.is_echo():
		return
	if event.keycode == KEY_SPACE:
		playing = not playing
	if event.keycode == KEY_R:
		demo_tick = 0
		reset_demo()

func reset_demo() -> void:
	for actor in actors:
		actor.rig.set_bone_pose_position(1, Vector3.ZERO)
		actor.cloth.reset_to_pose()
		if actor.lining:
			actor.lining.reset_to_pose()
		actor.cloth.advance(0)
		if actor.lining:
			actor.lining.advance(0)

func _process(delta: float) -> void:
	if actors.is_empty() or not playing:
		return
	elapsed += delta
	while elapsed >= 1.0/24:
		elapsed -= 1.0/24
		if demo_tick == FRAMES:
			demo_tick = 0
			reset_demo()
		for actor in actors:
			drive(actor,demo_tick)
		demo_tick += 1
	# The overlay must read this frame's submitted positions.
	ClothMesh3D.flush_pending_mesh_cloths()
	for actor in actors:
		var points: PackedVector3Array = actor.cloth.get_positions()
		var gap := INF
		for i in range(points.size()-COUNT+NX,points.size()):
			gap = minf(gap,points[i].z)
		actor.caption.text = "Min. gap   %+.2f mm" % (1000*gap)
		actor.caption.modulate = Color("ff7878") if gap<0 else Color.WHITE

func large_panel() -> void:
	# Large panels without contacts should take the serial fast path.
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	for y in 18:
		for x in 20:
			var i := vertices.size()
			vertices.append(Vector3(x,-y,sin(0.3*x))*0.03)
			if x<19 and y<17:
				indices.append_array([i,i+1,i+20,i+1,i+21,i+20])
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_INDEX] = indices
	var source := ArrayMesh.new()
	source.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var pieces := []
	for mode in [0,1]:
		var target := MeshInstance3D.new()
		target.mesh = source
		add_child(target)
		var piece := ClothMesh3D.new()
		piece.update_clock = ClothMesh3D.CLOCK_MANUAL
		piece.solve_mode = mode
		target.add_child(piece)
		pieces.append(piece)
	for i in 24:
		for piece in pieces:
			check(piece.advance(DT)==OK and piece.get_particle_count()==360,"large panel")
		check(pieces[0].get_positions()==pieces[1].get_positions() and pieces[0].get_particle_velocities()==pieces[1].get_particle_velocities(),"large panel order")
	for piece in pieces:
		piece.get_parent().free()

func review_checks() -> void:
	# Residual measurement must not perform a fifth correction.
	var measured := fixture("fold", 0)
	var normal := fixture("fold", 0)
	measured.cloth.measure_residual = true
	var nonzero := false
	for i in 25:
		drive(measured, i)
		drive(normal, i)
		var report: Dictionary = measured.cloth.get_simulation_stats()
		var basic: Dictionary = normal.cloth.get_simulation_stats()
		check(report.residual_measured and not basic.residual_measured, "diagnostics opt-in")
		nonzero = nonzero or report.residual_m > 0.0001
		check(basic.residual_m == 0 and report.narrow_visits == basic.narrow_visits, "measurement excluded from solve visits")
		check(measured.cloth.get_positions() == normal.cloth.get_positions() and measured.cloth.get_particle_velocities() == normal.cloth.get_particle_velocities(), "residual observer")
	check(nonzero, "contact measurement positive control")
	measured.rig.free()
	normal.rig.free()
	# A visibility transition on the second target drains the previous input.
	# The first target must still publish its old pose during that drain.
	var queued := fixture("skirt", 2)
	var reference_actor := fixture("skirt", 0)
	drive(queued, 16)
	drive(reference_actor, 16)
	queued.lining.cull_distance = 0.2
	drive(queued, 18)
	check(queued.cloth.get_positions() == reference_actor.cloth.get_positions(), "visibility barrier preserves previous pose")
	check(queued.cloth.get_simulation_stats().queued == 1, "visibility barrier queue depth")
	ClothMesh3D.flush_pending_mesh_cloths()
	queued.rig.free()
	reference_actor.rig.free()
	for action in ["free", "disable", "reset", "replace"]:
		var actor := fixture("skirt", 2)
		var c: ClothMesh3D = actor.cloth
		var stats := c.get_simulation_stats()
		var submitted := c.get_submission_count()
		drive(actor, 13)
		drive(actor, 14)
		match action:
			"free": actor.lining.get_parent().free()
			"disable": actor.lining.enabled = false
			"reset": actor.lining.reset_to_pose()
			"replace": actor.lining.get_parent().mesh = BoxMesh.new()
		ClothMesh3D.flush_pending_mesh_cloths()
		var result := c.get_simulation_stats()
		check(result.solved == result.accepted and result.steps == stats.steps + 2 and result.queued == 0, "surviving partner steps " + action)
		check(c.get_submission_count() == submitted+1, "surviving partner upload " + action)
		actor.rig.free()
	for mode in [0,1,2]:
		var actor := fixture("skirt",mode)
		for i in 18:
			drive(actor,i)
			ClothMesh3D.flush_pending_mesh_cloths()
		var prior: int = actor.lining.get_simulation_stats().steps
		for tick in [18,19,20,21]:
			actor.lining.frozen = tick < 21
			drive(actor,tick)
			ClothMesh3D.flush_pending_mesh_cloths()
			check(actor.lining.get_simulation_stats().steps == prior, "static partner was integrated")
			check(capture(actor,tick).gap_mm < 1.0, "static contact tick %d" % tick)
		actor.rig.free()

func queue_checks() -> void:
	var batch := fixture("fold",2)
	var inline := fixture("fold",0)
	var c: ClothMesh3D = batch.cloth
	var before := c.get_simulation_stats()
	var uploads := c.get_submission_count()
	for i in 2:
		drive(batch,16+i)
		drive(inline,16+i)
	check(c.get_simulation_stats().queued == 2 and c.get_submission_count()==uploads, "defer")
	ClothMesh3D.flush_pending_mesh_cloths()
	ClothMesh3D.flush_pending_mesh_cloths()
	var after := c.get_simulation_stats()
	check(after.solved == before.solved+2 and after.steps == before.steps+2 and c.get_submission_count()==uploads+1, "two samples, one upload")
	for i in 13:
		drive(batch,18+i)
		drive(inline,18+i)
		check(c.get_simulation_stats().queued <= 4, "bounded queue")
	ClothMesh3D.flush_pending_mesh_cloths()
	check(c.get_simulation_stats().steps == before.steps+15, "no draw history")
	check(c.get_positions()==inline.cloth.get_positions() and c.get_particle_velocities()==inline.cloth.get_particle_velocities(), "ordered batch inputs")
	var target: MeshInstance3D = c.get_parent()
	var replacement := BoxMesh.new()
	after = c.get_simulation_stats()
	drive(batch,31)
	target.mesh = replacement
	ClothMesh3D.flush_pending_mesh_cloths()
	check(target.mesh == replacement and c.get_simulation_stats().solved == after.solved and c.get_simulation_stats().queued == 0, "reject replaced target")
	batch.rig.free()
	var other := fixture("skirt",2)
	var outer: ClothMesh3D = other.cloth
	outer.collision_partner = outer.get_path_to(inline.cloth)
	check(outer.advance(DT) == ERR_INVALID_PARAMETER and "skeleton" in outer.get_diagnostic(), "different skeletons")
	outer.collision_partner = outer.get_path_to(other.lining)
	other.lining.frequency = 60
	check(outer.advance(DT) == ERR_INVALID_PARAMETER, "incompatible clock")
	other.lining.max_steps = 1
	outer.use_project_clock = true
	other.lining.use_project_clock = true
	check(outer.advance(DT) == OK, "shared project clock overrides different local values")
	ClothMesh3D.flush_pending_mesh_cloths()
	other.lining.time_scale = 0.5
	check(outer.advance(DT) == ERR_INVALID_PARAMETER, "project clock retains local time scale")
	other.lining.time_scale = 1
	outer.use_project_clock = false
	other.lining.use_project_clock = false
	other.lining.max_steps = outer.max_steps
	other.lining.frequency = 90
	outer.sync_mode = 1
	drive(other,12)
	await RenderingServer.frame_post_draw
	check(outer.get_simulation_stats().queued == 0 and outer.get_last_steps() == 1, "pre-draw hook")
	var solved: int = outer.get_simulation_stats().solved
	await RenderingServer.frame_post_draw
	check(outer.get_simulation_stats().solved == solved, "redraw without update")
	drive(other,13)
	other.rig.free()
	ClothMesh3D.flush_pending_mesh_cloths()
	inline.rig.free()
	for mode in [0,2]:
		var actor := fixture("fold",mode)
		var mesh: ClothMesh3D = actor.cloth
		mesh.camera_culling = 1
		drive(actor,12)
		actor.rig.position.x = 10
		drive(actor,13)
		ClothMesh3D.flush_pending_mesh_cloths()
		check(mesh.get_visibility_state()==1 and mesh.get_simulation_stats().queued==0,"cull before draw")
		actor.rig.position.x = 0
		drive(actor,14)
		ClothMesh3D.flush_pending_mesh_cloths()
		check(mesh.get_visibility_state()==0 and mesh.get_last_steps()==1, "cull recovery")
		actor.rig.free()

func benchmark(count: int, mode: int) -> void:
	var group := []
	for i in count:
		var actor := fixture("fold", mode)
		actor.rig.position.x = (i-(count-1)*0.5)*0.48
		group.append(actor)
	var samples := []
	var images := []
	var path := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--captures="):
			path = arg.trim_prefix("--captures=")
	for i in 40:
		await get_tree().process_frame
		var start := Time.get_ticks_usec()
		for j in count:
			drive(group[j],i+2*j)
		var queued := Time.get_ticks_usec()
		# Leave the compared images to the real pre-draw signal.
		var capture_frame := i in [14,24,34]
		if not capture_frame:
			ClothMesh3D.flush_pending_mesh_cloths()
		var completed := Time.get_ticks_usec()
		await RenderingServer.frame_post_draw
		var end := Time.get_ticks_usec()
		# Compare all roles outside the measured interval, including velocities
		# and contacts on non-leading jobs. Their input phases differ.
		for j in count:
			var state := capture(group[j], i)
			var key := Vector3i(count, i, j)
			var track := [state.positions, state.velocities, state.stats.candidates, state.stats.residual_m, state.stats.peak_m]
			if mode == 0:
				reference[key] = track
			else:
				check(reference[key] == track,"concurrent actor replay")
		var stats: Dictionary = group[0].cloth.get_simulation_stats()
		check(not stats.residual_measured, "diagnostics disabled in benchmark")
		check(stats.batch_width == (count if mode==2 else 1) and stats.queued==0,"batch width")
		if capture_frame:
			var image := get_viewport().get_texture().get_image()
			check(not image.is_empty() and image.get_pixel(640,360).r > 0.1, "visible in current frame")
			if path:
				var file := "%d_%d_%d.png" % [count,mode,i]
				check(image.save_png(path.path_join(file)) == OK, "save image")
				images.append(file)
		elif i>=6:
			samples.append([completed-start,completed-queued,end-start])
	print("M4_BENCH ",JSON.stringify({"actors":count,"mode":mode,"usec":samples,"images":images}))
	for actor in group:
		actor.rig.free()
