// Godot VIEW points toward the eye and the image origin is top left.
vec2 glass_capture_uv(vec3 view_dir, vec3 view_normal) {
	vec3 axis = cross(view_dir, view_normal);
	return .5 + .5 * vec2(axis.y, axis.x);
}

// Preserve distant mip filtering while giving close reflections a finite penumbra.
vec3 glass_capture_sample(sampler2D capture_map, vec2 uv, float min_lod) {
	vec2 pixels = uv * vec2(textureSize(capture_map, 0));
	vec2 dx = dFdx(pixels);
	vec2 dy = dFdy(pixels);
	float lod = .5 * log2(max(1., max(dot(dx,dx),dot(dy,dy))));
	return textureLod(capture_map, uv, max(min_lod, lod)).rgb;
}
