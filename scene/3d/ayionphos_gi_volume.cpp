/**************************************************************************/
/*  ayionphos_gi_volume.cpp                                               */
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

#include "ayionphos_gi_volume.h"

#include "core/io/compression.h"
#include "core/io/image.h"
#include "core/math/triangle_mesh.h"
#include "core/object/callable_mp.h"
#include "core/object/class_db.h"
#include "core/os/os.h"
#include "scene/3d/mesh_instance_3d.h"
#include "scene/3d/multimesh_instance_3d.h"
#include "scene/resources/material.h"
#include "scene/resources/mesh.h"
#include "scene/resources/texture.h"
#include "servers/rendering/rendering_server.h"

#include <cmath>
#include <cstring>

// ============================================================================
// Compression & Encoding Helpers
// ============================================================================

static PackedByteArray _compress_bytes(const PackedByteArray &p_src) {
	if (p_src.is_empty()) {
		return PackedByteArray();
	}
	PackedByteArray dst;
	int64_t max_sz = Compression::get_max_compressed_buffer_size(p_src.size(), Compression::MODE_ZSTD);
	dst.resize(max_sz);
	int64_t out_sz = Compression::compress(dst.ptrw(), p_src.ptr(), p_src.size(), Compression::MODE_ZSTD);
	if (out_sz <= 0) {
		return PackedByteArray();
	}
	dst.resize(out_sz);
	return dst;
}

static PackedByteArray _decompress_bytes(const PackedByteArray &p_src, int64_t p_uncompressed_size) {
	if (p_src.is_empty() || p_uncompressed_size <= 0) {
		return PackedByteArray();
	}
	PackedByteArray dst;
	dst.resize(p_uncompressed_size);
	int64_t out_sz = Compression::decompress(dst.ptrw(), p_uncompressed_size, p_src.ptr(), p_src.size(), Compression::MODE_ZSTD);
	if (out_sz != p_uncompressed_size) {
		return PackedByteArray();
	}
	return dst;
}

static _FORCE_INLINE_ uint32_t _pack_xyz10(int x, int y, int z) {
	return (uint32_t(x) & 0x3FFu) | ((uint32_t(y) & 0x3FFu) << 10u) | ((uint32_t(z) & 0x3FFu) << 20u);
}

static _FORCE_INLINE_ uint32_t _pack_rgb8(float r, float g, float b) {
	uint32_t ur = uint32_t(CLAMP(r * 255.0f + 0.5f, 0.0f, 255.0f));
	uint32_t ug = uint32_t(CLAMP(g * 255.0f + 0.5f, 0.0f, 255.0f));
	uint32_t ub = uint32_t(CLAMP(b * 255.0f + 0.5f, 0.0f, 255.0f));
	return ur | (ug << 8u) | (ub << 16u);
}

static uint32_t _encode_rgbe9995(float r, float g, float b) {
	const float pow2to9 = 512.0f;
	const float B = 15.0f;
	const float N = 9.0f;

	float cr = CLAMP(r, 0.0f, 65408.0f);
	float cg = CLAMP(g, 0.0f, 65408.0f);
	float cb = CLAMP(b, 0.0f, 65408.0f);
	float cmax = MAX(cr, MAX(cg, cb));
	if (cmax <= 1e-7f) {
		return 0u;
	}

	float expp = MAX(-B - 1.0f, std::floor(std::log2(cmax))) + 1.0f + B;
	float smax = std::floor((cmax / std::exp2(expp - B - N)) + 0.5f);
	float exps = (0.0f <= smax && smax < pow2to9) ? expp : (expp + 1.0f);

	float denom = std::exp2(exps - B - N);
	uint32_t sr = uint32_t(std::floor((cr / denom) + 0.5f)) & 0x1FFu;
	uint32_t sg = uint32_t(std::floor((cg / denom) + 0.5f)) & 0x1FFu;
	uint32_t sb = uint32_t(std::floor((cb / denom) + 0.5f)) & 0x1FFu;
	uint32_t se = uint32_t(exps) & 0x1Fu;
	return sr | (sg << 9u) | (sb << 18u) | (se << 27u);
}

// ============================================================================
// Exact O(N) 1D/3D Felzenszwalb-Huttenlocher Squared Euclidean Distance Transform
// ============================================================================

static void _edt_1d(const float *p_f, float *r_d, int p_n, int *p_v, float *p_z) {
	constexpr float INF = 1e12f;
	int k = 0;
	p_v[0] = 0;
	p_z[0] = -INF;
	p_z[1] = INF;

	for (int q = 1; q < p_n; q++) {
		float fq = p_f[q];
		if (fq >= INF * 0.5f) {
			continue;
		}
		float s = ((fq + float(q * q)) - (p_f[p_v[k]] + float(p_v[k] * p_v[k]))) / float(2 * q - 2 * p_v[k]);
		while (s <= p_z[k]) {
			k--;
			s = ((fq + float(q * q)) - (p_f[p_v[k]] + float(p_v[k] * p_v[k]))) / float(2 * q - 2 * p_v[k]);
		}
		k++;
		p_v[k] = q;
		p_z[k] = s;
		p_z[k + 1] = INF;
	}

	k = 0;
	for (int q = 0; q < p_n; q++) {
		while (p_z[k + 1] < float(q)) {
			k++;
		}
		float dx = float(q - p_v[k]);
		r_d[q] = dx * dx + p_f[p_v[k]];
	}
}

static void _compute_edt_3d(LocalVector<float> &r_grid, int p_nx, int p_ny, int p_nz) {
	int max_n = MAX(p_nx, MAX(p_ny, p_nz));
	LocalVector<float> line_in;
	LocalVector<float> line_out;
	LocalVector<int> v;
	LocalVector<float> z;
	line_in.resize(max_n);
	line_out.resize(max_n);
	v.resize(max_n);
	z.resize(max_n + 1);

	// X pass
	for (int iz = 0; iz < p_nz; iz++) {
		for (int iy = 0; iy < p_ny; iy++) {
			int base = (iz * p_ny + iy) * p_nx;
			for (int ix = 0; ix < p_nx; ix++) {
				line_in[ix] = r_grid[base + ix];
			}
			_edt_1d(line_in.ptr(), line_out.ptr(), p_nx, v.ptr(), z.ptr());
			for (int ix = 0; ix < p_nx; ix++) {
				r_grid[base + ix] = line_out[ix];
			}
		}
	}

	// Y pass
	for (int iz = 0; iz < p_nz; iz++) {
		for (int ix = 0; ix < p_nx; ix++) {
			int base = iz * p_ny * p_nx + ix;
			for (int iy = 0; iy < p_ny; iy++) {
				line_in[iy] = r_grid[base + iy * p_nx];
			}
			_edt_1d(line_in.ptr(), line_out.ptr(), p_ny, v.ptr(), z.ptr());
			for (int iy = 0; iy < p_ny; iy++) {
				r_grid[base + iy * p_nx] = line_out[iy];
			}
		}
	}

	// Z pass
	int slice_stride = p_nx * p_ny;
	for (int iy = 0; iy < p_ny; iy++) {
		for (int ix = 0; ix < p_nx; ix++) {
			int base = iy * p_nx + ix;
			for (int iz = 0; iz < p_nz; iz++) {
				line_in[iz] = r_grid[base + iz * slice_stride];
			}
			_edt_1d(line_in.ptr(), line_out.ptr(), p_nz, v.ptr(), z.ptr());
			for (int iz = 0; iz < p_nz; iz++) {
				r_grid[base + iz * slice_stride] = std::sqrt(MAX(line_out[iz], 0.0f));
			}
		}
	}
}

// ============================================================================
// Closest Point on Triangle (Ericson Real-Time Collision Detection) + Barycentrics
// ============================================================================

static Vector3 _closest_point_on_triangle(const Vector3 &p, const Vector3 &a, const Vector3 &b, const Vector3 &c, float &o_u, float &o_v, float &o_w) {
	Vector3 ab = b - a;
	Vector3 ac = c - a;
	Vector3 ap = p - a;
	float d1 = ab.dot(ap);
	float d2 = ac.dot(ap);
	if (d1 <= 0.0f && d2 <= 0.0f) {
		o_u = 1.0f;
		o_v = 0.0f;
		o_w = 0.0f;
		return a;
	}

	Vector3 bp = p - b;
	float d3 = ab.dot(bp);
	float d4 = ac.dot(bp);
	if (d3 >= 0.0f && d4 <= d3) {
		o_u = 0.0f;
		o_v = 1.0f;
		o_w = 0.0f;
		return b;
	}

	float vc = d1 * d4 - d3 * d2;
	if (vc <= 0.0f && d1 >= 0.0f && d3 <= 0.0f) {
		float v = d1 / (d1 - d3);
		o_u = 1.0f - v;
		o_v = v;
		o_w = 0.0f;
		return a + ab * v;
	}

	Vector3 cp = p - c;
	float d5 = ab.dot(cp);
	float d6 = ac.dot(cp);
	if (d6 >= 0.0f && d5 <= d6) {
		o_u = 0.0f;
		o_v = 0.0f;
		o_w = 1.0f;
		return c;
	}

	float vb = d5 * d2 - d1 * d6;
	if (vb <= 0.0f && d2 >= 0.0f && d6 <= 0.0f) {
		float w = d2 / (d2 - d6);
		o_u = 1.0f - w;
		o_v = 0.0f;
		o_w = w;
		return a + ac * w;
	}

	float va = d3 * d6 - d5 * d4;
	if (va <= 0.0f && (d4 - d3) >= 0.0f && (d5 - d6) >= 0.0f) {
		float w = (d4 - d3) / ((d4 - d3) + (d5 - d6));
		o_u = 0.0f;
		o_v = 1.0f - w;
		o_w = w;
		return b + (c - b) * w;
	}

	float denom = 1.0f / MAX(va + vb + vc, 1e-8f);
	o_v = vb * denom;
	o_w = vc * denom;
	o_u = 1.0f - o_v - o_w;
	return a + ab * o_v + ac * o_w;
}

// ============================================================================
// AyionphosGIData
// ============================================================================

void AyionphosGIData::allocate(
		const AABB &p_local_bounds,
		const Vector3i &p_grid_size,
		const Vector3i &p_brick_grid_size,
		const Vector3i &p_atlas_bricks,
		float p_voxel_size,
		const PackedByteArray &p_indirection_data,
		const PackedByteArray &p_coarse_sdf_data,
		const PackedByteArray &p_sdf_atlas_data,
		const PackedByteArray &p_surface_voxels_data) {
	local_bounds = p_local_bounds;
	grid_size = p_grid_size;
	brick_grid_size = p_brick_grid_size;
	atlas_bricks = p_atlas_bricks;
	voxel_size = p_voxel_size;
	indirection_data = p_indirection_data;
	coarse_sdf_data = p_coarse_sdf_data;
	sdf_atlas_data = p_sdf_atlas_data;
	surface_voxels_data = p_surface_voxels_data;
	emit_changed();
}

void AyionphosGIData::_set_data(const Dictionary &p_data) {
	ERR_FAIL_COND(!p_data.has("local_bounds"));
	ERR_FAIL_COND(!p_data.has("grid_size"));
	ERR_FAIL_COND(!p_data.has("brick_grid_size"));
	ERR_FAIL_COND(!p_data.has("atlas_bricks"));
	ERR_FAIL_COND(!p_data.has("voxel_size"));

	AABB lb = p_data["local_bounds"];
	Vector3i gs = p_data["grid_size"];
	Vector3i bgs = p_data["brick_grid_size"];
	Vector3i ab = p_data["atlas_bricks"];
	float vs = p_data["voxel_size"];

	PackedByteArray ind = _decompress_bytes(p_data.get("indirection_zstd", PackedByteArray()), int64_t(p_data.get("indirection_size", 0)));
	PackedByteArray csdf = _decompress_bytes(p_data.get("coarse_sdf_zstd", PackedByteArray()), int64_t(p_data.get("coarse_sdf_size", 0)));
	PackedByteArray sdf = _decompress_bytes(p_data.get("sdf_atlas_zstd", PackedByteArray()), int64_t(p_data.get("sdf_atlas_size", 0)));
	PackedByteArray sv = _decompress_bytes(p_data.get("surface_voxels_zstd", PackedByteArray()), int64_t(p_data.get("surface_voxels_size", 0)));

	allocate(lb, gs, bgs, ab, vs, ind, csdf, sdf, sv);
}

Dictionary AyionphosGIData::_get_data() const {
	Dictionary d;
	d["local_bounds"] = local_bounds;
	d["grid_size"] = grid_size;
	d["brick_grid_size"] = brick_grid_size;
	d["atlas_bricks"] = atlas_bricks;
	d["voxel_size"] = voxel_size;

	d["indirection_size"] = indirection_data.size();
	d["indirection_zstd"] = _compress_bytes(indirection_data);

	d["coarse_sdf_size"] = coarse_sdf_data.size();
	d["coarse_sdf_zstd"] = _compress_bytes(coarse_sdf_data);

	d["sdf_atlas_size"] = sdf_atlas_data.size();
	d["sdf_atlas_zstd"] = _compress_bytes(sdf_atlas_data);

	d["surface_voxels_size"] = surface_voxels_data.size();
	d["surface_voxels_zstd"] = _compress_bytes(surface_voxels_data);
	return d;
}

void AyionphosGIData::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_local_bounds"), &AyionphosGIData::get_local_bounds);
	ClassDB::bind_method(D_METHOD("get_grid_size"), &AyionphosGIData::get_grid_size);
	ClassDB::bind_method(D_METHOD("get_brick_grid_size"), &AyionphosGIData::get_brick_grid_size);
	ClassDB::bind_method(D_METHOD("get_atlas_bricks"), &AyionphosGIData::get_atlas_bricks);
	ClassDB::bind_method(D_METHOD("get_voxel_size"), &AyionphosGIData::get_voxel_size);

	ClassDB::bind_method(D_METHOD("_set_data", "data"), &AyionphosGIData::_set_data);
	ClassDB::bind_method(D_METHOD("_get_data"), &AyionphosGIData::_get_data);

	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "_data", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_NO_EDITOR | PROPERTY_USAGE_INTERNAL), "_set_data", "_get_data");
}

AyionphosGIData::AyionphosGIData() {
}

AyionphosGIData::~AyionphosGIData() {
}

// ============================================================================
// AyionphosGIVolume
// ============================================================================

AyionphosGIVolume::BakeBeginFunc AyionphosGIVolume::bake_begin_function = nullptr;
AyionphosGIVolume::BakeStepFunc AyionphosGIVolume::bake_step_function = nullptr;
AyionphosGIVolume::BakeEndFunc AyionphosGIVolume::bake_end_function = nullptr;

static bool _is_node_bakeable(Node3D *p_node) {
	if (!p_node->is_visible_in_tree()) {
		return false;
	}
	GeometryInstance3D *gi = Object::cast_to<GeometryInstance3D>(p_node);
	if (gi != nullptr && gi->get_gi_mode() != GeometryInstance3D::GI_MODE_STATIC) {
		return false;
	}
	return true;
}

void AyionphosGIVolume::_find_meshes(Node *p_at_node, const AABB &p_bounds, List<PlotMesh> &r_plot_meshes) {
	MeshInstance3D *mi = Object::cast_to<MeshInstance3D>(p_at_node);
	if (mi && _is_node_bakeable(mi)) {
		Ref<Mesh> mesh = mi->get_mesh();
		if (mesh.is_valid()) {
			Transform3D xf = get_global_transform().affine_inverse() * mi->get_global_transform();
			if (p_bounds.intersects(xf.xform(mesh->get_aabb()))) {
				PlotMesh pm;
				pm.local_xform = xf;
				pm.mesh = mesh;
				for (int i = 0; i < mesh->get_surface_count(); i++) {
					pm.instance_materials.push_back(mi->get_surface_override_material(i));
				}
				pm.override_material = mi->get_material_override();
				r_plot_meshes.push_back(pm);
			}
		}
	}

	Node3D *s = Object::cast_to<Node3D>(p_at_node);
	if (s && !mi && _is_node_bakeable(s)) {
		Array meshes;
		MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(p_at_node);
		if (mmi) {
			meshes = mmi->get_meshes();
		} else if (s->has_method(SNAME("get_meshes"))) {
			meshes = s->call(SNAME("get_meshes"));
		}
		for (int i = 0; i < meshes.size(); i += 2) {
			Transform3D mxf = meshes[i];
			Ref<Mesh> mesh = meshes[i + 1];
			if (mesh.is_null()) {
				continue;
			}
			Transform3D xf = get_global_transform().affine_inverse() * (s->get_global_transform() * mxf);
			if (p_bounds.intersects(xf.xform(mesh->get_aabb()))) {
				PlotMesh pm;
				pm.local_xform = xf;
				pm.mesh = mesh;
				r_plot_meshes.push_back(pm);
			}
		}
	}

	for (int i = 0; i < p_at_node->get_child_count(); i++) {
		_find_meshes(p_at_node->get_child(i), p_bounds, r_plot_meshes);
	}
}

struct BakedMatSample {
	static constexpr int TEX_DIM = 64;
	Color albedo_color = Color(0.8f, 0.8f, 0.8f);
	Color emission_color = Color(0.0f, 0.0f, 0.0f);
	bool double_sided = false;
	Vector<Color> albedo_tex;
	Vector<Color> emission_tex;

	Color sample_albedo(const Vector2 &p_uv) const {
		if (albedo_tex.is_empty()) {
			return albedo_color;
		}
		float u = Math::fposmod(p_uv.x, 1.0f);
		float v = Math::fposmod(p_uv.y, 1.0f);
		int x = CLAMP(int(u * TEX_DIM), 0, TEX_DIM - 1);
		int y = CLAMP(int(v * TEX_DIM), 0, TEX_DIM - 1);
		return albedo_tex[y * TEX_DIM + x] * albedo_color;
	}

	Color sample_emission(const Vector2 &p_uv) const {
		if (emission_tex.is_empty()) {
			return emission_color;
		}
		float u = Math::fposmod(p_uv.x, 1.0f);
		float v = Math::fposmod(p_uv.y, 1.0f);
		int x = CLAMP(int(u * TEX_DIM), 0, TEX_DIM - 1);
		int y = CLAMP(int(v * TEX_DIM), 0, TEX_DIM - 1);
		return emission_tex[y * TEX_DIM + x] * emission_color;
	}
};

static Vector<Color> _extract_mat_tex(const Ref<Texture2D> &p_tex) {
	Vector<Color> out;
	if (p_tex.is_null()) {
		return out;
	}
	Ref<Image> img = p_tex->get_image();
	if (img.is_null() || img->is_empty()) {
		return out;
	}
	Ref<Image> copy = img->duplicate();
	if (copy->is_compressed()) {
		copy->decompress();
	}
	copy->convert(Image::FORMAT_RGBA8);
	copy->resize(BakedMatSample::TEX_DIM, BakedMatSample::TEX_DIM, Image::INTERPOLATE_BILINEAR);
	out.resize(BakedMatSample::TEX_DIM * BakedMatSample::TEX_DIM);
	for (int y = 0; y < BakedMatSample::TEX_DIM; y++) {
		for (int x = 0; x < BakedMatSample::TEX_DIM; x++) {
			out.write[y * BakedMatSample::TEX_DIM + x] = copy->get_pixel(x, y).srgb_to_linear();
		}
	}
	return out;
}

static BakedMatSample _extract_material(const Ref<Material> &p_mat) {
	BakedMatSample s;
	Ref<BaseMaterial3D> bm = p_mat;
	if (bm.is_valid()) {
		s.albedo_color = bm->get_albedo().srgb_to_linear();
		s.double_sided = (bm->get_cull_mode() == BaseMaterial3D::CULL_DISABLED);
		Ref<Texture2D> atex = bm->get_texture(BaseMaterial3D::TEXTURE_ALBEDO);
		if (atex.is_valid()) {
			s.albedo_tex = _extract_mat_tex(atex);
		}
		if (bm->get_feature(BaseMaterial3D::FEATURE_EMISSION)) {
			float e_energy = bm->get_emission_energy_multiplier();
			s.emission_color = bm->get_emission().srgb_to_linear() * e_energy;
			Ref<Texture2D> etex = bm->get_texture(BaseMaterial3D::TEXTURE_EMISSION);
			if (etex.is_valid()) {
				s.emission_tex = _extract_mat_tex(etex);
			}
		}
	}
	return s;
}

struct BakeVoxel6Face {
	float albedo[6][3] = {};
	float weight[6] = {};
	float emission[3] = {};
	float emission_w = 0.0f;
	uint8_t valid_mask = 0;
	uint8_t emission_mask = 0;
};

struct SurfaceVoxelGPU {
	uint32_t meta[4];
	uint32_t albedo_0123[4];
	uint32_t albedo_45_em[4];
};
static_assert(sizeof(SurfaceVoxelGPU) == 48, "SurfaceVoxelGPU must match 48-byte GLSL AyBakedSurfaceVoxel");

void AyionphosGIVolume::bake(Node *p_from_node) {
	if (!p_from_node) {
		p_from_node = get_owner() ? get_owner() : get_parent();
	}
	ERR_FAIL_NULL(p_from_node);

	if (bake_begin_function) {
		bake_begin_function();
	}

	float cur_voxel_size = CLAMP(voxel_size, 0.03f, 0.50f);
	// Each 5x5x5 brick consumes ~1.83 KB across SDF + Light + Aniso0 + Aniso1 3D atlases
	uint32_t max_bricks = uint32_t(CLAMP(memory_budget_mb, 4, 128)) * 512u;

	List<PlotMesh> mesh_list;
	_find_meshes(p_from_node, get_aabb(), mesh_list);

	// Cache materials once across retries
	HashMap<Ref<Material>, BakedMatSample> mat_cache;
	BakedMatSample default_mat;

	for (int attempt = 0; attempt < 4; attempt++) {
		int gx = CLAMP(((int(std::ceil(size.x / cur_voxel_size)) + 3) / 4) * 4, 8, 256);
		int gy = CLAMP(((int(std::ceil(size.y / cur_voxel_size)) + 3) / 4) * 4, 8, 256);
		int gz = CLAMP(((int(std::ceil(size.z / cur_voxel_size)) + 3) / 4) * 4, 8, 256);
		Vector3i gsize(gx, gy, gz);
		Vector3i bgsize(gx / 4, gy / 4, gz / 4);
		Vector3 full_ext = Vector3(gsize) * cur_voxel_size;
		AABB local_bounds(-full_ext * 0.5f, full_ext);

		uint32_t total_voxels = uint32_t(gx) * uint32_t(gy) * uint32_t(gz);
		if (bake_step_function && bake_step_function(50, RTR("Rasterizing 6-Face Geometry..."))) {
			if (bake_end_function) {
				bake_end_function();
			}
			return;
		}

		// Sparse hash map from linear voxel index -> 6-face accumulated surface properties
		HashMap<uint32_t, BakeVoxel6Face> surface_map;
		LocalVector<float> sdf_grid;
		sdf_grid.resize(total_voxels);
		for (uint32_t i = 0; i < total_voxels; i++) {
			sdf_grid[i] = 1e12f;
		}

		const Vector3 aniso_dirs[6] = {
			Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1),
			Vector3(-1, 0, 0), Vector3(0, -1, 0), Vector3(0, 0, -1)
		};

		float inv_vox = 1.0f / cur_voxel_size;
		int mesh_idx = 0;
		int mesh_count = MAX(int(mesh_list.size()), 1);

		for (const PlotMesh &pm : mesh_list) {
			if (bake_step_function && bake_step_function(50 + (mesh_idx * 400) / mesh_count, RTR("Rasterizing Static Meshes..."))) {
				if (bake_end_function) {
					bake_end_function();
				}
				return;
			}
			mesh_idx++;

			Basis normal_basis = pm.local_xform.basis.inverse().transposed();
			int surf_count = pm.mesh->get_surface_count();
			for (int s = 0; s < surf_count; s++) {
				if (pm.mesh->surface_get_primitive_type(s) != Mesh::PRIMITIVE_TRIANGLES) {
					continue;
				}
				Array arrays = pm.mesh->surface_get_arrays(s);
				if (arrays.size() <= Mesh::ARRAY_VERTEX) {
					continue;
				}
				PackedVector3Array verts = arrays[Mesh::ARRAY_VERTEX];
				if (verts.is_empty()) {
					continue;
				}
				PackedVector3Array norms = arrays[Mesh::ARRAY_NORMAL];
				PackedVector2Array uvs = arrays[Mesh::ARRAY_TEX_UV];
				PackedInt32Array indices = arrays[Mesh::ARRAY_INDEX];

				Ref<Material> mat = pm.override_material;
				if (mat.is_null() && s < pm.instance_materials.size()) {
					mat = pm.instance_materials[s];
				}
				if (mat.is_null()) {
					mat = pm.mesh->surface_get_material(s);
				}

				const BakedMatSample *ms = &default_mat;
				if (mat.is_valid()) {
					if (!mat_cache.has(mat)) {
						mat_cache[mat] = _extract_material(mat);
					}
					ms = &mat_cache[mat];
				}

				bool has_normals = norms.size() == verts.size();
				bool has_uvs = uvs.size() == verts.size();
				bool has_indices = !indices.is_empty();
				int tri_count = has_indices ? (indices.size() / 3) : (verts.size() / 3);

				for (int t = 0; t < tri_count; t++) {
					int i0 = has_indices ? indices[t * 3 + 0] : (t * 3 + 0);
					int i1 = has_indices ? indices[t * 3 + 1] : (t * 3 + 1);
					int i2 = has_indices ? indices[t * 3 + 2] : (t * 3 + 2);

					Vector3 v0 = (pm.local_xform.xform(verts[i0]) - local_bounds.position) * inv_vox;
					Vector3 v1 = (pm.local_xform.xform(verts[i1]) - local_bounds.position) * inv_vox;
					Vector3 v2 = (pm.local_xform.xform(verts[i2]) - local_bounds.position) * inv_vox;

					Vector3 tri_min = v0.min(v1).min(v2);
					Vector3 tri_max = v0.max(v1).max(v2);

					int x0 = MAX(int(std::floor(tri_min.x)), 0);
					int y0 = MAX(int(std::floor(tri_min.y)), 0);
					int z0 = MAX(int(std::floor(tri_min.z)), 0);
					int x1 = MIN(int(std::floor(tri_max.x)), gx - 1);
					int y1 = MIN(int(std::floor(tri_max.y)), gy - 1);
					int z1 = MIN(int(std::floor(tri_max.z)), gz - 1);
					if (x0 > x1 || y0 > y1 || z0 > z1) {
						continue;
					}

					Vector3 geo_n = (v2 - v0).cross(v1 - v0);
					if (geo_n.length_squared() < 1e-10f) {
						continue;
					}
					geo_n.normalize();

					Vector3 n0 = has_normals ? normal_basis.xform(norms[i0]).normalized() : geo_n;
					Vector3 n1 = has_normals ? normal_basis.xform(norms[i1]).normalized() : geo_n;
					Vector3 n2 = has_normals ? normal_basis.xform(norms[i2]).normalized() : geo_n;

					Vector2 uv0 = has_uvs ? uvs[i0] : Vector2();
					Vector2 uv1 = has_uvs ? uvs[i1] : Vector2();
					Vector2 uv2 = has_uvs ? uvs[i2] : Vector2();

					for (int vz = z0; vz <= z1; vz++) {
						for (int vy = y0; vy <= y1; vy++) {
							for (int vx = x0; vx <= x1; vx++) {
								Vector3 p(float(vx) + 0.5f, float(vy) + 0.5f, float(vz) + 0.5f);
								float bu, bv, bw;
								Vector3 q = _closest_point_on_triangle(p, v0, v1, v2, bu, bv, bw);
								float dist_sq = p.distance_squared_to(q);
								// 0.72 covers every conservative 3-axis intersected voxel cleanly without bloating
								if (dist_sq > 0.72f) {
									continue;
								}

								Vector3 n = (n0 * bu + n1 * bv + n2 * bw);
								if (n.length_squared() > 1e-6f) {
									n.normalize();
								} else {
									n = geo_n;
								}

								Vector2 uv = uv0 * bu + uv1 * bv + uv2 * bw;
								Color alb = ms->sample_albedo(uv);
								Color em = ms->sample_emission(uv);
								bool has_em = (em.r > 1e-4f || em.g > 1e-4f || em.b > 1e-4f);

								uint32_t lin = uint32_t((vz * gy + vy) * gx + vx);
								sdf_grid[lin] = 0.0f;
								BakeVoxel6Face &cell = surface_map[lin];

								auto deposit_face = [&](const Vector3 &p_dir) {
									for (int k = 0; k < 6; k++) {
										float w = p_dir.dot(aniso_dirs[k]);
										if (w > 0.08f) {
											cell.albedo[k][0] += alb.r * w;
											cell.albedo[k][1] += alb.g * w;
											cell.albedo[k][2] += alb.b * w;
											cell.weight[k] += w;
											cell.valid_mask |= (1u << k);
											if (has_em) {
												cell.emission_mask |= (1u << k);
											}
										}
									}
								};

								deposit_face(n);
								if (ms->double_sided) {
									deposit_face(-n);
								}
								if (has_em) {
									cell.emission[0] += em.r;
									cell.emission[1] += em.g;
									cell.emission[2] += em.b;
									cell.emission_w += 1.0f;
								}
							}
						}
					}
				}
			}
		}

		if (surface_map.is_empty()) {
			WARN_PRINT("AyionphosGIVolume: No GI_MODE_STATIC meshes found inside volume bounds.");
			break;
		}

		// Step 2: Exact O(N) 3D Euclidean Distance Transform
		if (bake_step_function && bake_step_function(500, RTR("Computing Exact Narrow-Band SDF..."))) {
			if (bake_end_function) {
				bake_end_function();
			}
			return;
		}
		_compute_edt_3d(sdf_grid, gx, gy, gz);

		// Step 3: Allocate sparse 4x4x4 bricks around narrow band (sdf <= 4.0 voxels)
		uint32_t total_bricks_grid = uint32_t(bgsize.x) * uint32_t(bgsize.y) * uint32_t(bgsize.z);
		LocalVector<uint32_t> indirection;
		indirection.resize(total_bricks_grid);
		LocalVector<float> coarse_sdf;
		coarse_sdf.resize(total_bricks_grid);

		LocalVector<Vector3i> allocated_bricks;
		for (int bz = 0; bz < bgsize.z; bz++) {
			for (int by = 0; by < bgsize.y; by++) {
				for (int bx = 0; bx < bgsize.x; bx++) {
					bool active = false;
					int x_end = MIN(bx * 4 + 5, gx);
					int y_end = MIN(by * 4 + 5, gy);
					int z_end = MIN(bz * 4 + 5, gz);
					for (int vz = bz * 4; vz < z_end && !active; vz++) {
						for (int vy = by * 4; vy < y_end && !active; vy++) {
							int row = (vz * gy + vy) * gx;
							for (int vx = bx * 4; vx < x_end; vx++) {
								if (sdf_grid[row + vx] <= 3.5f) {
									active = true;
									break;
								}
							}
						}
					}
					uint32_t b_lin = uint32_t((bz * bgsize.y + by) * bgsize.x + bx);
					if (active) {
						indirection[b_lin] = allocated_bricks.size();
						allocated_bricks.push_back(Vector3i(bx, by, bz));
						coarse_sdf[b_lin] = 0.0f;
					} else {
						indirection[b_lin] = 0xFFFFFFFFu;
						coarse_sdf[b_lin] = 1e12f;
					}
				}
			}
		}

		// Automatic memory budget guard (auto-coarsen voxel_size cleanly if exceeding WebGPU VRAM budget)
		if (allocated_bricks.size() > max_bricks && attempt < 3) {
			cur_voxel_size = MIN(cur_voxel_size * 1.25f, 0.50f);
			continue;
		}

		if (bake_step_function && bake_step_function(750, RTR("Packing 5x5x5 Sparse Brick Atlas..."))) {
			if (bake_end_function) {
				bake_end_function();
			}
			return;
		}

		// Coarse Brick-Grid EDT for fast empty-space leaping
		_compute_edt_3d(coarse_sdf, bgsize.x, bgsize.y, bgsize.z);
		PackedByteArray coarse_bytes;
		coarse_bytes.resize(total_bricks_grid);
		uint8_t *coarse_w = coarse_bytes.ptrw();
		for (uint32_t i = 0; i < total_bricks_grid; i++) {
			coarse_w[i] = uint8_t(CLAMP((coarse_sdf[i] / 32.0f) * 255.0f + 0.5f, 0.0f, 255.0f));
		}

		// Compact 3D brick atlas dimensions (each brick is 5x5x5 texels, max dim <= 320)
		uint32_t n_bricks = allocated_bricks.size();
		int ax = MIN(int(n_bricks), 32);
		int ay = MIN(int((n_bricks + ax - 1) / ax), 32);
		int az = MAX(int((n_bricks + ax * ay - 1) / (ax * ay)), 1);
		Vector3i atlas_bricks(ax, ay, az);

		int aw = ax * 5;
		int ah = ay * 5;
		int ad = az * 5;
		PackedByteArray sdf_atlas_bytes;
		sdf_atlas_bytes.resize(aw * ah * ad);
		memset(sdf_atlas_bytes.ptrw(), 255, sdf_atlas_bytes.size());
		uint8_t *sdf_w = sdf_atlas_bytes.ptrw();

		LocalVector<SurfaceVoxelGPU> gpu_voxels;
		static const int n6[6][3] = { { 1, 0, 0 }, { -1, 0, 0 }, { 0, 1, 0 }, { 0, -1, 0 }, { 0, 0, 1 }, { 0, 0, -1 } };

		for (uint32_t bid = 0; bid < n_bricks; bid++) {
			Vector3i bcell = allocated_bricks[bid];
			int abx = int(bid % uint32_t(ax));
			int aby = int((bid / uint32_t(ax)) % uint32_t(ay));
			int abz = int(bid / uint32_t(ax * ay));

			for (int lz = 0; lz < 5; lz++) {
				int vz = CLAMP(bcell.z * 4 + lz, 0, gz - 1);
				for (int ly = 0; ly < 5; ly++) {
					int vy = CLAMP(bcell.y * 4 + ly, 0, gy - 1);
					for (int lx = 0; lx < 5; lx++) {
						int vx = CLAMP(bcell.x * 4 + lx, 0, gx - 1);
						uint32_t vlin = uint32_t((vz * gy + vy) * gx + vx);

						int tx = abx * 5 + lx;
						int ty = aby * 5 + ly;
						int tz = abz * 5 + lz;
						float d = sdf_grid[vlin];
						sdf_w[(tz * ah + ty) * aw + tx] = uint8_t(CLAMP(((d + 2.0f) / 8.0f) * 255.0f + 0.5f, 0.0f, 255.0f));

						// Emit lit surface voxel for occupied voxels AND immediate 1-voxel dilation shell
						// so hardware trilinear sampling never blends surface radiance with black empty air.
						// For air shell voxels, filter to ONLY faces pointing toward the air side so thin
						// double-sided walls (e.g. red inside / blue outside) never bleed colors across faces!
						const BakeVoxel6Face *src_cell = surface_map.getptr(vlin);
						BakeVoxel6Face filtered_shell;
						if (!src_cell && d <= 1.45f) {
							// n6[n] points from air -> solid, so solid -> air is -n6[n].
							// Corresponding aniso_dir indices: 0=+X, 1=+Y, 2=+Z, 3=-X, 4=-Y, 5=-Z.
							static const int face_toward_air[6] = { 3, 0, 4, 1, 5, 2 };
							for (int n = 0; n < 6; n++) {
								int nx = vx + n6[n][0];
								int ny = vy + n6[n][1];
								int nz = vz + n6[n][2];
								if (nx >= 0 && nx < gx && ny >= 0 && ny < gy && nz >= 0 && nz < gz) {
									const BakeVoxel6Face *nb = surface_map.getptr(uint32_t((nz * gy + ny) * gx + nx));
									if (nb) {
										int fk = face_toward_air[n];
										if (nb->valid_mask & (1u << fk)) {
											filtered_shell.albedo[fk][0] = nb->albedo[fk][0];
											filtered_shell.albedo[fk][1] = nb->albedo[fk][1];
											filtered_shell.albedo[fk][2] = nb->albedo[fk][2];
											filtered_shell.weight[fk] = nb->weight[fk];
											filtered_shell.valid_mask |= (1u << fk);
											if (nb->emission_mask & (1u << fk)) {
												filtered_shell.emission_mask |= (1u << fk);
												filtered_shell.emission[0] = nb->emission[0];
												filtered_shell.emission[1] = nb->emission[1];
												filtered_shell.emission[2] = nb->emission[2];
												filtered_shell.emission_w = nb->emission_w;
											}
										}
									}
								}
							}
							if (filtered_shell.valid_mask != 0) {
								src_cell = &filtered_shell;
							}
						}

						if (src_cell && src_cell->valid_mask != 0) {
							SurfaceVoxelGPU sv = {};
							sv.meta[0] = _pack_xyz10(vx, vy, vz);
							sv.meta[1] = _pack_xyz10(tx, ty, tz);
							sv.meta[2] = uint32_t(src_cell->valid_mask) | (uint32_t(src_cell->emission_mask) << 8u);
							sv.meta[3] = 0u;

							uint32_t packed_alb[6];
							for (int k = 0; k < 6; k++) {
								if (src_cell->weight[k] > 1e-5f) {
									float inv_w = 1.0f / src_cell->weight[k];
									packed_alb[k] = _pack_rgb8(src_cell->albedo[k][0] * inv_w, src_cell->albedo[k][1] * inv_w, src_cell->albedo[k][2] * inv_w);
								} else {
									packed_alb[k] = 0u;
								}
							}
							sv.albedo_0123[0] = packed_alb[0];
							sv.albedo_0123[1] = packed_alb[1];
							sv.albedo_0123[2] = packed_alb[2];
							sv.albedo_0123[3] = packed_alb[3];
							sv.albedo_45_em[0] = packed_alb[4];
							sv.albedo_45_em[1] = packed_alb[5];
							if (src_cell->emission_w > 1e-5f) {
								float inv_ew = 1.0f / src_cell->emission_w;
								sv.albedo_45_em[2] = _encode_rgbe9995(src_cell->emission[0] * inv_ew, src_cell->emission[1] * inv_ew, src_cell->emission[2] * inv_ew);
							} else {
								sv.albedo_45_em[2] = 0u;
							}
							sv.albedo_45_em[3] = 0u;
							gpu_voxels.push_back(sv);
						}
					}
				}
			}
		}

		PackedByteArray ind_bytes;
		ind_bytes.resize(indirection.size() * sizeof(uint32_t));
		memcpy(ind_bytes.ptrw(), indirection.ptr(), ind_bytes.size());

		PackedByteArray sv_bytes;
		sv_bytes.resize(gpu_voxels.size() * sizeof(SurfaceVoxelGPU));
		if (!gpu_voxels.is_empty()) {
			memcpy(sv_bytes.ptrw(), gpu_voxels.ptr(), sv_bytes.size());
		}

		Ref<AyionphosGIData> out_data = data;
		if (out_data.is_null()) {
			out_data.instantiate();
		}
		out_data->allocate(local_bounds, gsize, bgsize, atlas_bricks, cur_voxel_size, ind_bytes, coarse_bytes, sdf_atlas_bytes, sv_bytes);
		set_data(out_data);
#ifdef TOOLS_ENABLED
		out_data->set_edited(true);
#endif

		print_verbose(vformat("AyionphosGIVolume baked: grid=%s, voxel=%.3fm, bricks=%d (%s), surface_voxels=%d",
				gsize, cur_voxel_size, int(n_bricks), atlas_bricks, int(gpu_voxels.size())));
		break;
	}

	if (bake_end_function) {
		bake_end_function();
	}
	notify_property_list_changed();
}

void AyionphosGIVolume::_sync_data_to_server() {
	if (!volume_rid.is_valid() || !RS::get_singleton()) {
		return;
	}
	if (data.is_valid() && data->is_valid_data()) {
		RS::get_singleton()->ayionphos_gi_volume_allocate_data(
				volume_rid,
				data->get_local_bounds(),
				data->get_grid_size(),
				data->get_brick_grid_size(),
				data->get_atlas_bricks(),
				data->get_voxel_size(),
				data->get_indirection_data(),
				data->get_coarse_sdf_data(),
				data->get_sdf_atlas_data(),
				data->get_surface_voxels_data());
	} else {
		RS::get_singleton()->ayionphos_gi_volume_allocate_data(
				volume_rid,
				AABB(),
				Vector3i(),
				Vector3i(),
				Vector3i(),
				0.08f,
				PackedByteArray(),
				PackedByteArray(),
				PackedByteArray(),
				PackedByteArray());
	}
}

void AyionphosGIVolume::_on_data_changed() {
	_sync_data_to_server();
	_update_server_state();
}

void AyionphosGIVolume::_update_server_state() {
	if (!volume_rid.is_valid() || !RS::get_singleton()) {
		return;
	}
	bool active = is_inside_tree() && is_visible_in_tree() && data.is_valid() && data->is_valid_data();
	if (active) {
		RS::get_singleton()->ayionphos_gi_volume_set_transform(volume_rid, get_global_transform());
	}
	RS::get_singleton()->ayionphos_gi_volume_set_enabled(volume_rid, active);
}

// Replace the entire transient layer. Meshes can be low-poly GI proxies, independent
// of camera visibility. The two header words bound the occupied cells for ray culling.
void AyionphosGIVolume::inject_dynamic_meshes(const TypedArray<MeshInstance3D> &p_meshes) {
	ERR_FAIL_COND(!is_inside_tree() || !volume_rid.is_valid() || data.is_null() || !data->is_valid_data());
	constexpr int dim = 48;
	const AABB bounds = data->get_local_bounds();
	const Transform3D to_local = get_global_transform().affine_inverse();
	const Vector3 scale = Vector3(dim, dim, dim) / bounds.size;
	const Vector3i last(dim - 1, dim - 1, dim - 1);
	Vector3i lo(dim, dim, dim);
	Vector3i hi;
	PackedByteArray bytes;
	uint32_t *cells = nullptr;
	for (int i = 0; i < p_meshes.size(); i++) {
		MeshInstance3D *instance = Object::cast_to<MeshInstance3D>(p_meshes[i]);
		if (!instance || !instance->is_visible_in_tree() || instance->get_mesh().is_null()) {
			continue;
		}
		const Transform3D transform = to_local * instance->get_global_transform();
		const Ref<Mesh> mesh = instance->get_mesh();
		if (!bounds.intersects_inclusive(transform.xform(mesh->get_aabb()))) {
			continue;
		}
		for (int surface = 0; surface < mesh->get_surface_count(); surface++) {
			if (mesh->surface_get_primitive_type(surface) != Mesh::PRIMITIVE_TRIANGLES) {
				continue;
			}
			const Ref<TriangleMesh> triangles = mesh->generate_surface_triangle_mesh(surface);
			if (triangles.is_null()) {
				continue;
			}
			Ref<BaseMaterial3D> material = instance->get_active_material(surface);
			uint32_t value = 0;
			if (material.is_valid() && material->get_feature(BaseMaterial3D::FEATURE_EMISSION)) {
				value = (material->get_emission().srgb_to_linear() * material->get_emission_energy_multiplier()).to_rgbe9995();
			}
			// Zero is empty. A nonzero exponent with zero mantissas represents opaque black.
			if (!value) {
				value = 1u << 27;
			}
			for (Face3 face : triangles->get_faces()) {
				for (Vector3 &v : face.vertex) {
					v = (transform.xform(v) - bounds.position) * scale;
				}
				const AABB box = face.get_aabb();
				const Vector3i begin = Vector3i(box.position.floor()).max(Vector3i());
				const Vector3i end = Vector3i(box.get_end().floor()).min(last);
				for (int z = begin.z; z <= end.z; z++) {
					for (int y = begin.y; y <= end.y; y++) {
						for (int x = begin.x; x <= end.x; x++) {
							const Vector3i pos(x, y, z);
							if (!face.intersects_aabb(AABB(pos, Vector3(1, 1, 1)))) {
								continue;
							}
							if (!cells) {
								bytes.resize((2 + dim * dim * dim) * sizeof(uint32_t));
								bytes.fill(0);
								cells = reinterpret_cast<uint32_t *>(bytes.ptrw());
							}
							lo = lo.min(pos);
							hi = hi.max(pos);
							uint32_t &cell = cells[2 + x + dim * (y + dim * z)];
							cell = MAX(cell, value);
						}
					}
				}
			}
		}
	}
	if (cells) {
		cells[0] = lo.x | (lo.y << 10) | (lo.z << 20);
		cells[1] = hi.x | (hi.y << 10) | (hi.z << 20);
	}
	RS::get_singleton()->ayionphos_gi_volume_set_dynamic_voxels(volume_rid, bytes);
}

void AyionphosGIVolume::_notification(int p_what) {
	switch (p_what) {
		case NOTIFICATION_ENTER_TREE:
		case NOTIFICATION_VISIBILITY_CHANGED:
		case NOTIFICATION_TRANSFORM_CHANGED: {
			_update_server_state();
		} break;
		case NOTIFICATION_EXIT_TREE: {
			if (volume_rid.is_valid() && RS::get_singleton()) {
				RS::get_singleton()->ayionphos_gi_volume_set_enabled(volume_rid, false);
			}
		} break;
	}
}

void AyionphosGIVolume::set_size(const Vector3 &p_size) {
	size = p_size.maxf(1.0f);
	update_gizmos();
}

void AyionphosGIVolume::set_voxel_size(float p_voxel_size) {
	voxel_size = CLAMP(p_voxel_size, 0.03f, 0.50f);
}

void AyionphosGIVolume::set_memory_budget_mb(int p_mb) {
	memory_budget_mb = CLAMP(p_mb, 4, 128);
}

void AyionphosGIVolume::set_data(const Ref<AyionphosGIData> &p_data) {
	if (data == p_data) {
		_update_server_state();
		update_configuration_warnings();
		return;
	}
	if (data.is_valid()) {
		data->disconnect_changed(callable_mp(this, &AyionphosGIVolume::_on_data_changed));
	}
	data = p_data;
	if (data.is_valid()) {
		data->connect_changed(callable_mp(this, &AyionphosGIVolume::_on_data_changed));
	}
	_sync_data_to_server();
	_update_server_state();
	update_configuration_warnings();
}

PackedStringArray AyionphosGIVolume::get_configuration_warnings() const {
	PackedStringArray warnings = Node3D::get_configuration_warnings();
	if (data.is_null() || !data->is_valid_data()) {
		warnings.push_back(RTR("No baked AyionphosGIData set. Click 'Bake AyionphosGI' to bake static geometry into sparse 6-face bricks."));
	}
	return warnings;
}

void AyionphosGIVolume::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_size", "size"), &AyionphosGIVolume::set_size);
	ClassDB::bind_method(D_METHOD("get_size"), &AyionphosGIVolume::get_size);

	ClassDB::bind_method(D_METHOD("set_voxel_size", "voxel_size"), &AyionphosGIVolume::set_voxel_size);
	ClassDB::bind_method(D_METHOD("get_voxel_size"), &AyionphosGIVolume::get_voxel_size);

	ClassDB::bind_method(D_METHOD("set_memory_budget_mb", "memory_budget_mb"), &AyionphosGIVolume::set_memory_budget_mb);
	ClassDB::bind_method(D_METHOD("get_memory_budget_mb"), &AyionphosGIVolume::get_memory_budget_mb);

	ClassDB::bind_method(D_METHOD("set_data", "data"), &AyionphosGIVolume::set_data);
	ClassDB::bind_method(D_METHOD("get_data"), &AyionphosGIVolume::get_data);

	ClassDB::bind_method(D_METHOD("inject_dynamic_meshes", "meshes"), &AyionphosGIVolume::inject_dynamic_meshes);
	ClassDB::bind_method(D_METHOD("bake", "from_node"), &AyionphosGIVolume::bake, DEFVAL(Variant()));

	ADD_PROPERTY(PropertyInfo(Variant::VECTOR3, "size", PROPERTY_HINT_NONE, "suffix:m"), "set_size", "get_size");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "voxel_size", PROPERTY_HINT_RANGE, "0.03,0.50,0.01,suffix:m"), "set_voxel_size", "get_voxel_size");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "memory_budget_mb", PROPERTY_HINT_RANGE, "4,128,1,suffix:MB"), "set_memory_budget_mb", "get_memory_budget_mb");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "data", PROPERTY_HINT_RESOURCE_TYPE, AyionphosGIData::get_class_static(), PROPERTY_USAGE_DEFAULT | PROPERTY_USAGE_ALWAYS_DUPLICATE), "set_data", "get_data");
}

AyionphosGIVolume::AyionphosGIVolume() {
	set_notify_transform(true);
	set_disable_scale(true);
	if (RS::get_singleton()) {
		volume_rid = RS::get_singleton()->ayionphos_gi_volume_create();
	}
}

AyionphosGIVolume::~AyionphosGIVolume() {
	if (data.is_valid()) {
		data->disconnect_changed(callable_mp(this, &AyionphosGIVolume::_on_data_changed));
	}
	if (volume_rid.is_valid() && RS::get_singleton()) {
		RS::get_singleton()->ayionphos_gi_volume_free(volume_rid);
		volume_rid = RID();
	}
}
