/**************************************************************************/
/*  ayionphos_gi_world_baked.cpp                                          */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/
/* Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md). */
/* Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.                  */
/*                                                                        */
/* Permission is hereby granted, free of charge, to any person obtaining  */
/* a copy of this software and associated documentation files (the        */
/* "Software"), to deal in the Software without restriction, including    */
/* without limitation the rights to use, copy, modify, merge, publish,    */
/* distribute, sublicense, and/or sell copies of the Software, and to     */
/* permit persons to whom the Software is furnished to do so, subject to  */
/* the following conditions:                                              */
/*                                                                        */
/* The above copyright notice and this permission notice shall be         */
/* included in all copies or substantial portions of the Software.        */
/*                                                                        */
/* THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,        */
/* EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF     */
/* MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. */
/* IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY   */
/* CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,   */
/* TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE      */
/* SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.                 */
/**************************************************************************/

#include "ayionphos_gi_world_baked.h"

#include <cfloat>

#include "servers/rendering/renderer_rd/renderer_scene_render_rd.h"
#include "servers/rendering/renderer_rd/storage_rd/light_storage.h"
#include "servers/rendering/renderer_rd/storage_rd/material_storage.h"
#include "servers/rendering/renderer_rd/storage_rd/texture_storage.h"
#include "servers/rendering/renderer_rd/uniform_set_cache_rd.h"
#include "servers/rendering/rendering_server_globals.h"

using namespace RendererRD;

static _FORCE_INLINE_ void _wb_free_rid(RID &r_rid) {
	if (r_rid.is_valid()) {
		RD::get_singleton()->free_rid(r_rid);
		r_rid = RID();
	}
}

static _FORCE_INLINE_ void _wb_add_uniform(LocalVector<RD::Uniform> &r_uniforms, RD::UniformType p_type, uint32_t p_binding, RID p_id) {
	RD::Uniform u;
	u.uniform_type = p_type;
	u.binding = p_binding;
	u.append_id(p_id);
	r_uniforms.push_back(u);
}

void AyionphosGIWorldBaked::BakedVolume::free_gpu_data() {
	_wb_free_rid(volume_ubo);
	_wb_free_rid(indirection_buf);
	_wb_free_rid(surface_voxels_buf);
	_wb_free_rid(coarse_sdf_tex);
	_wb_free_rid(sdf_atlas_tex);
	_wb_free_rid(light_atlas_tex);
	_wb_free_rid(aniso0_atlas_tex);
	_wb_free_rid(aniso1_atlas_tex);
	has_data = false;
	surface_voxel_count = 0;
}

void AyionphosGIWorldBaked::init(bool p_use_octmap_array) {
	use_octmap_array = p_use_octmap_array;
}

void AyionphosGIWorldBaked::_ensure_initialized() {
	if (initialized) {
		return;
	}
	initialized = true;

	Vector<String> modes;
	modes.push_back("");
	String defines = use_octmap_array ? "\n#define USE_RADIANCE_OCTMAP_ARRAY\n" : "";
	direct_light_shader.initialize(modes, defines);
	direct_light_version = direct_light_shader.version_create();
	direct_light_pipeline = RD::get_singleton()->compute_pipeline_create(direct_light_shader.version_get_shader(direct_light_version, 0));

	baked_light_ubo = RD::get_singleton()->uniform_buffer_create(sizeof(BakedLightUBO));
	pos_lights_ssbo = RD::get_singleton()->storage_buffer_create(MAX_POS_LIGHTS * sizeof(AyionphosGIWorldLive::PositionalLightGPU));
}

void AyionphosGIWorldBaked::free() {
	for (uint32_t i = 0; i < volume_rids.size(); i++) {
		BakedVolume *v = volume_owner.get_or_null(volume_rids[i]);
		if (v) {
			v->free_gpu_data();
			volume_owner.free(volume_rids[i]);
		}
	}
	volume_rids.clear();

	if (!initialized) {
		return;
	}
	initialized = false;

	_wb_free_rid(baked_light_ubo);
	_wb_free_rid(pos_lights_ssbo);
	direct_light_shader.version_free(direct_light_version);
}

RID AyionphosGIWorldBaked::volume_create() {
	RID rid = volume_owner.make_rid(BakedVolume());
	volume_rids.push_back(rid);
	return rid;
}

void AyionphosGIWorldBaked::volume_allocate_data(
		RID p_volume,
		const AABB &p_local_bounds,
		const Vector3i &p_grid_size,
		const Vector3i &p_brick_grid_size,
		const Vector3i &p_atlas_bricks,
		float p_voxel_size,
		const PackedByteArray &p_indirection_data,
		const PackedByteArray &p_coarse_sdf_data,
		const PackedByteArray &p_sdf_atlas_data,
		const PackedByteArray &p_surface_voxels_data) {
	BakedVolume *vol = volume_owner.get_or_null(p_volume);
	ERR_FAIL_NULL(vol);

	vol->free_gpu_data();

	if (p_grid_size.x <= 0 || p_grid_size.y <= 0 || p_grid_size.z <= 0 ||
			p_brick_grid_size.x <= 0 || p_brick_grid_size.y <= 0 || p_brick_grid_size.z <= 0 ||
			p_atlas_bricks.x <= 0 || p_atlas_bricks.y <= 0 || p_atlas_bricks.z <= 0 ||
			p_indirection_data.is_empty() || p_coarse_sdf_data.is_empty() ||
			p_sdf_atlas_data.is_empty() || p_surface_voxels_data.is_empty()) {
		return;
	}

	uint32_t atlas_w = uint32_t(p_atlas_bricks.x) * BRICK_STRIDE;
	uint32_t atlas_h = uint32_t(p_atlas_bricks.y) * BRICK_STRIDE;
	uint32_t atlas_d = uint32_t(p_atlas_bricks.z) * BRICK_STRIDE;

	uint32_t expected_coarse = uint32_t(p_brick_grid_size.x) * uint32_t(p_brick_grid_size.y) * uint32_t(p_brick_grid_size.z);
	uint32_t expected_sdf = atlas_w * atlas_h * atlas_d;
	ERR_FAIL_COND(uint32_t(p_coarse_sdf_data.size()) < expected_coarse);
	ERR_FAIL_COND(uint32_t(p_sdf_atlas_data.size()) < expected_sdf);
	ERR_FAIL_COND(p_surface_voxels_data.size() < 48);

	vol->local_bounds = p_local_bounds;
	vol->grid_size = p_grid_size;
	vol->brick_grid_size = p_brick_grid_size;
	vol->atlas_bricks = p_atlas_bricks;
	vol->voxel_size = MAX(p_voxel_size, 0.01f);
	vol->surface_voxel_count = uint32_t(p_surface_voxels_data.size()) / 48u;

	vol->volume_ubo = RD::get_singleton()->uniform_buffer_create(sizeof(BakedVolumeUBO));
	vol->indirection_buf = RD::get_singleton()->storage_buffer_create(p_indirection_data.size(), p_indirection_data);
	vol->surface_voxels_buf = RD::get_singleton()->storage_buffer_create(p_surface_voxels_data.size(), p_surface_voxels_data);

	// Coarse Brick-Grid SDF (R8_UNORM 3D texture)
	{
		RD::TextureFormat tf;
		tf.texture_type = RD::TEXTURE_TYPE_3D;
		tf.format = RD::DATA_FORMAT_R8_UNORM;
		tf.width = uint32_t(p_brick_grid_size.x);
		tf.height = uint32_t(p_brick_grid_size.y);
		tf.depth = uint32_t(p_brick_grid_size.z);
		tf.mipmaps = 1;
		tf.usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_CAN_UPDATE_BIT;
		Vector<Vector<uint8_t>> data;
		data.push_back(p_coarse_sdf_data);
		vol->coarse_sdf_tex = RD::get_singleton()->texture_create(tf, RD::TextureView(), data);
	}

	// Fine Narrow-Band SDF Brick Atlas (R8_UNORM 3D texture, 5x5x5 per brick)
	{
		RD::TextureFormat tf;
		tf.texture_type = RD::TEXTURE_TYPE_3D;
		tf.format = RD::DATA_FORMAT_R8_UNORM;
		tf.width = atlas_w;
		tf.height = atlas_h;
		tf.depth = atlas_d;
		tf.mipmaps = 1;
		tf.usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_CAN_UPDATE_BIT;
		Vector<Vector<uint8_t>> data;
		data.push_back(p_sdf_atlas_data);
		vol->sdf_atlas_tex = RD::get_singleton()->texture_create(tf, RD::TextureView(), data);
	}

	// Runtime-lit 6-Direction Anisotropic Radiance Atlases (RGBA16F + RGBA8 + RG8)
	{
		RD::TextureFormat tf;
		tf.texture_type = RD::TEXTURE_TYPE_3D;
		tf.width = atlas_w;
		tf.height = atlas_h;
		tf.depth = atlas_d;
		tf.mipmaps = 1;
		tf.usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT | RD::TEXTURE_USAGE_CAN_COPY_TO_BIT;

		tf.format = RD::DATA_FORMAT_R16G16B16A16_SFLOAT;
		vol->light_atlas_tex = RD::get_singleton()->texture_create(tf, RD::TextureView());
		RD::get_singleton()->texture_clear(vol->light_atlas_tex, Color(0, 0, 0, 0), 0, 1, 0, 1);

		tf.format = RD::DATA_FORMAT_R8G8B8A8_UNORM;
		vol->aniso0_atlas_tex = RD::get_singleton()->texture_create(tf, RD::TextureView());
		RD::get_singleton()->texture_clear(vol->aniso0_atlas_tex, Color(0, 0, 0, 0), 0, 1, 0, 1);

		tf.format = RD::DATA_FORMAT_R8G8_UNORM;
		vol->aniso1_atlas_tex = RD::get_singleton()->texture_create(tf, RD::TextureView());
		RD::get_singleton()->texture_clear(vol->aniso1_atlas_tex, Color(0, 0, 0, 0), 0, 1, 0, 1);
	}

	vol->has_data = true;
	vol->lights_dirty = true;
}

void AyionphosGIWorldBaked::volume_set_transform(RID p_volume, const Transform3D &p_transform) {
	BakedVolume *vol = volume_owner.get_or_null(p_volume);
	ERR_FAIL_NULL(vol);
	vol->transform = p_transform;
	vol->lights_dirty = true;
}

void AyionphosGIWorldBaked::volume_set_enabled(RID p_volume, bool p_enabled) {
	BakedVolume *vol = volume_owner.get_or_null(p_volume);
	ERR_FAIL_NULL(vol);
	vol->enabled = p_enabled;
	if (p_enabled) {
		vol->lights_dirty = true;
	}
}

void AyionphosGIWorldBaked::volume_free(RID p_volume) {
	BakedVolume *vol = volume_owner.get_or_null(p_volume);
	if (!vol) {
		return;
	}
	vol->free_gpu_data();
	volume_owner.free(p_volume);
	volume_rids.erase(p_volume);
}

AyionphosGIWorldBaked::BakedVolume *AyionphosGIWorldBaked::select_active_volume(const Vector3 &p_cam_pos) {
	BakedVolume *best = nullptr;
	float best_dist_sq = FLT_MAX;

	for (uint32_t i = 0; i < volume_rids.size(); i++) {
		BakedVolume *v = volume_owner.get_or_null(volume_rids[i]);
		if (!v || !v->enabled || !v->has_data || v->surface_voxel_count == 0) {
			continue;
		}
		Vector3 local_cam = v->transform.affine_inverse().xform(p_cam_pos);
		if (v->local_bounds.has_point(local_cam)) {
			return v;
		}
		Vector3 clamped = local_cam.clamp(v->local_bounds.position, v->local_bounds.position + v->local_bounds.size);
		float d2 = local_cam.distance_squared_to(clamped);
		if (d2 < best_dist_sq) {
			best_dist_sq = d2;
			best = v;
		}
	}
	return best;
}

void AyionphosGIWorldBaked::_fill_volume_ubo(const BakedVolume &p_vol, BakedVolumeUBO &r_ubo) const {
	Transform3D world_to_vol = p_vol.transform.affine_inverse();
	MaterialStorage::store_transform(world_to_vol, r_ubo.world_to_volume);
	MaterialStorage::store_transform(p_vol.transform, r_ubo.volume_to_world);

	Vector3 bmin = p_vol.local_bounds.position;
	Vector3 bmax = p_vol.local_bounds.position + p_vol.local_bounds.size;
	r_ubo.local_min_voxel[0] = bmin.x;
	r_ubo.local_min_voxel[1] = bmin.y;
	r_ubo.local_min_voxel[2] = bmin.z;
	r_ubo.local_min_voxel[3] = p_vol.voxel_size;

	r_ubo.local_max_inv_voxel[0] = bmax.x;
	r_ubo.local_max_inv_voxel[1] = bmax.y;
	r_ubo.local_max_inv_voxel[2] = bmax.z;
	r_ubo.local_max_inv_voxel[3] = 1.0f / MAX(p_vol.voxel_size, 1e-4f);

	r_ubo.grid_size[0] = p_vol.grid_size.x;
	r_ubo.grid_size[1] = p_vol.grid_size.y;
	r_ubo.grid_size[2] = p_vol.grid_size.z;
	r_ubo.grid_size[3] = int32_t(p_vol.surface_voxel_count);

	r_ubo.brick_grid_size[0] = p_vol.brick_grid_size.x;
	r_ubo.brick_grid_size[1] = p_vol.brick_grid_size.y;
	r_ubo.brick_grid_size[2] = p_vol.brick_grid_size.z;
	r_ubo.brick_grid_size[3] = (p_vol.enabled && p_vol.has_data) ? 1 : 0;

	r_ubo.atlas_bricks[0] = p_vol.atlas_bricks.x;
	r_ubo.atlas_bricks[1] = p_vol.atlas_bricks.y;
	r_ubo.atlas_bricks[2] = p_vol.atlas_bricks.z;
	r_ubo.atlas_bricks[3] = p_vol.atlas_bricks.x * p_vol.atlas_bricks.y * p_vol.atlas_bricks.z;

	r_ubo.inv_atlas_texels[0] = 1.0f / float(MAX(p_vol.atlas_bricks.x * int(BRICK_STRIDE), 1));
	r_ubo.inv_atlas_texels[1] = 1.0f / float(MAX(p_vol.atlas_bricks.y * int(BRICK_STRIDE), 1));
	r_ubo.inv_atlas_texels[2] = 1.0f / float(MAX(p_vol.atlas_bricks.z * int(BRICK_STRIDE), 1));
	r_ubo.inv_atlas_texels[3] = 1.0f / 32.0f;
}

void AyionphosGIWorldBaked::update_direct_light(
		BakedVolume *p_vol,
		const RenderDataRD *p_render_data,
		RID p_rc_ubo,
		RID p_rc_indirection_buf,
		RID p_rc_radiance_atlas,
		RID p_sky_tex,
		bool p_has_sky_radiance,
		RID p_linear_sampler,
		RID p_linear_mipmap_sampler,
		RID p_point_sampler,
		const Color &p_fallback_sky_color,
		float p_sky_energy,
		float p_exposure_norm,
		float p_bounce_feedback,
		uint32_t p_frame_index) {
	if (!p_vol || !p_vol->has_data || p_vol->surface_voxel_count == 0 || p_render_data == nullptr) {
		return;
	}
	_ensure_initialized();

	RD::get_singleton()->draw_command_begin_label("AyionphosGI WorldBaked DirectLight");

	RendererRD::LightStorage *light_storage = RendererRD::LightStorage::get_singleton();
	RendererRD::TextureStorage *texture_storage = RendererRD::TextureStorage::get_singleton();
	UniformSetCacheRD *usc = UniformSetCacheRD::get_singleton();
	bool physical_units = RendererSceneRenderRD::get_singleton()->is_using_physical_light_units();

	BakedLightUBO ubo = {};
	_fill_volume_ubo(*p_vol, ubo.vol);
	RD::get_singleton()->buffer_update(p_vol->volume_ubo, 0, sizeof(BakedVolumeUBO), &ubo.vol);

	ubo.sky_color_energy[0] = p_fallback_sky_color.r;
	ubo.sky_color_energy[1] = p_fallback_sky_color.g;
	ubo.sky_color_energy[2] = p_fallback_sky_color.b;
	ubo.sky_color_energy[3] = p_sky_energy * p_exposure_norm;
	ubo.bounce_feedback = CLAMP(p_bounce_feedback, 0.0f, 0.88f);
	ubo.frame_index = p_frame_index;
	ubo.has_sky_radiance = p_has_sky_radiance ? 1u : 0u;

	uint32_t dir_count = 0;
	LocalVector<AyionphosGIWorldLive::PositionalLightGPU> pos_lights;

	RID dir_shadow_tex = light_storage->directional_shadow_get_texture();
	float dir_shadow_texel = (light_storage->directional_shadow_get_size() > 0) ? (1.0f / float(light_storage->directional_shadow_get_size())) : (1.0f / 2048.0f);
	bool has_valid_dir_shadow_tex = dir_shadow_tex.is_valid();
	if (!has_valid_dir_shadow_tex) {
		dir_shadow_tex = texture_storage->texture_rd_get_default(RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_BLACK);
	}

	auto process_light_instance = [&](RID p_li) {
		if (!light_storage->owns_light_instance(p_li)) {
			return;
		}
		RID base = light_storage->light_instance_get_base_light(p_li);
		if (!base.is_valid()) {
			return;
		}
		if (RSG::light_storage->light_get_bake_mode(base) == RSE::LIGHT_BAKE_DISABLED) {
			return;
		}
		if (light_storage->light_is_negative(base)) {
			return;
		}

		RSE::LightType ltype = RSG::light_storage->light_get_type(base);
		float energy = RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_ENERGY) * RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_INDIRECT_ENERGY);
		if (energy <= 1e-5f) {
			return;
		}
		if (physical_units) {
			energy *= RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_INTENSITY);
		}
		energy *= p_exposure_norm;
		Color col = RSG::light_storage->light_get_color(base).srgb_to_linear();
		Transform3D lxf = light_storage->light_instance_get_base_transform(p_li);

		if (ltype == RSE::LIGHT_DIRECTIONAL) {
			if (dir_count >= MAX_DIR_LIGHTS) {
				return;
			}
			AyionphosGIWorldLive::DirectionalLightGPU &dl = ubo.dir_lights[dir_count++];
			Vector3 shine_dir = (-lxf.basis.get_column(2)).normalized();
			dl.dir_energy[0] = shine_dir.x;
			dl.dir_energy[1] = shine_dir.y;
			dl.dir_energy[2] = shine_dir.z;
			dl.dir_energy[3] = energy;

			dl.color_shadow[0] = col.r;
			dl.color_shadow[1] = col.g;
			dl.color_shadow[2] = col.b;
			bool has_shadow = RSG::light_storage->light_has_shadow(base) && has_valid_dir_shadow_tex;
			dl.color_shadow[3] = has_shadow ? 1.0f : 0.0f;

			if (has_shadow) {
				RSE::LightDirectionalShadowMode smode = light_storage->light_directional_get_shadow_mode(base);
				int split_count = (smode == RSE::LIGHT_DIRECTIONAL_SHADOW_ORTHOGONAL) ? 1 : ((smode == RSE::LIGHT_DIRECTIONAL_SHADOW_PARALLEL_2_SPLITS) ? 2 : 4);
				float opacity = RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_SHADOW_OPACITY);
				dl.split_info[0] = float(split_count);
				dl.split_info[1] = opacity;
				dl.split_info[2] = dir_shadow_texel;
				dl.split_info[3] = 0.0f;

				float base_bias = RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_SHADOW_BIAS) / 100.0f;
				for (int s = 0; s < split_count; s++) {
					Rect2 atlas_rect = light_storage->light_instance_get_directional_shadow_atlas_rect(p_li, s);
					Projection shadow_cam = light_storage->light_instance_get_shadow_camera(p_li, s);
					Transform3D shadow_xf = light_storage->light_instance_get_shadow_transform(p_li, s);

					Projection correction;
					correction.set_depth_correction(false, true, false);
					Projection bias_mtx;
					bias_mtx.set_light_bias();
					Projection rect_mtx;
					rect_mtx.set_light_atlas_rect(atlas_rect);

					Projection world_to_shadow = rect_mtx * bias_mtx * (correction * shadow_cam) * Projection(shadow_xf.affine_inverse());
					MaterialStorage::store_camera(world_to_shadow, dl.world_to_shadow[s]);

					dl.atlas_rect[s][0] = atlas_rect.position.x;
					dl.atlas_rect[s][1] = atlas_rect.position.y;
					dl.atlas_rect[s][2] = atlas_rect.size.x;
					dl.atlas_rect[s][3] = atlas_rect.size.y;

					float bscale = light_storage->light_instance_get_shadow_bias_scale(p_li, s);
					dl.shadow_biases[s] = MAX(base_bias * bscale, 0.0008f);
				}
			}
		} else if (ltype == RSE::LIGHT_OMNI || ltype == RSE::LIGHT_SPOT) {
			if (pos_lights.size() >= MAX_POS_LIGHTS) {
				return;
			}
			float radius = RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_RANGE);
			if (radius <= 1e-4f) {
				return;
			}
			if (physical_units) {
				energy *= (ltype == RSE::LIGHT_OMNI) ? (1.0f / (float(Math::PI) * 4.0f)) : (1.0f / float(Math::PI));
			}
			AyionphosGIWorldLive::PositionalLightGPU pl = {};
			pl.pos_radius[0] = lxf.origin.x;
			pl.pos_radius[1] = lxf.origin.y;
			pl.pos_radius[2] = lxf.origin.z;
			pl.pos_radius[3] = 1.0f / radius;

			pl.color_energy[0] = col.r;
			pl.color_energy[1] = col.g;
			pl.color_energy[2] = col.b;
			pl.color_energy[3] = energy;

			Vector3 sdir = (-lxf.basis.get_column(2)).normalized();
			pl.dir_attenuation[0] = sdir.x;
			pl.dir_attenuation[1] = sdir.y;
			pl.dir_attenuation[2] = sdir.z;
			pl.dir_attenuation[3] = RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_ATTENUATION);

			pl.spot_info[0] = (ltype == RSE::LIGHT_OMNI) ? 1.0f : 2.0f;
			pl.spot_info[1] = Math::cos(Math::deg_to_rad(RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_SPOT_ANGLE)));
			pl.spot_info[2] = 1.0f / MAX(RSG::light_storage->light_get_param(base, RSE::LIGHT_PARAM_SPOT_ATTENUATION), 1e-4f);
			pl.spot_info[3] = RSG::light_storage->light_has_shadow(base) ? 1.0f : 0.0f;
			pos_lights.push_back(pl);
		}
	};

	if (p_render_data->lights != nullptr) {
		for (uint32_t i = 0; i < p_render_data->lights->size(); i++) {
			process_light_instance((*p_render_data->lights)[i]);
		}
	}

	ubo.directional_count = dir_count;
	ubo.positional_count = pos_lights.size();
	if (!pos_lights.is_empty()) {
		RD::get_singleton()->buffer_update(pos_lights_ssbo, 0, pos_lights.size() * sizeof(AyionphosGIWorldLive::PositionalLightGPU), pos_lights.ptr());
	}

	// Full update on dirty/initial frames, 2-frame interleaved amortization thereafter
	if (p_vol->lights_dirty || p_frame_index < 6u) {
		ubo.process_offset = 0;
		ubo.process_increment = 1;
	} else {
		ubo.process_offset = p_frame_index & 1u;
		ubo.process_increment = 2u;
	}
	p_vol->lights_dirty = false;

	RD::get_singleton()->buffer_update(baked_light_ubo, 0, sizeof(BakedLightUBO), &ubo);

	uint32_t work_voxels = (p_vol->surface_voxel_count + ubo.process_increment - 1u) / ubo.process_increment;
	uint32_t groups = (work_voxels + 63u) / 64u;
	if (groups > 0) {
		RID shader = direct_light_shader.version_get_shader(direct_light_version, 0);
		LocalVector<RD::Uniform> u;
		_wb_add_uniform(u, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, baked_light_ubo);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, p_vol->surface_voxels_buf);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, p_vol->indirection_buf);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, pos_lights_ssbo);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 4, p_rc_ubo);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 5, p_rc_indirection_buf);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_TEXTURE, 6, p_vol->coarse_sdf_tex);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_TEXTURE, 7, p_vol->sdf_atlas_tex);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_TEXTURE, 8, dir_shadow_tex);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_TEXTURE, 9, p_rc_radiance_atlas);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_TEXTURE, 10, p_sky_tex);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_SAMPLER, 11, p_linear_sampler);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_SAMPLER, 12, p_linear_mipmap_sampler);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_SAMPLER, 13, p_point_sampler);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_IMAGE, 14, p_vol->light_atlas_tex);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_IMAGE, 15, p_vol->aniso0_atlas_tex);
		_wb_add_uniform(u, RD::UNIFORM_TYPE_IMAGE, 16, p_vol->aniso1_atlas_tex);

		RD::ComputeListID cl = RD::get_singleton()->compute_list_begin();
		RD::get_singleton()->compute_list_bind_compute_pipeline(cl, direct_light_pipeline);
		RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, u), 0);
		RD::get_singleton()->compute_list_dispatch(cl, groups, 1, 1);
		RD::get_singleton()->compute_list_end();
	}

	RD::get_singleton()->draw_command_end_label();
}
