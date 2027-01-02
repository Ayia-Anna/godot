/**************************************************************************/
/*  cloth_dynamic_mesh.cpp                                                */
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

#include "cloth_dynamic_mesh.h"

#include "core/object/class_db.h"
#include "servers/rendering/rendering_server.h"

#include <cfloat>

void ClothDynamicMesh::_bind_methods() {
	ClassDB::bind_method(D_METHOD("update_vertices", "positions", "normals", "tangents"), &ClothDynamicMesh::update_vertices);
}

static void write_octahedral(uint8_t *p_dst, Vector2 p_encoded, bool p_tangent) {
	uint16_t packed[2] = {
		(uint16_t)CLAMP(p_encoded.x * 65535, 0, 65535),
		(uint16_t)CLAMP(p_encoded.y * 65535, 0, 65535),
	};
	// Match RenderingServer's reserved tangent encoding for compression detection.
	if (p_tangent && packed[0] == 0 && packed[1] == 65535) {
		packed[0] = 65535;
	}
	memcpy(p_dst, packed, sizeof(packed));
}

Error ClothDynamicMesh::update_vertices(const Vector<Vector3> &p_positions, const Vector<Vector3> &p_normals, const Vector<float> &p_tangents) {
	if (get_surface_count() != 1 || get_blend_shape_count() != 0 || (surface_get_format(0) & (ARRAY_FORMAT_BONES | ARRAY_FORMAT_WEIGHTS))) {
		return ERR_UNAVAILABLE;
	}

	AABB bounds;
	Error err = upload(this, 0, vertex_data, bounds, p_positions, p_normals, p_tangents);
	if (err == OK) {
		set_custom_aabb(bounds);
	}
	return err;
}

Error ClothDynamicMesh::upload(ArrayMesh *p_mesh, int p_surface, Vector<uint8_t> &r_buffer, AABB &r_bounds, const Vector<Vector3> &p_positions, const Vector<Vector3> &p_normals, const Vector<float> &p_tangents) {
	Error err = validate_layout(p_mesh, p_surface, p_positions.size());
	if (err == OK) {
		err = pack(r_buffer, r_bounds, p_positions, p_normals, p_tangents);
	}
	if (err == OK) {
		p_mesh->surface_update_vertex_region(p_surface, 0, r_buffer);
	}
	return err;
}

Error ClothDynamicMesh::validate_layout(ArrayMesh *p_mesh, int p_surface, int count) {
	const uint64_t format = p_mesh->surface_get_format(p_surface);
	const uint64_t required = ARRAY_FLAG_USE_DYNAMIC_UPDATE | ARRAY_FORMAT_VERTEX | ARRAY_FORMAT_NORMAL | ARRAY_FORMAT_TANGENT;
	const uint64_t unsupported = ARRAY_FLAG_COMPRESS_ATTRIBUTES | ARRAY_FLAG_USE_2D_VERTICES;
	if ((format & required) != required || (format & unsupported) != 0) {
		return ERR_UNAVAILABLE;
	}

	if (count <= 0 || p_mesh->surface_get_array_len(p_surface) != count) {
		return ERR_INVALID_PARAMETER;
	}

	uint32_t offsets[ARRAY_MAX];
	uint32_t position_stride, direction_stride, attribute_stride, skin_stride;
	RS::get_singleton()->mesh_surface_make_offsets_from_format(format, count, p_mesh->surface_get_array_index_len(p_surface), offsets, position_stride, direction_stride, attribute_stride, skin_stride);
	// Direction offsets already include the entire position block.
	const int64_t size = int64_t(count) * (position_stride + direction_stride);
	if (position_stride != 12 || direction_stride != 8 || size > INT32_MAX ||
			offsets[ARRAY_VERTEX] != 0 || offsets[ARRAY_NORMAL] != count * position_stride || offsets[ARRAY_TANGENT] != offsets[ARRAY_NORMAL] + 4) {
		return ERR_UNAVAILABLE;
	}
	return OK;
}

// CPU only. The caller checks the actual mesh layout on the scene thread.
Error ClothDynamicMesh::pack(Vector<uint8_t> &r_buffer, AABB &r_bounds, const Vector<Vector3> &p_positions, const Vector<Vector3> &p_normals, const Vector<float> &p_tangents) {
	constexpr uint32_t position_stride = 12, direction_stride = 8;
	const int count = p_positions.size();
	const int64_t size = int64_t(count) * (position_stride + direction_stride);
	if (count <= 0 || size > INT32_MAX || p_normals.size() != count || p_tangents.size() != int64_t(count) * 4) {
		return ERR_INVALID_PARAMETER;
	}
	if (r_buffer.resize(size) != OK) {
		return ERR_OUT_OF_MEMORY;
	}

	AABB bounds(p_positions[0], Vector3());
	uint8_t *dst = r_buffer.ptrw();
	for (int i = 0; i < count; i++) {
		const Vector3 &pos = p_positions[i];
		const Vector3 &normal = p_normals[i];
		const float *t = p_tangents.ptr() + i * 4;
		const Vector3 tangent(t[0], t[1], t[2]);
		if (!pos.is_finite() || !normal.is_normalized() || !tangent.is_normalized() || (t[3] != 1 && t[3] != -1)) {
			return ERR_INVALID_PARAMETER;
		}

		const float xyz[3] = { (float)pos.x, (float)pos.y, (float)pos.z };
		memcpy(dst + i * position_stride, xyz, sizeof(xyz));
		write_octahedral(dst + count * position_stride + i * direction_stride, normal.octahedron_encode(), false);
		write_octahedral(dst + count * position_stride + 4 + i * direction_stride, tangent.octahedron_tangent_encode(t[3]), true);
		bounds.expand_to(pos);
	}

	// The renderer packs positions as float32 even in double builds. Keep both
	// ends of a flat box distinguishable after adding the size to a large origin.
	const Vector3 extent = bounds.position.abs().max(bounds.get_end().abs());
	const real_t pad = MAX(real_t(CMP_EPSILON), extent[extent.max_axis_index()] * real_t(2 * FLT_EPSILON));
	r_bounds = bounds.grow(pad);
	return OK;
}
