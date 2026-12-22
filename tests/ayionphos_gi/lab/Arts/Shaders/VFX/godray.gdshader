shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled;

uniform sampler2D scene_depth : hint_depth_texture, filter_nearest;
uniform sampler2D shaft_texture : repeat_enable, filter_linear_mipmap;
uniform sampler2D smoke_texture : repeat_enable, filter_linear_mipmap;
uniform vec4 tint : source_color = vec4(1.0);
uniform float intensity = 1.0;
uniform float contrast = 0.0;
uniform float convergence = 0.0;
uniform float cylindrical_exponent = 4.0;
uniform float fresnel_exponent = 0.175;
uniform float softness = 3.0;
uniform float camera_distance = 7.0;
uniform float camera_transition = 6.5;
uniform float midpoint = 0.5;
uniform float falloff = 1.15;
uniform float falloff_strength = 1.0;
uniform float streaks = 0.4;
uniform float frequency = 4.0;
uniform float shaft_length = 8.0;
uniform float smoke = 1.0;
uniform vec2 tiling = vec2(0.15, 0.75);
uniform vec2 speed = vec2(0.002, -0.014);
varying vec2 smoke_uv;

void vertex() {
	// UE ObjectPositionWS uses the bounds centre in centimetres.
	vec3 center = (MODEL_MATRIX * vec4(0.0, -0.5, 0.0, 1.0)).xyz;
	vec2 offset = vec2(-center.y, center.z) + center.x;
	offset -= trunc(offset);
	smoke_uv = (UV2 + offset) * tiling;
	VERTEX.xz *= 1.0 - UV.y * convergence;
}

float s_curve(float x, float power) {
	float lo = pow(clamp(x * 2.0, 0.0, 1.0), power);
	float hi = 1.0 - pow(clamp(2.0 - x * 2.0, 0.0, 1.0), power);
	return 0.5 * mix(lo, 1.0 + hi, min(hi * 500.0, 1.0));
}

void fragment() {
	vec2 uv = UV;
	uv.x = clamp((uv.x - 0.5) / max(1.0 - uv.y * convergence, 0.0001) + 0.5, 0.0, 1.0);
	vec2 shaft_uv = (uv + TIME * speed * 0.2) * vec2(frequency, 1.0 / shaft_length);
	float cut = (1.0 - texture(shaft_texture, shaft_uv).r) * streaks;
	float cylinder = 0.8 * pow(4.0 * uv.x * (1.0 - uv.x), cylindrical_exponent);
	float mask = clamp((cylinder - cut) / max(1.0 - cut, 0.0001), 0.0, 1.0);
	float cloud = texture(smoke_texture, smoke_uv + TIME * speed).r;
	float detail = pow(max(cloud, 0.00001), smoke * 4.0);
	float brightness = clamp(mask * detail * (1.0 + 2.0 * contrast) - contrast, 0.0, 1.0);

	float gradient = min(UV.y / (1.0 - midpoint), (1.0 - UV.y) / midpoint);
	float vertical = mix(1.0, s_curve(gradient, falloff), falloff_strength);
	float facing = 1.0 - pow(1.0 - clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0), fresnel_exponent);
	float z = textureLod(scene_depth, SCREEN_UV, 0.0).r;
	vec4 hit = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, z, 1.0);
	float fade = clamp((VERTEX.z - hit.z / max(hit.w, 0.000001)) / softness, 0.0, 1.0);
	float near_mask = clamp((camera_distance + VERTEX.z) / camera_transition, 0.0, 1.0);
	ALBEDO = brightness * tint.rgb * intensity;
	ALPHA = vertical * facing * pow(fade, 0.7) * (1.0 - pow(near_mask, 1.15));
}
