shader_type spatial;
render_mode blend_mix, unshaded, depth_draw_never, cull_back;

uniform sampler2D backdrop : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D depth_map : hint_depth_texture, filter_nearest, repeat_disable;
uniform vec3 dye : source_color;
uniform float clarity : hint_range(0., 1.) = .46;
uniform float concentration : hint_range(0., 1.) = .5;

void fragment() {
	vec3 n = normalize(NORMAL);
	float nv = clamp(dot(n, VIEW), 0., 1.);
	float top = smoothstep(.4, .97, (mat3(INV_VIEW_MATRIX) * n).y);
	float side = cross(VIEW, n).y;
	float clear_water = 1. - smoothstep(.18, .5, concentration);
	// UVs measure distance in mm from the bottom and the crest of the meniscus.
	float rim = 1. - smoothstep(.05, .76, UV.y);
	float pool = exp(-pow(abs(UV.x - 2.5) / 2.8, 2.));
	float band = exp(-pow(abs(side - .69) * 3.6, 2.));
	float sky = 1. - smoothstep(.10, .64, nv);
	vec3 transmitted = dye * (.17 + .51 * band + .29 * pool);
	vec3 surface = mix(dye * .25, vec3(.44, .65, .77), .035 + .10 * sky + .15 * clear_water);
	ALBEDO = mix(transmitted, surface, top) + vec3(.29, .35, .39) * rim;
	ALPHA = clamp(concentration * (1. - .45 * top) + .045 * top + .38 * rim
		+ .06 * pool + .08 * sky, .0, .94);

	// Estimate relative path length from the chord through a round vessel.
	// Keep the dye's hue in shadow, and let background contrast survive in thin sections.
	float chord = mix(sqrt(max(.0,1.-side*side)), .72, top);
	vec3 attenuation = exp(-concentration * (.22+.96*chord) * (vec3(1.) - dye));
	vec3 ray = refract(-VIEW, n, 1. / 1.333);
	float span = mix(.012, .028, clear_water);
	vec4 clip = PROJECTION_MATRIX * vec4(VERTEX + ray * span * (1.+.8*top), 1.);
	vec2 uv = clip.xy / max(clip.w, .001) * .5 + .5;
	vec2 margin = min(uv, 1. - uv);
	float z = textureLod(depth_map, uv, 0.).r;
	vec4 hit = INV_PROJECTION_MATRIX * vec4(uv * 2. - 1., z, 1.);
	float valid = smoothstep(.0, .012, VERTEX.z - hit.z / max(hit.w, .00001));
	valid *= smoothstep(.0, .02, min(margin.x, margin.y));
	vec3 through = textureLod(backdrop, uv, 0.).rgb * attenuation;
	if (clear_water > .5) {
		vec3 reflected = vec3(.49, .68, .82) * (top * (.029 + .097 * sky * sky) + .021 * band);
		// A faint dye contribution stays visible against dark wood, even in thin tubes.
		vec3 tint = dye * max(concentration - .14, 0.) * (.20 + .22 * band + .07 * pool);
		ALBEDO = mix(ALBEDO, through * vec3(.85,.99,1.) + tint + reflected + vec3(.21)*rim, .97 * valid);
		ALPHA = mix(ALPHA, .81, valid);
	} else {
		float amount = clarity * valid * (1. - .75 * rim) * (1. - .39 * chord);
		ALBEDO = mix(ALBEDO, through + dye * (.155 + .21*band + .095*pool), amount);
		ALPHA *= 1. - amount * .36;
	}
}
