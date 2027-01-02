extends "res://network.gd"

const Chains = preload("res://chains.gd")
const CHANNELS := [
	"rest_tip", "blend_tip", "animated_tip", "spring_root", "spring_tip",
	"free_tip", "contact_tip", "anchor_rest", "anchor_moving",
	"open_left", "open_right", "loop_left", "loop_right",
	"cape_left", "cape_center", "cape_right",
]

var links: Array[Chains.Rig] = []
var platforms: Array[Node3D] = []


func make_chain(mode: int = Chains.CLOTH) -> Chains.Rig:
	var link := Chains.Rig.new()
	link.setup(self, mode, Chains.MANUAL)
	links.append(link)
	return link


func _ready() -> void:
	checking = true
	setup_network()
	wind.strength = 4.0
	cloth.wind_path = cloth.get_path_to(wind)
	for ratio in [0.0, 0.5, 1.0]:
		make_chain().driver.animation_pose_ratio = ratio
	make_chain(Chains.SPRING)

	var ball := ClothCollider3D.new()
	ball.position = Vector3(0.065, -0.58, 0.025)
	ball.radius = 0.08
	add_child(ball)
	for i in 2:
		var link := make_chain()
		link.driver.friction = 0.25
		link.driver.angle_limit = 35
		if i == 1:
			link.driver.collider_paths = [link.driver.get_path_to(ball)]

	for i in 2:
		var platform := Node3D.new()
		add_child(platform)
		platforms.append(platform)
		var link := make_chain()
		link.driver.anchor_path = link.driver.get_path_to(platform)
		var floor_shape := ClothCollider3D.new()
		floor_shape.shape = 2
		# Start tangent. A compressed vertical chain can buckle in either direction.
		floor_shape.position.y = -0.6 - link.driver.particle_radius
		platform.add_child(floor_shape)
		link.driver.collider_paths = [link.driver.get_path_to(floor_shape)]

	print("CHANNELS ", JSON.stringify(CHANNELS))
	await get_tree().process_frame
	for fps in [30, 60, 90, 120]:
		await sample_rate(fps)
		if not failures.is_empty():
			break
	print("NUMERICS ", JSON.stringify(failures))
	get_tree().quit(int(not failures.is_empty()))


func sample_rate(fps: int) -> void:
	var dt := 1.0 / fps
	var contact_gap := 0.0
	var pose_gap := 0.0
	var anchor_drift := 0.0
	var pin_drift := 0.0
	for frame in 2 * fps:
		var t := frame * dt
		var motion := Vector3(0.11 * sin(4.7 * t), 0.025 * sin(3.2 * t), 0.055 * sin(6.1 * t))
		var turn := Basis(Vector3.UP, 0.41 * sin(3.7 * t))
		platforms[1].position = motion
		for i in links.size():
			var link := links[i]
			var sk := link.skeleton
			sk.transform = Transform3D(turn * Basis(Vector3.BACK, 0.24 * sin(4.1 * t)), motion)
			if i >= 6:
				sk.transform = platforms[i - 6].transform
			sk.reset_bone_poses()
			if i < 3:
				sk.set_bone_pose_rotation(1, Quaternion(Vector3.BACK, 0.32 * sin(5.3 * t)))
			if frame == 0 or frame == fps:
				link.driver.reset_to_pose()
			sk.advance(dt)
		for node in [cape, open.rig, loop.rig]:
			node.transform = Transform3D(turn, motion)
		if frame == 0:
			open.driver.reset_to_pose()
			loop.driver.reset_to_pose()
			cloth.reset_to_pose()
		open.step(dt)
		loop.step(dt)
		require(cloth.advance(dt) == OK, "manual mesh step")
		await get_tree().process_frame
		var p := cloth.get_positions()
		if p.size() != 36 or open.points.size() != 36 or loop.points.size() != 36:
			require(false, "network capture incomplete")
			return
		var steps := (frame + 1) * 90 / fps - frame * 90 / fps
		for link in links:
			require(link.driver.get_last_steps() == steps, "bone clock")
		for driver in [open.driver, loop.driver, cloth]:
			require(driver.get_last_steps() == steps, "network clock")
		var a := platforms[0].to_local(links[6].positions[3])
		var b := platforms[1].to_local(links[7].positions[3])
		var samples: Array[Vector3] = [
			links[0].positions[3], links[1].positions[3], links[2].positions[3],
			links[3].positions[0], links[3].positions[3], links[4].positions[3], links[5].positions[3],
			a, b, open.points[5], open.points[35], loop.points[5], loop.points[35], p[30], p[20], p[35],
		]
		contact_gap = maxf(contact_gap, samples[5].distance_to(samples[6]))
		pose_gap = maxf(pose_gap, samples[0].distance_to(samples[2]))
		anchor_drift = maxf(anchor_drift, a.distance_to(b))
		for i in 6:
			pin_drift = maxf(pin_drift, p[i].distance_to(Vector3((i - 2.5) * 0.12, 0, 0)))
		# Store integer micrometres, keeping the trace independent of float formatting.
		var row := [fps, frame, steps]
		for point in samples:
			if not point.is_finite():
				require(false, "non-finite position")
				return
			for axis in 3:
				row.append(roundi(point[axis] * 1e6))
		print("SAMPLE ", JSON.stringify(row))
	print("BOUNDS ", JSON.stringify([fps, contact_gap, pose_gap, anchor_drift, pin_drift]))
	require(contact_gap > 0.001 and pose_gap > 0.001, "inactive contact or animation")
	require(anchor_drift < 0.0002 and pin_drift < 0.0002, "anchor or pinned vertex drift")
