@tool
extends Node3D
## Twin fanlight blinds. Coordinates are relative to the inside shutter track.
const INSTRUMENT_REVISION := 2
const SPRING := 2.386
const SILL := 0.675
const ROWS := 18
const LEAVES := 8
const PITCH := (SPRING - SILL) / ROWS
const STEP := PI / (2 * LEAVES)

@export_range(0, 1, 0.001) var closure := 0.0:
	set(value):
		closure = clampf(value, 0, 1)
		if Engine.is_editor_hint() and is_node_ready():
			var preview := get_node_or_null("Regulator")
			if preview and preview.get_meta(&"instrument_revision", 0) != INSTRUMENT_REVISION:
				_refresh_instrument()
				return
		if is_instance_valid(needle):
			_pose()


var brass := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Brass.tres")
var bronze := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Bronze.tres")
var enamel := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Enamel.tres")
var walnut := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Walnut.tres")
var ivory := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Ivory.tres")
var iron := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Iron.tres")
var casing := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Regulator.tres")
var dial := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Aperture.tres")
var lens := preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/ClockCrystal.tres")
var needle: Node3D
var driver: Node3D
var pinion: Node3D
var lever: Node3D
var rows: Array[Node3D] = []
var fans: Array[Node3D] = []
var linings: Array[Node3D] = []
var bars: Array[Node3D] = []
var daylight := {}
var panes: Array[MeshInstance3D] = []
var crystal: MeshInstance3D
var bell: MeshInstance3D
var inkwell: MeshInstance3D
var glass_probe: ReflectionProbe
var probe_energy := 1.0
var motion: Tween
var closing := false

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

# Millimetre profiles in the local plane of the instrument.
func _plate(p: Node3D, contour: PackedVector2Array, z: float, depth: float, mat: Material, inset := 0.5) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if mat == walnut or mat == casing:
		st.set_custom_format(0,SurfaceTool.CUSTOM_RG_FLOAT)
	var ring := PackedVector2Array()
	var n := contour.size()
	for j in n:
		var u := (contour[j]-contour[(j+n-1)%n]).normalized()
		var v := (contour[(j+1)%n]-contour[j]).normalized()
		var bis := (u+v).normalized()
		ring.append(contour[j]+Vector2(-bis.y,bis.x)*inset/maxf(.3,bis.dot(u)))
	var tri := Geometry2D.triangulate_polygon(ring)
	var faces := PackedVector3Array()
	for i in range(0,tri.size(),3):
		for k in [0,1,2]:
			var a := ring[tri[i+k]]
			faces.append(Vector3(a.x,a.y,z))
		for k in [2,1,0]:
			var a := ring[tri[i+k]]
			faces.append(Vector3(a.x,a.y,z+depth))
	var planes := [ring,contour,contour,ring]
	var levels := [z,z+inset,z+depth-inset,z+depth]
	for layer in 3:
		for j in n:
			for idx in [0,2,1,1,2,3]:
				var h: int = layer+(idx>>1)
				var q: Vector2 = planes[h][(j+idx%2)%n]
				faces.append(Vector3(q.x,q.y,levels[h]))
	var horizontal := contour[0].x < -600.
	for i in faces.size():
		var a := faces[i]
		if mat == walnut or mat == casing:
			# Only the two 45-degree cuts carry a lighter, exposed finish.
			var band := floori(float(i-2*tri.size())/(6*n))
			st.set_color(Color(1,1,1,.44 if band==0 or band==2 else 0.))
			st.set_custom(0,Color(-.5,-.5,0,0))
			var uv := Vector2(a.x+.63*a.z,a.y+.28*a.z)
			if mat==casing:
				# Keep stiles vertical and run the grain across the depth of the cheek.
				var u := a.x if band<0 else signf(a.x)*(76.+199.-a.z)+.14*a.x
				st.set_uv(Vector2(u,a.y)*.00185+Vector2(.61,.49))
			else:
				st.set_uv((Vector2(uv.y,uv.x) if horizontal else uv)*.00135)
		else:
			st.set_uv(Vector2(a.x+a.z,a.y+a.z)*.005)
		st.set_smooth_group(-1)
		st.add_vertex(a*.001)
	st.generate_normals()
	st.generate_tangents()
	_part(p,st.commit(),Vector3.ZERO,mat)

func _wheel_mesh(teeth: int) -> ArrayMesh:
	# One continuous web, bore and cut-outs. 4 mm module, 104 mm shaft pitch.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var n := teeth*12
	var radius := teeth*2.0
	var spokes := 6 if teeth==34 else 4
	var roots := [6.,12. if teeth==34 else 10.,radius-11.,radius-5.]
	var outline := [-5.,-4.85,-3.7,-1.18,1.75,3.42,3.62,3.42,1.75,-1.18,-3.7,-4.85]
	var coords := PackedVector2Array()
	var cells := []
	var edges := {}
	for layer in 4:
		for i in n:
			var r: float = roots[layer] if layer<3 else radius+outline[(i+6)%12]
			coords.append(Vector2.from_angle(TAU*i/n)*r)
	for layer in 3:
		for i in n:
			var a := TAU*(i+.5)/n
			if layer==1 and absf(wrapf(a,-PI/spokes,PI/spokes))>.102:
				continue
			var k := i+n*layer
			var j := (i+1)%n+n*layer
			var quad := [k,k+n,j+n,j]
			for t in 4:
				var e := Vector2i(quad[t],quad[(t+1)%4])
				if not edges.erase(Vector2i(e.y,e.x)):edges[e]=true
			for idx in [0,1,2,0,2,3]:cells.append(quad[idx])
	var points := PackedVector3Array()
	for k in cells:
		var a := coords[k]
		points.append(Vector3(a.x,a.y,-4))
	for i in range(cells.size()-1,-1,-1):
		var a := coords[cells[i]]
		points.append(Vector3(a.x,a.y,4))
	for e in edges:
		for j in [0,2,1,1,2,3]:
			var a := coords[e.x if j%2==0 else e.y]
			points.append(Vector3(a.x,a.y,4 if j>=2 else -4))
	for a in points:
		st.set_smooth_group(-1)
		st.set_uv(Vector2(a.x+a.z,a.y+a.z)*.01)
		st.add_vertex(a*.001)
	st.generate_normals()
	st.generate_tangents()
	st.index()
	return st.commit()

func _gear(p: Node3D, y: float, teeth: int) -> Node3D:
	var g := _pivot(p,Vector3(0,y,.225))
	var r := teeth*.002
	_part(g,_wheel_mesh(teeth),Vector3.ZERO,brass)
	_rim(g,0,.004,r-.008,.0012,bronze)
	_disc(g,0,-.012,.006,.034,iron)
	_disc(g,0,-.018,.013,.015,bronze)
	_disc(g,0,.006,.010,.004,bronze)
	_disc(g,0,.009,.006,.002,brass)
	_box(g,Vector3(0,0,.0101),Vector3(.008,.001,.0003),iron,.45)
	return g

func _shaft(p:Node3D, x:float, bottom:float, top:float, radius:float, mat:Material) -> void:
	var shaft:=CylinderMesh.new()
	shaft.radial_segments=32
	shaft.height=top-bottom
	shaft.top_radius=radius
	shaft.bottom_radius=radius
	_part(p,shaft,Vector3(x,(top+bottom)*.5,.166),mat)

func _dial_face(p:Node3D, radius:float, z:float, mat:Material) -> void:
	var st:=SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 128:
		for q:Vector2 in [Vector2.ZERO,Vector2.from_angle(TAU*(i+1)/128),Vector2.from_angle(TAU*i/128)]:
			st.set_normal(Vector3.BACK)
			st.set_uv(q*Vector2(.5,-.5)+Vector2(.5,.5))
			st.add_vertex(Vector3(q.x*radius,q.y*radius,0))
	st.generate_tangents()
	_part(p,st.commit(),Vector3(0,.155,z),mat)

func _control() -> void:
	var p := _pivot(self,Vector3(0,1.58,0))
	p.name = "Regulator"
	p.set_meta(&"instrument_revision", INSTRUMENT_REVISION)
	for layer in 3:
		var loop := PackedVector2Array()
		var r := 76.-layer*4.
		for j in 49:
			var q := Vector2.from_angle(PI*j/48)*r
			loop.append(q+Vector2(0,254))
		for j in 49:
			var q := Vector2.from_angle(PI+PI*j/48)*r
			loop.append(q+Vector2(0,-254))
		_plate(p,loop,[125.,183.,187.][layer],[58.,4.,12.][layer],bronze if layer==1 else casing,1.6)
	# Bridge seated on the header, with an intermediate wall-mounted guide.
	_plate(p,[Vector2(-49,785),Vector2(49,785),Vector2(49,812),Vector2(39,822),Vector2(-39,822),Vector2(-49,812)],150.,29.,bronze,2.)
	_plate(p,[Vector2(-43,553),Vector2(43,553),Vector2(43,573),Vector2(-43,573)],125.,50.,bronze,1.5)
	var collar:=_pivot(p,Vector3(0,.563,.175))
	_disc(collar,0,.001,.007,.002,brass)
	_disc(collar,0,.003,.004,.002,bronze)
	_box(collar,Vector3(0,0,.004),Vector3(.005,.0009,.00035),iron,.47)
	for side in [-1,1]:
		var x:float=.029*side
		_shaft(p,x,.313,.337,.011,bronze)
		_shaft(p,x,.337,.341,.012,brass)
		_shaft(p,x,.341,.546,.0047,brass)
		_shaft(p,x,.546,.553,.008,bronze)
		_shaft(p,x,.573,.58,.008,bronze)
		_shaft(p,x,.58,.773,.0047,brass)
		_shaft(p,x,.773,.777,.011,brass)
		_shaft(p,x,.777,.785,.009,bronze)
		var bolt:=_pivot(p,Vector3(x,.805,.179))
		_disc(bolt,0,.0015,.0055,.003,brass)
		_box(bolt,Vector3(0,0,.003),Vector3(.006,.00085,.0004),iron,.58*side)
		for h in [-.234,.265]:
			var stud := _pivot(p,Vector3(.051*side,h,.199))
			_disc(stud,0,.001,.006,.002,bronze)
			_disc(stud,0,.003,.004,.002,brass)
			_box(stud,Vector3(0,0,.004),Vector3(.005,.0008,.00035),iron,.54*side)
	_disc(p,.155,.213,.094,.028,bronze)
	_disc(p,.155,.228,.091,.003,brass)
	_dial_face(p,.084,.232,dial)
	_rim(p,.155,.231,.087,.0046,brass)
	_rim(p,.155,.234,.081,.00085,bronze)
	# Raised spun bezel and a clear cover beyond the moving centre screw.
	var profile:=CylinderMesh.new()
	profile.cap_top=false
	profile.cap_bottom=false
	profile.height=.015
	profile.radial_segments=128
	profile.top_radius=.083
	profile.bottom_radius=.085
	_part(p,profile,Vector3(0,.155,.2395),bronze).rotation.x=PI/2
	_rim(p,.155,.247,.083,.00165,brass)
	_dial_face(p,.0828,.247,lens)
	for side in [-1,1]:
		var stop := _pivot(p,Vector3(.054*side,.108,.233))
		_disc(stop,0,.002,.0026,.005,brass)
	needle = _pivot(p,Vector3(0,.155,.237))
	_plate(needle,[Vector2(-24,-3),Vector2(-16,-5),Vector2(-11,-2),Vector2(24,-2),Vector2(67,0),Vector2(24,2),Vector2(-11,2),Vector2(-16,5),Vector2(-24,3)],0.,2.,ivory,.15)
	_disc(needle,0,-.001,.005,.007,bronze)
	_disc(needle,0,.004,.009,.004,brass)
	_disc(needle,0,.007,.004,.002,iron)
	driver = _gear(p,-.013,34)
	pinion = _gear(p,-.117,18)
	# Slotted quadrant below the gear train, centred on the crank bearing.
	for layer in 2:
		var guide := PackedVector2Array()
		var half_width := 9. if layer==0 else 4.
		for side in [1,-1]:
			for j in 49:
				var phi: float = side*(j/48.-.5)*.88
				guide.append(Vector2(sin(phi),-cos(phi))*(182.+side*half_width)+Vector2(0,-117))
		_plate(p,guide,199.+layer*2.,2.,bronze if layer==0 else iron,.38)
	for side in [-1,1]:
		var limit := _pivot(p,Vector3(.182*sin(side*.423),-.117-.182*cos(.423),.202))
		_disc(limit,0,.003,.0048,.008,brass)
		_box(limit,Vector3(0,0,.007),Vector3(.006,.0009,.0003),iron,side*.423)
	lever = _pivot(p,Vector3(0,-.117,.244))
	_disc(lever,-.182,-.02375,.00325,.0345,bronze)
	_disc(lever,0,-.005,.008,.009,bronze)
	_plate(lever,[Vector2(-12,-183),Vector2(12,-183),Vector2(6,-154),Vector2(5,-47),Vector2(10,-6),Vector2(10,3),Vector2(-10,3),Vector2(-10,-6),Vector2(-5,-47),Vector2(-6,-154)],-4.,8.,brass,1.2)
	_disc(lever,0,.005,.013,.006,bronze)
	_disc(lever,0,.009,.008,.002,brass)
	_disc(lever,-.182,.001,.021,.015,bronze)
	_disc(lever,-.182,.017,.011,.017,brass)
	var grip := PackedVector2Array()
	for j in 64:
		grip.append(Vector2.from_angle(TAU*j/64)*16.+Vector2(0,-182))
	_plate(lever,grip,25.,32.,walnut,1.5)
	_rim(lever,-.182,.055,.015,.0018,brass)
	_disc(lever,-.182,.058,.006,.002,brass)


func _window(x: float) -> void:
	var p := _pivot(self, Vector3(x,0,.036))
	# Recessed guide channels and a flush slot along the sill.
	for s in [-1,1]:
		_box(p,Vector3(.628*s,1.53,0),Vector3(.032,1.73,.052),iron)
		_box(p,Vector3(.622*s,1.53,.028),Vector3(.007,1.73,.006),bronze)
	_box(p,Vector3(0,SILL+.006,0),Vector3(1.273,.012,.05),iron)
	var rail := _pivot(p,Vector3(0,SPRING,.017))
	_plate(rail,[Vector2(-640,-23),Vector2(640,-23),Vector2(640,23),Vector2(-640,23)],-20.5,41.,walnut,1.65)
	_box(p,Vector3(0,SPRING,.039),Vector3(1.28,.006,.004),bronze)
	_disc(p,SPRING,.043,.021,.015,bronze)
	_disc(p,SPRING,.054,.013,.01,brass)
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
			var m := SurfaceTool.new()
			m.begin(Mesh.PRIMITIVE_TRIANGLES)
			m.set_normal(Vector3.BACK*side)
			m.set_uv(Vector2.ZERO)
			m.add_vertex(Vector3.ZERO)
			var low := Vector3(.646,-.009,0)
			var high := Vector3(.646,.646*tan(STEP+.015),0)
			for point: Vector3 in ([high,low] if side > 0 else [low,high]):
				m.set_uv(Vector2(point.x,point.y))
				m.add_vertex(point)
			m.generate_tangents()
			_part(blade,m.commit(),Vector3.ZERO,enamel)
			_box(blade,Vector3(.312,0,.0007*side),Vector3(.624,.008,.001),bronze)

@export_tool_button("刷新窗间仪表") var refresh_instrument := _refresh_instrument

# Script reload keeps unowned preview meshes alive. Replace only our instrument,
# preserving the shutter arrays, the current pose and all authored scene nodes.
func _refresh_instrument() -> void:
	if not Engine.is_editor_hint() or not is_node_ready():
		return
	var previous := get_node_or_null("Regulator")
	if previous == null or previous.owner != null:
		return
	for child in previous.find_children("*", "", true, false):
		if child.owner != null:
			return
	casing = preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Regulator.tres")
	dial = preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/Aperture.tres")
	lens = preload("res://Boil/Scenes/L_MainRoom/Materials/Furnishing/ClockCrystal.tres")
	remove_child(previous)
	_control()
	_pose()
	previous.queue_free()

func _ready() -> void:
	_control()
	_window(-.72)
	_window(.72)
	closing = closure > .5
	for pane in get_parent().find_children("Glazing", "MeshInstance3D"):
		panes.append(pane)
	crystal = get_node_or_null("../../Props/ObservatoryClock/Craft_0_0")
	bell = get_node_or_null("../../Props/DeskProps/WardianCase/BellGlass")
	inkwell = get_node_or_null("../../Props/DeskProps/Journal/Ink/Craft_0_1")
	if not Engine.is_editor_hint():
		# Only the continuous backing strips and fan leaves contribute to GI.
		for part in linings + fans:
			var surface := part.get_child(0) as MeshInstance3D
			surface.gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC
			surface.add_to_group(&"dynamic_gi")
		glass_probe = get_node_or_null("../../../Lights/GlassReflection")
		if glass_probe:
			probe_energy = glass_probe.intensity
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
	# The cached room reflection retains a small contribution from the desk lamp.
	for pane in panes:
		if is_instance_valid(pane):
			pane.set_instance_shader_parameter(&"glass_source_visibility", transmission)
	if is_instance_valid(crystal):
		crystal.set_instance_shader_parameter(&"glass_source_visibility",transmission)
	if is_instance_valid(bell):
		bell.set_instance_shader_parameter(&"glass_source_visibility",transmission)
	if is_instance_valid(inkwell):
		inkwell.set_instance_shader_parameter(&"glass_source_visibility",transmission)
	if is_instance_valid(glass_probe):
		glass_probe.intensity = probe_energy * lerpf(.14,1.0,transmission)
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
