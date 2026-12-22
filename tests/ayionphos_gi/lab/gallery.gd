extends Node3D

var env: Environment
var cam: Camera3D
var sun: DirectionalLight3D
var gi_volume: AyionphosGIVolume
var floating_orb: MeshInstance3D

var baked_data_loaded = false
var use_baked_mode = true
var gi_enabled = true

func _ready():
	_build_environment()
	_build_gallery_scene()
	_setup_gi_volume()
	_setup_camera()
	floating_orb.visible = false
	cam.position = Vector3(4.30, 1.55, 0.58)
	cam.look_at(Vector3(3.50, 1.55, -0.55))


func _build_environment() -> void:
	var we = WorldEnvironment.new()
	env = Environment.new()
	env.background_intensity = 1.0

	# Sky visible through tall windows and traced by AyionphosGI,
	# but ZERO default global ambient or reflection fallback so GI OFF is pitch-black outside direct light!
	env.background_mode = Environment.BG_SKY
	var sky = Sky.new()
	var sky_mat = ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.26, 0.50, 0.88)
	sky_mat.sky_horizon_color = Color(0.74, 0.82, 0.94)
	sky_mat.ground_bottom_color = Color(0.16, 0.14, 0.12)
	sky_mat.ground_horizon_color = Color(0.55, 0.52, 0.48)
	sky_mat.sun_angle_max = 18.0
	sky_mat.sun_curve = 0.08
	sky.sky_material = sky_mat
	env.sky = sky

	env.ambient_light_source = Environment.AMBIENT_SOURCE_DISABLED
	env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED

	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.05
	env.glow_enabled = true
	env.glow_intensity = 0.08
	env.glow_bloom = 0.02
	env.glow_hdr_threshold = 3.5

	env.ayionphos_gi_enabled = gi_enabled
	env.ayionphos_gi_mode = Environment.AYIONPHOS_GI_MODE_SEMI_BAKED
	env.ayionphos_gi_energy = 1.55
	env.ayionphos_gi_bounce_feedback = 0.72
	env.ayionphos_gi_short_range_ao_strength = 0.80
	env.ayionphos_gi_short_range_gi_strength = 0.55
	env.ayionphos_gi_max_trace_distance = 24.0
	env.ayionphos_gi_sky_leaking = 0.0
	env.ayionphos_gi_max_roughness_glossy = 0.48
	env.ayionphos_gi_use_radiance_cache = true

	we.environment = env
	add_child(we)

	# Strong directional sunlight streaming deeply into the gallery through the tall left windows
	sun = DirectionalLight3D.new()
	sun.light_intensity_lux = PI
	sun.rotation_degrees = Vector3(-16.5, -62.0, 0.0)
	sun.light_color = Color(1.0, 0.93, 0.80)
	sun.light_indirect_energy = 1.0 / PI
	sun.light_energy = 9.5
	sun.shadow_enabled = true
	sun.shadow_bias = 0.03
	sun.shadow_normal_bias = 0.8
	sun.directional_shadow_max_distance = 35.0
	add_child(sun)

func _make_mat(albedo: Color, rough: float, metal: float = 0.0, emit: Color = Color(0, 0, 0), emit_energy: float = 0.0) -> StandardMaterial3D:
	var m = StandardMaterial3D.new()
	m.emission_intensity = 1.0
	m.albedo_color = albedo
	m.roughness = rough
	m.metallic = metal
	if emit_energy > 0.0:
		m.emission_enabled = true
		m.emission = emit
		m.emission_energy_multiplier = emit_energy
	return m

func _add_box(parent: Node3D, sz: Vector3, pos: Vector3, mat: Material, rot_deg: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mi = MeshInstance3D.new()
	var bm = BoxMesh.new()
	bm.size = sz
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.rotation_degrees = rot_deg
	parent.add_child(mi)
	return mi

func _add_sphere(parent: Node3D, radius: float, pos: Vector3, mat: Material) -> MeshInstance3D:
	var mi = MeshInstance3D.new()
	var sm = SphereMesh.new()
	sm.radius = radius
	sm.height = radius * 2.0
	sm.radial_segments = 48
	sm.rings = 24
	mi.mesh = sm
	mi.material_override = mat
	mi.position = pos
	parent.add_child(mi)
	return mi

func _add_cylinder(parent: Node3D, radius: float, height: float, pos: Vector3, mat: Material) -> MeshInstance3D:
	var mi = MeshInstance3D.new()
	var cm = CylinderMesh.new()
	cm.top_radius = radius
	cm.bottom_radius = radius
	cm.height = height
	cm.radial_segments = 32
	mi.mesh = cm
	mi.material_override = mat
	mi.position = pos
	parent.add_child(mi)
	return mi

func _build_gallery_scene() -> void:
	var static_root = Node3D.new()
	static_root.name = "GalleryGeometry"
	add_child(static_root)

	# Architectural materials
	var mat_plaster = _make_mat(Color(0.86, 0.84, 0.81), 0.86)
	var mat_ceiling = _make_mat(Color(0.88, 0.86, 0.82), 0.88)
	var mat_beam = _make_mat(Color(0.42, 0.30, 0.22), 0.70)
	var mat_floor_stone = _make_mat(Color(0.62, 0.59, 0.55), 0.34, 0.06)
	var mat_floor_glossy = _make_mat(Color(0.32, 0.34, 0.38), 0.08, 0.22)
	var mat_terracotta = _make_mat(Color(0.86, 0.30, 0.16), 0.76) # Vivid sunlit bounce wall!
	var mat_deep_teal = _make_mat(Color(0.28, 0.50, 0.52), 0.78)
	var mat_dark_frame = _make_mat(Color(0.12, 0.12, 0.14), 0.28, 0.85)
	var mat_plinth = _make_mat(Color(0.76, 0.74, 0.70), 0.40, 0.06)

	# High-metallic / low-roughness reflection showcase materials
	var mat_chrome = _make_mat(Color(0.95, 0.96, 0.98), 0.025, 1.0)
	var mat_gold = _make_mat(Color(0.98, 0.78, 0.36), 0.10, 1.0)
	var mat_copper = _make_mat(Color(0.92, 0.50, 0.34), 0.22, 0.96)
	var mat_satin_silver = _make_mat(Color(0.84, 0.86, 0.90), 0.32, 0.92)
	var mat_mirror = _make_mat(Color(0.96, 0.97, 1.0), 0.015, 1.0)
	var mat_ceramic_matte = _make_mat(Color(0.85, 0.83, 0.79), 0.88, 0.0)

	# HDR Emissive materials (cast vivid multi-bounce colored GI & sharp specular reflections!)
	var mat_hdr_cyan = _make_mat(Color(0.10, 0.92, 1.0), 0.15, 0.0, Color(0.05, 0.88, 1.0), 9.5)
	var mat_hdr_coral = _make_mat(Color(1.0, 0.28, 0.12), 0.15, 0.0, Color(1.0, 0.24, 0.08), 10.5)
	var mat_hdr_lime = _make_mat(Color(0.28, 1.0, 0.42), 0.15, 0.0, Color(0.20, 1.0, 0.38), 8.5)
	var mat_hdr_amber = _make_mat(Color(1.0, 0.80, 0.38), 0.15, 0.0, Color(1.0, 0.72, 0.28), 8.5)

	# === Room Shell: X in [-5.5, 5.5] (11m), Y in [0, 4.8] (4.8m), Z in [-5.0, 5.0] (10m) ===
	# Outer floor + central recessed glossy reflection runway
	_add_box(static_root, Vector3(11.6, 0.4, 10.6), Vector3(0.0, -0.2, 0.0), mat_floor_stone)
	_add_box(static_root, Vector3(5.6, 0.03, 7.6), Vector3(0.1, 0.015, -0.2), mat_floor_glossy)

	# Sunlit terracotta bounce carpet/pad right where the sunbeam lands
	_add_box(static_root, Vector3(2.8, 0.04, 3.6), Vector3(-2.6, 0.02, 0.5), mat_terracotta)

	# Ceiling slab + coffered architectural wood beams
	_add_box(static_root, Vector3(11.6, 0.4, 10.6), Vector3(0.0, 5.0, 0.0), mat_ceiling)
	for bz in [-3.4, -1.7, 0.0, 1.7, 3.4]:
		_add_box(static_root, Vector3(11.0, 0.42, 0.28), Vector3(0.0, 4.59, bz), mat_beam)
	for bx in [-2.6, 0.0, 2.6]:
		_add_box(static_root, Vector3(0.24, 0.30, 10.0), Vector3(bx, 4.65, 0.0), mat_beam)

	# Back wall (Z = -5.0) with 2 deep recessed alcoves (left & right) + central partition feature
	_add_box(static_root, Vector3(11.6, 5.2, 0.45), Vector3(0.0, 2.4, -5.2), mat_plaster)
	# Alcove dividers protruding forward from back wall
	_add_box(static_root, Vector3(0.45, 4.8, 1.4), Vector3(-3.4, 2.4, -4.3), mat_plaster)
	_add_box(static_root, Vector3(0.45, 4.8, 1.4), Vector3(-0.9, 2.4, -4.3), mat_plaster)
	_add_box(static_root, Vector3(0.45, 4.8, 1.4), Vector3(1.1, 2.4, -4.3), mat_plaster)
	_add_box(static_root, Vector3(0.45, 4.8, 1.4), Vector3(3.6, 2.4, -4.3), mat_plaster)
	# Alcove soffits (headers)
	_add_box(static_root, Vector3(2.5, 0.55, 1.4), Vector3(-2.15, 4.1, -4.3), mat_plaster)
	_add_box(static_root, Vector3(2.5, 0.55, 1.4), Vector3(2.35, 4.1, -4.3), mat_plaster)

	# Front wall (Z = +5.0) & Right wall (X = +5.5)
	_add_box(static_root, Vector3(11.6, 5.2, 0.45), Vector3(0.0, 2.4, 5.2), mat_deep_teal)
	_add_box(static_root, Vector3(0.45, 5.2, 10.6), Vector3(5.7, 2.4, 0.0), mat_deep_teal)

	# Left Wall (X = -5.5): Two tall sunlit architectural windows with deep mullions!
	# Bottom sill & top lintel
	_add_box(static_root, Vector3(0.55, 0.85, 10.6), Vector3(-5.6, 0.425, 0.0), mat_plaster)
	_add_box(static_root, Vector3(0.55, 0.85, 10.6), Vector3(-5.6, 4.375, 0.0), mat_plaster)
	# Wall piers framing two big window bays (Z in [-3.1, -0.3] and [0.5, 3.3])
	_add_box(static_root, Vector3(0.55, 3.2, 2.2), Vector3(-5.6, 2.4, -4.2), mat_plaster)
	_add_box(static_root, Vector3(0.55, 3.2, 0.8), Vector3(-5.6, 2.4, 0.1), mat_plaster)
	_add_box(static_root, Vector3(0.55, 3.2, 2.0), Vector3(-5.6, 2.4, 4.3), mat_plaster)
	# Dark metallic window mullions (cast crisp architectural shadow bars across floor!)
	for wz in [-2.15, -1.25, 1.45, 2.35]:
		_add_box(static_root, Vector3(0.14, 3.15, 0.09), Vector3(-5.55, 2.4, wz), mat_dark_frame)
	for wy in [1.9, 3.0]:
		_add_box(static_root, Vector3(0.14, 0.09, 2.8), Vector3(-5.55, wy, -1.7), mat_dark_frame)
		_add_box(static_root, Vector3(0.14, 0.09, 2.8), Vector3(-5.55, wy, 1.9), mat_dark_frame)

	# Sunlit terracotta architectural baffle near window (catches direct sun -> vivid warm bounce!)
	_add_box(static_root, Vector3(0.28, 3.4, 2.1), Vector3(-4.1, 1.7, 2.55), mat_terracotta, Vector3(0, 18, 0))

	# Freestanding Gallery Colonade Pillars (showcase GI wrap-around + shadow-side bounce!)
	for pz in [-1.8, 1.4]:
		_add_cylinder(static_root, 0.30, 4.4, Vector3(-2.6, 2.2, pz), mat_plaster)
		_add_box(static_root, Vector3(0.76, 0.18, 0.76), Vector3(-2.6, 0.09, pz), mat_plinth)
		_add_box(static_root, Vector3(0.76, 0.18, 0.76), Vector3(-2.6, 4.35, pz), mat_plinth)

	# === HDR Emissive Installations (Huge GI Showcase!) ===
	# 1) Left-back alcove: Tall vertical Cyan HDR Neon Tube + backing matte bounce wall
	_add_box(static_root, Vector3(0.16, 3.1, 0.16), Vector3(-2.15, 2.0, -4.75), mat_hdr_cyan)
	_add_box(static_root, Vector3(0.32, 0.14, 0.32), Vector3(-2.15, 0.38, -4.75), mat_dark_frame)
	_add_box(static_root, Vector3(0.32, 0.14, 0.32), Vector3(-2.15, 3.62, -4.75), mat_dark_frame)
	# Matte white sculptural pedestal right in front of the cyan light to catch strong cyan GI & sharp contact shadow
	_add_box(static_root, Vector3(0.65, 1.05, 0.65), Vector3(-2.15, 0.525, -3.55), mat_ceramic_matte)
	_add_sphere(static_root, 0.34, Vector3(-2.15, 1.39, -3.55), mat_ceramic_matte)

	# 2) Right-back alcove: Vivid Coral-Orange HDR Light Panel + stepped shelves
	_add_box(static_root, Vector3(1.55, 0.20, 0.18), Vector3(2.35, 2.95, -4.78), mat_hdr_coral)
	_add_box(static_root, Vector3(0.18, 1.70, 0.18), Vector3(3.05, 2.00, -4.78), mat_hdr_coral)
	_add_box(static_root, Vector3(1.80, 0.45, 0.85), Vector3(2.35, 0.225, -4.35), mat_plinth)
	_add_sphere(static_root, 0.42, Vector3(2.15, 0.87, -4.25), mat_chrome)

	# 3) Center back warm amber gallery light strip (subtle warm wash)
	_add_box(static_root, Vector3(1.15, 0.12, 0.12), Vector3(0.10, 3.65, -4.85), mat_hdr_amber)
	# Framed dark-chrome art relief in center back
	_add_box(static_root, Vector3(1.40, 1.90, 0.10), Vector3(0.10, 1.95, -4.90), mat_dark_frame)
	_add_box(static_root, Vector3(1.16, 1.66, 0.12), Vector3(0.10, 1.95, -4.86), mat_gold)

	# === Center Hero Display Island: Chrome, Gold, Copper, Matte + Full-Height Angled Mirror ===
	# Stepped plinth island
	_add_box(static_root, Vector3(3.7, 0.18, 1.45), Vector3(0.35, 0.09, -0.85), mat_plinth)
	_add_box(static_root, Vector3(0.70, 0.62, 0.70), Vector3(-0.95, 0.49, -0.85), mat_plinth)
	_add_box(static_root, Vector3(0.70, 0.78, 0.70), Vector3(0.05, 0.57, -0.85), mat_plinth)
	_add_box(static_root, Vector3(0.70, 0.62, 0.70), Vector3(1.05, 0.49, -0.85), mat_plinth)
	_add_box(static_root, Vector3(0.70, 0.46, 0.70), Vector3(2.05, 0.41, -0.85), mat_plinth)

	# 4 Hero Spheres across roughness/metallic spectrum
	_add_sphere(static_root, 0.40, Vector3(-0.95, 1.20, -0.85), mat_chrome)       # Pure mirror metal (rough=0.025)
	_add_sphere(static_root, 0.44, Vector3(0.05, 1.40, -0.85), mat_gold)          # Glossy gold (rough=0.10)
	_add_sphere(static_root, 0.40, Vector3(1.05, 1.20, -0.85), mat_copper)        # Satin copper (rough=0.22)
	_add_sphere(static_root, 0.36, Vector3(2.05, 1.00, -0.85), mat_satin_silver)  # Rougher brushed metal (rough=0.32)

	# Large Angled Floor-Standing Architectural Mirror Panel (right side, reflecting windows & spheres!)
	var mirror_holder = Node3D.new()
	mirror_holder.position = Vector3(3.85, 1.75, -0.45)
	mirror_holder.rotation_degrees = Vector3(0.0, -34.0, 0.0)
	static_root.add_child(mirror_holder)
	_add_box(mirror_holder, Vector3(2.45, 3.25, 0.14), Vector3(0, 0, -0.05), mat_dark_frame)
	_add_box(mirror_holder, Vector3(2.22, 3.02, 0.04), Vector3(0, 0, 0.025), mat_mirror)

	# Polished dark obsidian gallery bench in foreground
	_add_box(static_root, Vector3(2.4, 0.14, 0.75), Vector3(0.35, 0.48, 1.55), mat_floor_glossy)
	_add_box(static_root, Vector3(0.18, 0.42, 0.60), Vector3(-0.65, 0.21, 1.55), mat_dark_frame)
	_add_box(static_root, Vector3(0.18, 0.42, 0.60), Vector3(1.35, 0.21, 1.55), mat_dark_frame)

	# Dynamic floating HDR Emerald Light Orb (moves gently to showcase real-time dynamic GI & reflections!)
	floating_orb = _add_sphere(self, 0.17, Vector3(0.55, 2.75, 0.45), mat_hdr_lime)
	floating_orb.name = "DynamicEmissiveOrb"

func _setup_gi_volume() -> void:
	gi_volume = AyionphosGIVolume.new()
	gi_volume.name = "AyionphosGIVolume"
	gi_volume.size = Vector3(12.4, 5.8, 11.4)
	gi_volume.position = Vector3(0.0, 2.4, 0.0)
	gi_volume.voxel_size = 0.08
	add_child(gi_volume)

	if ResourceLoader.exists("res://gallery_gi_data.res"):
		var d = ResourceLoader.load("res://gallery_gi_data.res")
		if d is AyionphosGIData:
			gi_volume.data = d
			baked_data_loaded = true
			use_baked_mode = true
	else:
		# Fallback to Tier 1 Live if baked .res not present yet
		baked_data_loaded = false
		use_baked_mode = false

func _setup_camera() -> void:
	cam = Camera3D.new()
	cam.fov = 62.0
	cam.near = 0.08
	cam.far = 120.0
	add_child(cam)
	cam.make_current()
