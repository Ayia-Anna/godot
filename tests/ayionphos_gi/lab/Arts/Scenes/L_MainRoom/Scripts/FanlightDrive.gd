@tool
extends Node3D
## Twin fanlight blinds. Coordinates are relative to the inside shutter track.
const SPRING := 2.386
const SILL := 0.675
const ROWS := 18
const LEAVES := 8
const PITCH := (SPRING - SILL) / ROWS
const STEP := PI / (2 * LEAVES)

@export_range(0, 1, 0.001) var closure := 0.0:
	set(value):
		closure = clampf(value, 0, 1)
		if is_instance_valid(needle):
			_pose()

var brass := _finish("c69a59", .78)
var bronze := _finish("8e603b", .68)
var enamel := _finish("314244", .12)
var walnut := _finish("55372a", .04)
var ivory := _finish("f3dba8", .12)
var iron := _finish("241f1c", .46)
var needle: Node3D
var driver: Node3D
var pinion: Node3D
var lever: Node3D
var rows: Array[Node3D] = []
var fans: Array[Node3D] = []
var linings: Array[Node3D] = []
var bars: Array[Node3D] = []
var daylight := {}
var motion: Tween
var closing := false
const CLOSED_GI := preload("res://Arts/Scenes/L_MainRoom/ClosedShutters.res")
var volume: AyionphosGIVolume
var open_gi: AyionphosGIData
var sealed := false

func _finish(html: String, metal: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(html)
	m.metallic = metal
	m.roughness = .66 if metal < .5 else .36
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m

func _pivot(p: Node3D, pos: Vector3) -> Node3D:
	var n := Node3D.new()
	p.add_child(n)
	n.position = pos
	return n

func _part(p: Node3D, mesh: Mesh, pos: Vector3, mat: Material) -> MeshInstance3D:
	var n := MeshInstance3D.new()
	n.mesh = mesh
	n.material_override = mat
	n.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	n.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
	p.add_child(n)
	n.position = pos
	return n

func _box(p: Node3D, pos: Vector3, size: Vector3, mat: Material, angle := 0.0) -> void:
	var m := BoxMesh.new()
	m.size = size
	_part(p, m, pos, mat).rotation.z = angle

func _disc(p: Node3D, y: float, z: float, r: float, depth: float, mat: Material) -> void:
	var m := CylinderMesh.new()
	m.top_radius = r
	m.bottom_radius = r
	m.height = depth
	m.radial_segments = 48
	_part(p, m, Vector3(0,y,z), mat).rotation.x = PI/2

func _rim(p: Node3D, y: float, z: float, r: float, width: float, mat: Material) -> void:
	var m := TorusMesh.new()
	m.inner_radius = r - width
	m.outer_radius = r + width
	m.rings = 64
	m.ring_segments = 10
	_part(p,m,Vector3(0,y,z),mat).rotation.x = PI/2

func _gear(p: Node3D, y: float, teeth: int) -> Node3D:
	var g := _pivot(p,Vector3(0,y,.225))
	var r := teeth * .002
	_rim(g,0,0,r-.006,.005,bronze)
	_rim(g,0,.004,r-.008,.002,brass)
	for i in teeth:
		var a := TAU*i/teeth
		_box(g,Vector3(cos(a),sin(a),0)*r,Vector3(.009,.005,.009),brass,a)
	for i in 3:
		_box(g,Vector3.ZERO,Vector3(2*r-.014,.007,.006),bronze,i*PI/3)
	_disc(g,0,0,.016,.019,brass)
	_disc(g,0,.012,.009,.006,iron)
	return g

func _control() -> void:
	var p := _pivot(self,Vector3(0,1.58,0))
	p.name = "Regulator"
	_box(p,Vector3(0,.024,.153),Vector3(.148,.568,.092),walnut)
	for side in [-1,1]:
		_box(p,Vector3(.068*side,.024,.201),Vector3(.005,.561,.005),bronze)
		_disc(p,.024+.277*side,.185,.074,.029,walnut)
		_box(p,Vector3(0,.024+.268*side,.203),Vector3(.168,.016,.008),brass)
		_box(p,Vector3(.029*side,.569,.169),Vector3(.009,.47,.009),bronze)
		_rim(p,.024+.277*side,.201,.067,.0024,bronze)
		for x in [-.057,.057]:
			var stud := _pivot(p,Vector3(x,.024+.268*side,.21))
			_disc(stud,0,0,.005,.006,bronze)
			_box(stud,Vector3(0,0,.003),Vector3(.006,.001,.001),iron,.45*side)
	_disc(p,.155,.213,.095,.033,bronze)
	_disc(p,.155,.232,.084,.008,enamel)
	_rim(p,.155,.236,.086,.006,brass)
	_rim(p,.155,.237,.059,.0015,bronze)
	for i in 41:
		var a := PI*(1.25-i*1.5/40)
		var length := .015 if i%5 == 0 else .007
		_box(p,Vector3(.071*cos(a),.155+.071*sin(a),.237),Vector3(length,.002,.002),ivory,a)
	needle = _pivot(p,Vector3(0,.155,.241))
	_box(needle,Vector3(.022,0,0),Vector3(.094,.004,.003),ivory)
	_disc(needle,0,.003,.009,.006,brass)
	driver = _gear(p,-.013,34)
	pinion = _gear(p,-.117,18)
	lever = _pivot(p,Vector3(0,-.117,.244))
	_box(lever,Vector3(0,-.092,0),Vector3(.014,.192,.012),brass)
	_disc(lever,0,0,.013,.015,bronze)
	_disc(lever,-.187,0,.026,.023,brass)
	_disc(lever,-.187,.017,.018,.022,walnut)
	_rim(lever,-.187,.027,.015,.002,bronze)

func _window(x: float) -> void:
	var p := _pivot(self, Vector3(x,0,.036))
	# Recessed guide channels and a flush slot along the sill.
	for s in [-1,1]:
		_box(p,Vector3(.628*s,1.53,0),Vector3(.032,1.73,.052),iron)
		_box(p,Vector3(.622*s,1.53,.028),Vector3(.007,1.73,.006),bronze)
	_box(p,Vector3(0,SILL+.006,0),Vector3(1.273,.012,.05),iron)
	_box(p,Vector3(0,SPRING,.017),Vector3(1.28,.046,.041),walnut)
	_box(p,Vector3(0,SPRING,.039),Vector3(1.28,.006,.004),bronze)
	_disc(p,SPRING,.043,.046,.015,bronze)
	_disc(p,SPRING,.054,.026,.01,brass)
	var lining := _pivot(p,Vector3(0,SILL,-.01))
	linings.append(lining)
	_box(lining,Vector3(0,.5,0),Vector3(1.27,1,.003),iron)
	for i in ROWS:
		var row := _pivot(p,Vector3.ZERO)
		rows.append(row)
		_box(row,Vector3.ZERO,Vector3(1.258,PITCH,.014),enamel)
		_box(row,Vector3(0,PITCH*.5,.009),Vector3(1.245,.009,.005),bronze if i%3 == 0 else iron)
		for side in [-1,1]:
			_box(row,Vector3(.548*side,0,.009),Vector3(.016,PITCH,.005),bronze)
			_box(row,Vector3(.548*side,0,.013),Vector3(.007,.007,.004),brass)
	var bar := _pivot(p,Vector3.ZERO)
	bars.append(bar)
	_box(bar,Vector3.ZERO,Vector3(1.255,.024,.031),bronze)
	_box(bar,Vector3(0,0,.016),Vector3(1.24,.005,.003),brass)
	# Two opposed stacks of leaves. Each blade overlaps the next in its own depth plane.
	for side in [-1,1]:
		var bank := _pivot(p,Vector3(0,SPRING,-.017 + side*.00042))
		if side < 0:
			bank.rotation.y = PI
		for i in LEAVES:
			var blade := _pivot(bank,Vector3(0,0,side*(i*.0017-.007)))
			fans.append(blade)
			var m := ImmediateMesh.new()
			m.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
			m.surface_set_normal(Vector3.BACK*side)
			m.surface_add_vertex(Vector3.ZERO)
			var low := Vector3(.646,-.009,0)
			var high := Vector3(.646,.646*tan(STEP+.015),0)
			m.surface_add_vertex(high if side > 0 else low)
			m.surface_add_vertex(low if side > 0 else high)
			m.surface_end()
			_part(blade,m,Vector3.ZERO,enamel)
			_box(blade,Vector3(.312,0,.0007*side),Vector3(.624,.008,.001),bronze)

func _ready() -> void:
	_control()
	_window(-.72)
	_window(.72)
	closing = closure > .5
	if not Engine.is_editor_hint():
		volume = get_node_or_null("../../../Lights/AyionphosGIVolume")
		if volume:
			open_gi = volume.data
		for id in ["WindowBounce","FloorReturn","StudyReflection","LeftShaft","RightShaft"]:
			var light := get_node_or_null("../../../Lights/"+id)
			if light:
				var prop := "light_energy" if light is Light3D else "intensity"
				daylight[light] = [prop, light.get(prop), light.visible]
	_pose()

func _pose() -> void:
	var rise := smoothstep(0,.79,closure)
	var spread := smoothstep(.62,1,closure)
	needle.rotation.z = PI*(1.25-1.5*closure)
	driver.rotation.z = -TAU*closure
	pinion.rotation.z = PI/18 + TAU*closure*34/18
	lever.rotation.z = lerpf(-.39,.39,smoothstep(0,.22,closure))
	var top := SILL + (SPRING-SILL)*rise
	for lining in linings:
		lining.visible = rise > .0001
		lining.scale.y = maxf(.0001,top-SILL)
	for bar in bars:
		bar.position.y = top+.01
	for i in rows.size():
		var height := clampf(top-SILL-(i%ROWS)*PITCH,0,PITCH)
		var row := rows[i]
		row.visible = height > .0001
		if row.visible:
			row.position.y = top-(i%ROWS)*PITCH-height*.5
			row.scale.y = height/PITCH
	for i in fans.size():
		var blade := fans[i]
		var fraction := clampf(spread*LEAVES,0,1)
		blade.visible = fraction > .0001
		if blade.visible:
			blade.rotation.z = STEP*minf(i%LEAVES,maxf(0,spread*LEAVES-1))
			blade.scale.y = fraction
	var transmission := (1-rise)*.87 + (1-spread)*.13
	# Swap only when the remaining opening is smaller than a GI voxel.
	if volume and open_gi and sealed != (spread >= .94):
		sealed = spread >= .94
		volume.data = CLOSED_GI if sealed else open_gi
	for light in daylight:
		var saved: Array = daylight[light]
		light.set(saved[0], saved[1]*transmission)
		light.visible = saved[2] and transmission > .001

func toggle() -> void:
	closing = not closing if motion and motion.is_running() else closure < .5
	if motion:
		motion.kill()
	var target := 1.0 if closing else 0.0
	motion = create_tween()
	motion.tween_property(self,"closure",target,3.2*absf(closure-target))

func _unhandled_input(event: InputEvent) -> void:
	if Engine.is_editor_hint() or not event.is_pressed() or event.is_echo():
		return
	if event is InputEventKey and event.keycode == KEY_H:
		toggle()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		var cam := get_viewport().get_camera_3d()
		if not cam:
			return
		var origin := to_local(cam.project_ray_origin(event.position))
		var ray := global_basis.inverse()*cam.project_ray_normal(event.position)
		var hit = Plane(Vector3.BACK,.23).intersects_ray(origin,ray)
		if hit == null or absf(hit.x) > .116 or hit.y < 1.24 or hit.y > 1.84:
			return
		toggle()
	else:
		return
	get_viewport().set_input_as_handled()
