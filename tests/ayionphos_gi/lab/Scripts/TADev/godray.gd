@tool
extends Node3D

const CLOUD = preload("res://Arts/VFX/Godray/Textures/cloud_tile_mask.png")

## UE local +X maps to local -Y. Distances are in metres.
@export_range(0.01, 100, 0.01, "or_greater") var beam_length := 5.0:
	set(value):
		beam_length = value
		if is_node_ready(): _refresh()
@export_range(0.01, 50, 0.01, "or_greater") var diameter := 1.0:
	set(value):
		diameter = value
		if is_node_ready(): _refresh()
@export var tint := Color.WHITE:
	set(value):
		tint = value
		if is_node_ready(): _refresh()
@export_range(0, 20, 0.01, "or_greater") var intensity := 1.0:
	set(value):
		intensity = value
		if is_node_ready(): _refresh()
@export_range(-0.5, 1) var contrast := 0.0:
	set(value):
		contrast = value
		if is_node_ready(): _refresh()
@export var use_convergence := false:
	set(value):
		use_convergence = value
		if is_node_ready(): _refresh()
@export_range(0, 1) var convergence_rate := 0.0:
	set(value):
		convergence_rate = value
		if is_node_ready(): _refresh()
@export_group("Volumetric Settings")
@export_range(0.01, 12) var cylindrical_exponent := 4.0:
	set(value):
		cylindrical_exponent = value
		if is_node_ready(): _refresh()
@export_range(0.001, 4) var fresnel_exponent := 0.175:
	set(value):
		fresnel_exponent = value
		if is_node_ready(): _refresh()
@export_range(0.001, 20) var softness := 3.0:
	set(value):
		softness = value
		if is_node_ready(): _refresh()
@export_range(0, 50) var camera_distance := 7.0:
	set(value):
		camera_distance = value
		if is_node_ready(): _refresh()
@export_range(0.001, 50) var camera_transition := 6.5:
	set(value):
		camera_transition = value
		if is_node_ready(): _refresh()
@export_range(0.001, 0.999) var midpoint := 0.5:
	set(value):
		midpoint = value
		if is_node_ready(): _refresh()
@export_range(0.01, 10) var falloff := 1.15:
	set(value):
		falloff = value
		if is_node_ready(): _refresh()
@export_range(0, 1) var falloff_strength := 1.0:
	set(value):
		falloff_strength = value
		if is_node_ready(): _refresh()
@export_range(0, 1) var streaks := 0.4:
	set(value):
		streaks = value
		if is_node_ready(): _refresh()
@export_range(0.01, 20) var frequency := 4.0:
	set(value):
		frequency = value
		if is_node_ready(): _refresh()
@export_range(0.01, 50) var shaft_length := 8.0:
	set(value):
		shaft_length = value
		if is_node_ready(): _refresh()
@export var shaft_texture: Texture2D = CLOUD:
	set(value):
		shaft_texture = value
		if is_node_ready(): _refresh()
@export_group("Running Smoke")
@export var smoke_texture: Texture2D = CLOUD:
	set(value):
		smoke_texture = value
		if is_node_ready(): _refresh()
@export_range(0, 4) var smoke := 1.0:
	set(value):
		smoke = value
		if is_node_ready(): _refresh()
@export_range(0.001, 5) var smoke_scale := 0.15:
	set(value):
		smoke_scale = value
		if is_node_ready(): _refresh()
@export var drift := Vector2(0.002, 0.07):
	set(value):
		drift = value
		if is_node_ready(): _refresh()
@export_group("Dust Particles")
@export var enable_dust := true:
	set(value):
		enable_dust = value
		if is_node_ready(): _refresh()
@export var dust_color := Color.WHITE:
	set(value):
		dust_color = value
		if is_node_ready(): _refresh()
@export_range(0, 10) var amount_multiplier := 0.3:
	set(value):
		amount_multiplier = value
		if is_node_ready(): _refresh()
@export_range(0.0001, 0.05, 0.0001) var dust_size := 0.002:
	set(value):
		dust_size = value
		if is_node_ready(): _refresh()
@export_range(0, 1) var velocity_multiplier := 0.05:
	set(value):
		velocity_multiplier = value
		if is_node_ready(): _refresh()
@export_range(0, 3) var spawn_radius_multiplier := 1.0:
	set(value):
		spawn_radius_multiplier = value
		if is_node_ready(): _refresh()
@export_range(0, 3) var spawn_length_multiplier := 1.0:
	set(value):
		spawn_length_multiplier = value
		if is_node_ready(): _refresh()
@export var spawn_offset := 0.0:
	set(value):
		spawn_offset = value
		if is_node_ready(): _refresh()
@export var near_fade := Vector2(1.5, 1.0):
	set(value):
		near_fade = value
		if is_node_ready(): _refresh()
@export var far_fade := Vector2(20, 12):
	set(value):
		far_fade = value
		if is_node_ready(): _refresh()
@export_group("Spotlight")
@export var spotlight := false:
	set(value):
		spotlight = value
		if is_node_ready(): _refresh()
@export_range(0, 100000, 1, "or_greater") var lumens := 200.0:
	set(value):
		lumens = value
		if is_node_ready(): _refresh()
@export var attenuation_offset := 0.0:
	set(value):
		attenuation_offset = value
		if is_node_ready(): _refresh()
@export var outer_angle_offset := 0.0:
	set(value):
		outer_angle_offset = value
		if is_node_ready(): _refresh()
 
var light: SpotLight3D

func _ready() -> void:
	_refresh()


func _refresh() -> void:
	var beam: MeshInstance3D = $Beam
	beam.scale = Vector3(diameter, beam_length, diameter)
	var mat: ShaderMaterial = beam.material_override
	for key in [&"tint", &"intensity", &"contrast", &"cylindrical_exponent",
			&"fresnel_exponent", &"softness", &"camera_distance", &"camera_transition",
			&"midpoint", &"falloff", &"falloff_strength", &"streaks", &"frequency",
			&"shaft_length", &"smoke", &"smoke_texture", &"shaft_texture"]:
		mat.set_shader_parameter(key, get(key))
	mat.set_shader_parameter("convergence", convergence_rate if use_convergence else 0.0)
	var dimensions := Vector2(diameter, beam_length)
	mat.set_shader_parameter("tiling", dimensions * smoke_scale)
	mat.set_shader_parameter("speed", Vector2(drift.x, -drift.y) / dimensions)
	_refresh_dust()
	_refresh_light()


func _refresh_dust() -> void:
	var dust: GPUParticles3D = $Dust
	var radius := diameter * 0.4 * spawn_radius_multiplier
	var height := beam_length * spawn_length_multiplier
	var center := beam_length * 0.5 + spawn_offset
	var extents := Vector3(radius, height * 0.5, radius) + Vector3.ONE * velocity_multiplier * 3.0
	dust.visibility_aabb = AABB(Vector3.DOWN * center - extents, extents * 2.0)
	var process_mat: ShaderMaterial = dust.process_material
	process_mat.set_shader_parameter("radius", radius)
	process_mat.set_shader_parameter("height", height)
	process_mat.set_shader_parameter("center", center)
	process_mat.set_shader_parameter("size", dust_size)
	process_mat.set_shader_parameter("velocity", velocity_multiplier)
	process_mat.set_shader_parameter("tint", dust_color)
	var draw_mat: ShaderMaterial = dust.material_override
	draw_mat.set_shader_parameter("near_fade", near_fade.maxf(0.001))
	draw_mat.set_shader_parameter("far_fade", far_fade.maxf(0.001))
	var count := maxi(1, roundi(6.0 * diameter * beam_length * amount_multiplier))
	if dust.amount != count:
		dust.amount = count
	dust.visible = enable_dust and amount_multiplier > 0.0
	dust.emitting = dust.visible


func _refresh_light() -> void:
	if not spotlight:
		if is_instance_valid(light):
			light.queue_free()
			light = null
		return
	if not is_instance_valid(light):
		light = SpotLight3D.new()
		light.rotation.x = -PI / 2
		add_child(light)
	light.light_color = tint
	light.light_intensity_lumens = lumens
	light.spot_range = maxf(0.01, beam_length + attenuation_offset)
	light.spot_angle = clampf(rad_to_deg(atan(diameter * 0.5 / beam_length)) + outer_angle_offset, 0.1, 89.9)
