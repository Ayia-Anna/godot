shader_type spatial;
render_mode blend_premul_alpha, depth_draw_never, cull_back;

uniform sampler2D window_mask : hint_default_black, filter_linear_mipmap, repeat_disable;
uniform sampler2D frost_cap : hint_default_black, filter_linear_mipmap, repeat_disable;
uniform vec3 dye : source_color;
uniform float density;
uniform float tint_gain : hint_range(0., 2.) = 1.;
uniform float frost;
uniform bool liquid = false;

void fragment() {
	vec3 n = normalize(NORMAL);
	float nv = clamp(dot(n, VIEW), 0., 1.);
	float f = .042 + .90 * pow(1. - nv, 4.);
	// Keep the actual attic window aligned with the room.
	vec3 r = mat3(INV_VIEW_MATRIX) * reflect(-VIEW, n);
	vec3 p = (INV_VIEW_MATRIX * vec4(VERTEX, 1.)).xyz;
	float t = (-2.21 - p.z) / min(-.001, r.z);
	vec2 st = (p.xy + t * r.xy - vec2(0., 1.855)) / vec2(2.88, -2.4) + .5;
	float mask = texture(window_mask, st, 1. + frost * 5.).r * step(r.z, -.001)
		* step(0., t) * step(max(abs(st.x - .5), abs(st.y - .5)), .5);

	float a = 1. - exp(-density / max(.32, nv));
	if (liquid) {
		a *= .72;
	}
	ALBEDO = dye * a * (liquid ? .045 : .48);
	ROUGHNESS = .075 + frost;
	SPECULAR = liquid ? .22 : .48;
	vec3 fluid = dye * a * 10.;
	if (!liquid) {
		vec3 axis = cross(VIEW, n);
		vec3 blurred = texture(frost_cap, .5 + .5 * vec2(axis.y, axis.x), 3.).rgb;
		fluid += vec3(.96, .92, .83) * (dot(blurred, vec3(280., 166., 115.)) + 38.);
	}
	if (liquid) {
		// A shallow path through the meniscus and sides transmits more light.
		float meniscus = smoothstep(.6, .98, (INV_VIEW_MATRIX * vec4(n, 0.)).y);
		float band = exp(-pow(abs(nv - .55) * 5., 2.));
		// UV distances follow the rising meniscus and the recessed glass base.
		float level = 1. - smoothstep(.12, .85, UV.y);
		float pool = exp(-pow(abs(UV.x - 3.6) / 2.7, 2.));
		float shaft = smoothstep(-.7, .82, cross(VIEW, n).y);
		float caustic = pool * (.16 + shaft * .66) + level * .51;
		fluid = pow(dye, vec3(1.12)) * a * tint_gain * (255. + 710. * band * (.6 + .72 * shaft) + 52. * meniscus + 770. * caustic);
		fluid += vec3(1., .88, .70) * level * 106.;
		// Grazing views reflect more of the sky at the far side of the pool.
		float sky = 1. - smoothstep(.08, .45, nv);
		fluid += vec3(.78, .88, 1.) * meniscus * sky * sky * 175.;
		a *= 1. - .46 * meniscus;
	}
	EMISSION = vec3(1., .982, .945) * mask * (.09 + f) * (1. - frost) * (liquid ? 1400. : 10200.)
		+ fluid;
	ALPHA = clamp(a + (1. - a) * f, .02, .985);
	PREMUL_ALPHA_FACTOR = liquid ? .74 : .49;
}
