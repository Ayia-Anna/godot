shader_type spatial;
render_mode blend_mix, unshaded, depth_draw_never, cull_back;

uniform sampler2D matcap : source_color, filter_linear_mipmap, repeat_enable;
uniform vec3 dye : source_color;
uniform float density;
uniform float transmission_gain : hint_range(0., 2.) = 1.;
uniform float highlight : hint_range(0., 2.) = 1.;
uniform float distortion : hint_range(0., 1.) = .38;

#include "glass_capture.gdshaderinc"
uniform float highlight_softness : hint_range(0.,6.) = 3.8;
varying vec3 radial_view;
varying vec3 up_view;

void vertex() {
	vec3 radial = vec3(NORMAL.x, 0., NORMAL.z);
	radial_view = MODELVIEW_NORMAL_MATRIX * (radial / max(.0001, length(radial)));
	up_view = MODELVIEW_NORMAL_MATRIX[1];
}

void fragment() {
	vec3 n = normalize(NORMAL);
	// UV2 = (normalized shoulder height, radius change / height).
	// Evaluate the derivative of the lathe profile, independent of the ring spacing.
	if (UV2.y > 0. && UV2.x >= 0. && UV2.x <= 1.) {
		float q = UV2.x * 2. - 1.;
		float a = 1. - q*q;
		float b = 1. - q*q*q*q;
		float slope = UV2.y * mix(1.40625*b*b, 1.875*a*a, .24);
		n = normalize(radial_view + slope * up_view);
	}
	vec2 cap = glass_capture_uv(VIEW,n);
	// Angle and profile distances only modulate the refraction lookup.
	float side = 1. - clamp(dot(n,VIEW) * 2., 0., 1.);
	float foot = 1. - smoothstep(3.5,10.,UV.x);
	float lip = 1. - smoothstep(1.,5.5,UV.y);
	float thickness = max(side,max(.94*foot,.87*lip));
	vec3 reflection = glass_capture_sample(matcap,cap,highlight_softness) * highlight;
	vec3 bent = glass_capture_sample(matcap,cap + thickness * distortion,3.);
	vec3 base = mix(vec3(1.,.94,.84),dye,min(.58,density*2.5));
	vec3 transmission = mix(vec3(.13),bent,thickness) * base;
	ALBEDO = transmission * transmission_gain + reflection;
	ALPHA = clamp(max(max(reflection.r,thickness),density*.72),0.,1.);
}
