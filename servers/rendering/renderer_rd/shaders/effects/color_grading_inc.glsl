// Parameter layout is populated by Environment::_update_color_grading().
vec4 grading_param(int index) {
	return texelFetch(grading_parameters, ivec2(index, 0), 0);
}

vec3 vignette_multiplier(vec2 uv, float aspect) {
	vec4 lens = grading_param(19);
	if (lens.x <= 0.0) {
		return vec3(1.0);
	}
	vec4 shape = grading_param(20);
	vec4 edge = grading_param(21);
	// Lens space has positive Y pointing up.
	vec2 pos = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
	float weight;
	if (lens.y == 1.0) {
		pos *= min(vec2(1.0), vec2(1.0 / aspect, aspect));
		vec2 mask_uv = (pos * shape.zw - shape.xy) * 0.5 + 0.5;
		weight = mix(1.0, textureLod(vignette_texture, mask_uv, 0.0).r, lens.x);
	} else {
		// Normalize the corner distance to sqrt(2) for any height/width.
		pos *= vec2(1.0, aspect) * (sqrt(2.0) / sqrt(1.0 + aspect * aspect));
		if (lens.y == 2.0) {
			pos *= shape.zw;
		}
		pos = (pos - shape.xy) / max(lens.z, 0.001);
		if (lens.w > 0.0) {
			pos *= max(0.0, 1.0 - sqrt(2.0) * lens.w / max(length(pos), 1e-7));
		}
		if (lens.y == 0.0) {
			pos *= lens.x;
			float cos_squared = 1.0 / (1.0 + dot(pos, pos));
			weight = cos_squared * cos_squared;
		} else {
			weight = mix(1.0, pow(clamp(1.0 - dot(pos, pos), 0.0, 1.0), max(edge.a, 0.001)), lens.x);
		}
	}
	return mix(edge.rgb, vec3(1.0), weight);
}

vec3 grade_band(vec3 rgb, float luma, int base) {
	vec3 saturated = max(vec3(0.0), mix(vec3(luma), rgb, grading_param(base).rgb));
	vec3 contrast = grading_param(base + 1).rgb;
	// Define the zero-contrast limit, including black, without pow(0, 0).
	vec3 pivot = mix(saturated * (1.0 / 0.18), vec3(1.0), equal(contrast, vec3(0.0)));
	vec3 contrasted = pow(pivot, contrast) * 0.18;
	vec3 gamma = max(grading_param(base + 2).rgb, vec3(1e-6));
	return pow(contrasted, 1.0 / gamma) * grading_param(base + 3).rgb + grading_param(base + 4).rgb;
}

vec3 apply_color_grading(vec3 color, vec2 uv, float aspect) {
	color *= vignette_multiplier(uv, aspect);
	vec4 limits = grading_param(18);
	if (limits.w == 0.0) {
		return color;
	}

	// Linear sRGB D65 to ACEScg D60, including Bradford adaptation.
	const mat3 to_ap1 = mat3(
			vec3(0.6130974024, 0.0701937225, 0.0206155929),
			vec3(0.3395231462, 0.9163538791, 0.1095697729),
			vec3(0.0473794514, 0.0134523985, 0.8698146342));
	const mat3 from_ap1 = mat3(
			vec3(1.7050509927, -0.1302564175, -0.0240033568),
			vec3(-0.6217921207, 1.1408047366, -0.1289689761),
			vec3(-0.0832588720, -0.0105483191, 1.1529723329));
	mat3 balance = mat3(grading_param(15).rgb, grading_param(16).rgb, grading_param(17).rgb);
	vec3 ap1 = to_ap1 * (balance * color);
	float luma = dot(ap1, vec3(0.2722287168, 0.6740817658, 0.0536895174));
	float shadows = limits.x == 0.0 ? 0.0 : 1.0 - smoothstep(0.0, 1.0, luma / limits.x);
	float highlights = limits.z == limits.y ? step(limits.y, luma) : smoothstep(0.0, 1.0, (luma - limits.y) / (limits.z - limits.y));
	vec3 graded = grade_band(ap1, luma, 0) * shadows;
	graded += grade_band(ap1, luma, 5) * (1.0 - shadows - highlights);
	graded += grade_band(ap1, luma, 10) * highlights;
	return max(from_ap1 * graded, vec3(0.0));
}
