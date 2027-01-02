@tool
extends EditorDebuggerPlugin

var panels := {}

func _has_capture(prefix: String) -> bool:
	return prefix == "cloth_sim"

func _capture(message: String, data: Array, session_id: int) -> bool:
	if message not in ["cloth_sim:sample","cloth_sim:list"] or data.is_empty() or not panels.has(session_id):
		return false
	var panel: Dictionary = panels[session_id]
	if message == "cloth_sim:list":
		var paths: PackedStringArray = data[0]
		var picker: OptionButton = panel.picker
		picker.clear()
		for path in paths:
			picker.add_item(path)
		picker.disabled = paths.is_empty()
		if paths.is_empty():
			panel.path.text = ""
			panel.label.text = "No cloth in the current scene"
		else:
			picker.select(maxi(0, paths.find(panel.path.text)))
			panel.path.text = paths[picker.selected]
		panel.sample = {}
		panel.canvas.queue_redraw()
		return true
	if not panel.watch.button_pressed:
		return true
	var sample: Dictionary = data[0]
	panel.sample = sample
	panel.canvas.queue_redraw()
	if sample.is_empty():
		panel.label.text = "No active cloth at this path"
	else:
		var clock: String = ["Process","Physics","Unscaled","Manual","Skeleton","Manual unscaled"][sample.clock]
		var mode: String = ["Serial","Parallel","Batch","Auto"][sample.resolved_mode]
		var residual := "%.2f mm" % (sample.residual_m*1000) if sample.get("residual_measured",false) else "unmeasured"
		panel.label.text = "%s / %s × %d   Steps %d   Pins %d/%d   Contact correction %.2f mm   Peak penetration %s   Residual %s" % [clock,mode,sample.get("batch_width",1),sample.substeps,sample.fixed.count(1),sample.points.size(),1000*sample.correction,"%.2f mm" % (sample.peak_m*1000) if sample.has("peak_m") else "—",residual]
	return true

func _setup_session(session_id: int) -> void:
	var session := get_session(session_id)
	var tab := VBoxContainer.new()
	tab.name = "Cloth"
	var row := HBoxContainer.new()
	tab.add_child(row)
	var refresh := Button.new()
	refresh.text = "Refresh cloth"
	refresh.pressed.connect(func():
		if session.is_active():
			session.send_message("cloth_sim:list",[]))
	row.add_child(refresh)
	var picker := OptionButton.new()
	picker.custom_minimum_size.x = 160
	picker.fit_to_longest_item = false
	picker.disabled = true
	row.add_child(picker)
	var path := LineEdit.new()
	picker.item_selected.connect(func(index): path.text = picker.get_item_text(index))
	path.placeholder_text = "Cloth node path relative to running scene"
	path.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(path)
	var axis := OptionButton.new()
	for title in ["XY","XZ","ZY"]:
		axis.add_item(title)
	row.add_child(axis)
	var watch := CheckButton.new()
	watch.text = "Sample"
	row.add_child(watch)
	var label := Label.new()
	label.text = "Gold pins · cyan particle radii · red contacts"
	tab.add_child(label)
	var canvas := Control.new()
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas.clip_contents = true
	tab.add_child(canvas)
	var timer := Timer.new()
	timer.wait_time = 0.25
	tab.add_child(timer)
	var panel := {refresh=refresh,picker=picker,path=path,label=label,canvas=canvas,sample={},watch=watch,axis=axis}
	panels[session_id] = panel
	canvas.draw.connect(_draw_sample.bind(panel))
	axis.item_selected.connect(func(_i): canvas.queue_redraw())
	timer.timeout.connect(func():
		if session.is_active() and tab.is_visible_in_tree() and not path.text.is_empty():
			session.send_message("cloth_sim:sample",[path.text]))
	watch.toggled.connect(func(on):
		if on:
			timer.start()
		else:
			timer.stop()
			panel.sample = {}
			label.text = "Gold pins · cyan particle radii · red contacts"
			canvas.queue_redraw())
	session.stopped.connect(func():
		watch.button_pressed = false
		picker.clear()
		picker.disabled = true)
	session.add_session_tab(tab)

func _draw_sample(panel: Dictionary) -> void:
	var s: Dictionary = panel.sample
	if s.is_empty() or s.points.is_empty():
		return
	var canvas: Control = panel.canvas
	var axes: Vector2i = [Vector2i(0,1),Vector2i(0,2),Vector2i(2,1)][panel.axis.selected]
	var project := func(p: Vector3) -> Vector2: return Vector2(p[axes.x],-p[axes.y])
	var rect := Rect2(project.call(s.points[0]),Vector2.ZERO)
	for p in s.points:
		rect = rect.expand(project.call(p))
	var scale := 0.9 * minf(canvas.size.x/maxf(rect.size.x,0.01),canvas.size.y/maxf(rect.size.y,0.01))
	var center := canvas.size*0.5 - rect.get_center()*scale
	for key in ["links","contacts"]:
		var lines := PackedVector2Array()
		for p in s[key]:
			lines.append(center + project.call(p)*scale)
		if lines.size():
			canvas.draw_multiline(lines, Color.RED if key=="contacts" else Color.SLATE_GRAY,2 if key=="contacts" else 1)
	for i in s.points.size():
		canvas.draw_circle(center+project.call(s.points[i])*scale,maxf(1.5,s.radii[i]*scale),Color.GOLD if s.fixed[i] else Color.CYAN,false,1.0)
