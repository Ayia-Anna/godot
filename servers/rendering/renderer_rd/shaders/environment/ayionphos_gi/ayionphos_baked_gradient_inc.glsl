// Resolve each finite-difference tap in the virtual voxel grid, like the paged Lumen GDF.
// Adjacent atlas slots can contain unrelated bricks. A missing brick is outside the narrow band.
float ay_baked_sdf_gradient_tap(vec3 p_grid_pos) {
	ivec3 cell = ay_baked_grid_to_brick_cell(vol, p_grid_pos);
	uint brick = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, cell)];
	if (brick == AY_BAKED_INVALID_BRICK) {
		return 1.0;
	}
	vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, brick, p_grid_pos, cell);
	return textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw, 0.0).r;
}

vec3 ay_baked_sdf_gradient(vec3 p_grid_pos, float p_step) {
	vec3 x = vec3(p_step, 0.0, 0.0);
	vec3 y = vec3(0.0, p_step, 0.0);
	vec3 z = vec3(0.0, 0.0, p_step);
	return vec3(
			ay_baked_sdf_gradient_tap(p_grid_pos + x) - ay_baked_sdf_gradient_tap(p_grid_pos - x),
			ay_baked_sdf_gradient_tap(p_grid_pos + y) - ay_baked_sdf_gradient_tap(p_grid_pos - y),
			ay_baked_sdf_gradient_tap(p_grid_pos + z) - ay_baked_sdf_gradient_tap(p_grid_pos - z));
}
