shader_type spatial;
uniform vec3 dye : source_color;
void fragment() {
	float top = smoothstep(.5, .98, (mat3(INV_VIEW_MATRIX) * NORMAL).y);
	float edge = pow(1. - clamp(dot(VIEW, NORMAL), 0., 1.), 3.);
	ALBEDO = dye * (.68 + .45 * top + edge);
	ROUGHNESS = mix(.28, .17, top);
	SPECULAR = .16;
}
