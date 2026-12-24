shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

uniform sampler2D scene_depth : hint_depth_texture, filter_nearest, repeat_disable;

void fragment() {
	// Fade out beyond the shelf and wherever there is no supporting surface.
	float z = textureLod(scene_depth, SCREEN_UV, 0.).r;
	vec4 hit = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2. - 1., z, 1.);
	vec3 delta = hit.xyz / max(.00001, hit.w) - VERTEX;
	float support = 1. - smoothstep(.002, .007, abs(dot(delta, NORMAL)));
	float r = length(UV);
	float ring = exp(-pow(abs(r - .92) * 9., 2.));
	float shade = 1. - smoothstep(.79, 1.48, r);
	ALBEDO = vec3(.006, .003, .001);
	ALPHA = support * (.45 * shade + .32 * ring);
}
