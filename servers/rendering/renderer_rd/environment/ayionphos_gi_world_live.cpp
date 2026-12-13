/**************************************************************************/
/*  ayionphos_gi_world_live.cpp                                           */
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

#include "ayionphos_gi_world_live.h"

#include "servers/rendering/renderer_rd/renderer_scene_render_rd.h"
#include "servers/rendering/renderer_rd/storage_rd/light_storage.h"
#include "servers/rendering/renderer_rd/storage_rd/material_storage.h"
#include "servers/rendering/renderer_rd/storage_rd/texture_storage.h"
#include "servers/rendering/renderer_rd/uniform_set_cache_rd.h"
#include "servers/rendering/rendering_server_globals.h"

using namespace RendererRD;

static _FORCE_INLINE_ void _wl_add_uniform(LocalVector<RD::Uniform> &r_uniforms, RD::UniformType p_type, uint32_t p_binding, RID p_id) {
	RD::Uniform u;
	u.uniform_type = p_type;
	u.binding = p_binding;
	u.append_id(p_id);
	r_uniforms.push_back(u);
}

void AyionphosGIWorldLive::init() {
}

void AyionphosGIWorldLive::_ensure_initialized() {
	if (initialized) {
		return;
	}
	initialized = true;
	native_light_storage = !RD::get_singleton()->has_feature(RD::SUPPORTS_SHAREABLE_TEXTURE_FORMATS);

	Vector<String> modes;
	modes.push_back("");
	String defines = native_light_storage ? "\n#define AY_NATIVE_LIGHT_STORAGE\n" : "";
	direct_light_shader.initialize(modes, defines);
	direct_light_version = direct_light_shader.version_create();
	direct_light_pipeline = RD::get_singleton()->compute_pipeline_create(direct_light_shader.version_get_shader(direct_light_version, 0));

	world_light_ubo = RD::get_singleton()->uniform_buffer_create(sizeof(WorldLightUBO));
	pos_lights_ssbo = RD::get_singleton()->storage_buffer_create(MAX_POS_LIGHTS * sizeof(PositionalLightGPU));
}

void AyionphosGIWorldLive::free() {
	if (!initialized) {
		return;
	}
	initialized = false;

	if (world_light_ubo.is_valid()) {
		RD::get_singleton()->free_rid(world_light_ubo);
		world_light_ubo = RID();
	}
	if (pos_lights_ssbo.is_valid()) {
		RD::get_singleton()->free_rid(pos_lights_ssbo);
		pos_lights_ssbo = RID();
	}
	direct_light_shader.version_free(direct_light_version);
}

void AyionphosGIWorldLive::update_direct_light(
		Ref<GI::SDFGI> p_sdfgi,
		const RenderDataRD *p_render_data,
		RID p_linear_sampler,
		RID p_point_sampler,
		const Color &p_fallback_sky_color,
		float p_sky_energy,
		float p_exposure_norm,
		float p_bounce_feedback,
		uint32_t p_frame_index) {
	if (p_sdfgi.is_null() || p_sdfgi->cascades.is_empty() || p_render_data == nullptr) {
		return;
	}
	_ensure_initialized();

	RD::get_singleton()->draw_command_begin_label("AyionphosGI WorldLive DirectLight");

	RendererRD::LightStorage *light_storage = RendererRD::LightStorage::get_singleton();
	RendererRD::TextureStorage *texture_storage = RendererRD::TextureStorage::get_singleton();
	UniformSetCacheRD *usc = UniformSetCacheRD::get_singleton();
	bool physical_units = RendererSceneRenderRD::get_singleton()->is_using_physical_light_units();

	uint32_t cascade_count = MIN(uint32_t(p_sdfgi->cascades.size()), MAX_CASCADES);
	float y_mult = p_sdfgi->y_mult;

	WorldLightUBO ubo = {};
	for (uint32_t c = 0; c < MAX_CASCADES; c++) {
		uint32_t src = MIN(c, cascade_count - 1);
		const GI::SDFGI::Cascade &cas = p_sdfgi->cascades[src];
		Vector3 pos = Vector3((Vector3i(1, 1, 1) * -int32_t(p_sdfgi->cascade_size >> 1) + cas.position)) * cas.cell_size;
		ubo.cascade_offset_tocell[c][0] = pos.x;
		ubo.cascade_offset_tocell[c][1] = pos.y;
		ubo.cascade_offset_tocell[c][2] = pos.z;
		ubo.cascade_offset_tocell[c][3] = 1.0f / cas.cell_size;
	}
	ubo.sky_color_energy[0] = p_fallback_sky_color.r;
	ubo.sky_color_energy[1] = p_fallback_sky_color.g;
	ubo.sky_color_energy[2] = p_fallback_sky_color.b;
	ubo.sky_color_energy[3] = p_sky_energy * p_exposure_norm;

	ubo.cascade_count = cascade_count;
	ubo.grid_size = float(p_sdfgi->cascade_size);
	ubo.y_mult = y_mult;
	ubo.bounce_feedback = CLAMP(p_bounce_feedback, 0.0f, 0.92f);
	ubo.frame_index = p_frame_index;

	// Collect Directional Lights (with real CSM world-to-shadow matrices) + Omni/Spot Lights
	uint32_t dir_count = 0;
	LocalVector<PositionalLightGPU> pos_lights;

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
			DirectionalLightGPU &dl = ubo.dir_lights[dir_count++];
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
			PositionalLightGPU pl = {};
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
		RD::get_singleton()->buffer_update(pos_lights_ssbo, 0, pos_lights.size() * sizeof(PositionalLightGPU), pos_lights.ptr());
	}

	for (uint32_t c = 0; c < cascade_count; c++) {
		RD::get_singleton()->buffer_copy(p_sdfgi->cascades[c].solid_cell_dispatch_buffer_storage, p_sdfgi->cascades[c].solid_cell_dispatch_buffer_call, 0, 0, sizeof(uint32_t) * 4);
	}

	RID shader = direct_light_shader.version_get_shader(direct_light_version, 0);
	RID default_3d_black = texture_storage->texture_rd_get_default(RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_3D_BLACK);
	RID sdf_ids[MAX_CASCADES];
	for (uint32_t c = 0; c < MAX_CASCADES; c++) {
		sdf_ids[c] = p_sdfgi->cascades[MIN(c, cascade_count - 1)].sdf_tex;
	}

	// Update outer -> inner cascade order so inner cascades immediately receive fresh multi-bounce light from coarser cascades!
	for (int ci = int(cascade_count) - 1; ci >= 0; ci--) {
		uint32_t c = uint32_t(ci);
		GI::SDFGI::Cascade &cas = p_sdfgi->cascades[c];

		bool has_bounce = (c + 1 < cascade_count);
		uint32_t bc = has_bounce ? (c + 1) : c;
		ubo.cascade_idx = c;
		ubo.has_bounce_source = has_bounce ? 1.0f : 0.0f;
		ubo.bounce_cascade_idx = bc;

		// Full update on dirty/initial frames, 2-frame interleaved amortization thereafter for smooth WebGPU performance
		if (cas.all_dynamic_lights_dirty || p_frame_index < 6u) {
			ubo.process_offset = 0;
			ubo.process_increment = 1;
		} else {
			ubo.process_offset = (p_frame_index + c) & 1u;
			ubo.process_increment = 2u;
		}
		cas.all_dynamic_lights_dirty = false;

		RD::get_singleton()->buffer_update(world_light_ubo, 0, sizeof(WorldLightUBO), &ubo);

		LocalVector<RD::Uniform> uniforms;
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, world_light_ubo);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, cas.solid_cell_dispatch_buffer_storage);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, cas.solid_cell_buffer);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, pos_lights_ssbo);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 4, sdf_ids[0]);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 5, sdf_ids[1]);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 6, sdf_ids[2]);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 7, dir_shadow_tex);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 8, has_bounce ? p_sdfgi->cascades[bc].light_tex : default_3d_black);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 9, has_bounce ? p_sdfgi->cascades[bc].light_aniso_0_tex : default_3d_black);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 10, has_bounce ? p_sdfgi->cascades[bc].light_aniso_1_tex : default_3d_black);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 11, p_linear_sampler);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 12, p_point_sampler);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 13, cas.light_data);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 14, cas.light_aniso_0_tex);
		_wl_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 15, cas.light_aniso_1_tex);

		RD::ComputeListID cl = RD::get_singleton()->compute_list_begin();
		RD::get_singleton()->compute_list_bind_compute_pipeline(cl, direct_light_pipeline);
		RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
		RD::get_singleton()->compute_list_dispatch_indirect(cl, cas.solid_cell_dispatch_buffer_call, 0);
		RD::get_singleton()->compute_list_end();
	}

	RD::get_singleton()->draw_command_end_label();
}
