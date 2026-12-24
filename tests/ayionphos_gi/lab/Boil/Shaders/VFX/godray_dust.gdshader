shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;
uniform vec2 near_fade = vec2(1.5, 1.0);
uniform vec2 far_fade = vec2(20.0, 12.0);
varying float visibility;

void vertex() {
	float d = length(MODELVIEW_MATRIX[3].xyz);
	visibility = (1.0 - clamp((near_fade.x - d) / near_fade.y, 0.0, 1.0))
		* clamp((far_fade.x - d) / far_fade.y, 0.0, 1.0);
	VERTEX = MODELVIEW_MATRIX[3].xyz + VERTEX * length(MODEL_MATRIX[0].xyz);
	MODELVIEW_MATRIX = mat4(1.0);
}

void fragment() {
	float density = 1.5 * max(1.0 - length(UV * 2.0 - 1.0), 0.0);
	ALBEDO = COLOR.rgb * (1.0 - exp(-density * density));
	ALPHA = COLOR.a * visibility;
}
