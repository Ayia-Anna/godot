extends SceneTree

func _init():
	var graph := VisualShader.new()
	graph.set("flags/unshaded", true)
	var style := VisualShaderNodeStaticSwitch.new()
	style.feature_group = "STYLE"
	style.options = PackedStringArray(["RED", "GREEN", "BLUE", "EXTRA"])
	style.stage = 2
	style.port_type = VisualShaderNode.PORT_TYPE_VECTOR_3D
	style.set_input_port_default_value(0, Vector3.RIGHT)
	style.set_input_port_default_value(1, Vector3.UP)
	style.set_input_port_default_value(2, Vector3.BACK)
	var quality := VisualShaderNodeStaticSwitch.new()
	quality.policy = 1
	quality.feature_group = "WHITE"
	quality.port_type = VisualShaderNode.PORT_TYPE_VECTOR_3D
	quality.set_input_port_default_value(1, Vector3.ONE)
	var param := VisualShaderNodeVec3Parameter.new()
	param.parameter_name = "extra_color"
	var f := VisualShader.TYPE_FRAGMENT
	graph.add_node(f, style, Vector2(300, 100), 2)
	graph.add_node(f, quality, Vector2(600, 100), 3)
	graph.add_node(f, param, Vector2(0, 100), 4)
	assert(graph.connect_nodes(f, 4, 0, 2, 3) == OK)
	assert(graph.connect_nodes(f, 2, 0, 3, 0) == OK)
	assert(graph.connect_nodes(f, 3, 0, 0, 0) == OK)
	assert(graph.code.count("#pragma shader_feature_fragment STYLE") == 1)
	var result = graph.validate_shader_variants()
	assert(result.combinations == 8)
	assert(result.checked == 8 and result.failed.is_empty())
	for option in ["RED", "GREEN", "BLUE"]:
		var mat := ShaderMaterial.new()
		mat.shader = graph
		assert(mat.set_shader_feature("STYLE", option) == OK)
		var path := "user://static_switch_regression_%d.tres" % OS.get_process_id()
		assert(ResourceSaver.save(mat, path) == OK)
		var restored := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as ShaderMaterial
		assert(restored.get_shader_feature("STYLE") == option)
		assert(restored.shader.code == graph.code)
		assert(DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) == OK)
	var sample := ShaderMaterial.new()
	sample.shader = graph
	for choice in ["RED", "EXTRA"]:
		assert(sample.set_shader_feature("STYLE", choice) == OK)
		var visible = sample.get_property_list().any(func(p): return p.name == "shader_parameter/extra_color")
		assert(visible == (choice == "EXTRA"))
	# Both switches now use the same group. The parameter feeds both branches.
	quality.policy = 0
	quality.stage = 2
	quality.options = style.options
	quality.feature_group = "STYLE"
	assert(graph.connect_nodes(f, 4, 0, 3, 1) == OK)
	assert(graph.code.count("#pragma shader_feature_fragment STYLE") == 1)
	result = graph.validate_shader_variants()
	assert(result.checked == 4 and result.failed.is_empty())
	assert(sample.set_shader_feature("STYLE", "GREEN") == OK)
	assert(sample.get_property_list().any(func(p): return p.name == "shader_parameter/extra_color"))
	# Both switches would previously have generated A_B_C.
	sample.shader = null
	style.feature_group = "A_B"
	style.options = PackedStringArray(["C", "D", "E", "F"])
	quality.feature_group = "A"
	quality.options = PackedStringArray(["B_C", "D", "E", "F"])
	assert(graph.code.contains("#if feature(A_B, C)"))
	assert(graph.code.contains("#if feature(A, B_C)"))
	assert(not graph.code.contains("#ifdef A_B_C"))
	result = graph.validate_shader_variants()
	assert(result.checked == 16 and result.failed.is_empty())
	print("PASS static switch")
	quit()
