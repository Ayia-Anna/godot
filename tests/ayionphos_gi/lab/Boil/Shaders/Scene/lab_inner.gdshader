shader_type spatial;
render_mode blend_premul_alpha, unshaded, depth_draw_never, cull_back;

// Sample opaque scenery only on the inner wall, before the liquid and outer shell.
uniform sampler2D matcap : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D backdrop : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D scene_depth : hint_depth_texture, filter_nearest, repeat_disable;
uniform float bend_mm : hint_range(0., 24.) = 8.;

#include "glass_capture.gdshaderinc"

void fragment() {
	vec3 n = normalize(NORMAL);
	vec3 m = glass_capture_sample(matcap, glass_capture_uv(VIEW,n), 4.8);
	float ends = 1. - smoothstep(.8, 4.5, min(UV.x - 3., UV.y));
	float light = dot(m,vec3(.2126,.7152,.0722)) * mix(.26,.42,ends);

	// Approximate the curved wall with a short ray. Reject opaque foreground hits.
	vec3 ray = refract(-VIEW, n, 1. / 1.48);
	float travel = bend_mm * .001 * (1. + 1.25 * ends);
	vec4 clip = PROJECTION_MATRIX * vec4(VERTEX + travel * ray, 1.);
	vec2 sample_uv = .5 + .5 * clip.xy / max(.001, clip.w);
	vec2 margin = min(sample_uv, 1. - sample_uv);
	float z = textureLod(scene_depth, sample_uv, 0.).r;
	vec4 hit = INV_PROJECTION_MATRIX * vec4(sample_uv * 2. - 1., z, 1.);
	float visible = smoothstep(.0, .01, VERTEX.z - hit.z / max(hit.w, .00001));
	visible *= smoothstep(0., .012, min(margin.x, margin.y));
	float weight = visible * .84 * smoothstep(0., .5, bend_mm);
	vec3 background = textureLod(backdrop, sample_uv, 0.).rgb;
	float opacity = .13 * ends + .32 * light;
	ALBEDO = background * weight * (1. - opacity) + vec3(.88, .94, 1.) * (light * .54);
	ALPHA = opacity + weight * (1. - opacity);
}
