/**************************************************************************/
/*  dynamic_surface_writer.cpp                                            */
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

#include "dynamic_surface_writer.h"

#include "cloth_dynamic_mesh.h"

#include "servers/rendering/rendering_server.h"

static bool usable_direction(const Vector3 &p_v) {
	const real_t len = p_v.length_squared();
	return Math::is_finite(len) && len > real_t(1e-20);
}

static Vector3 frame_tangent(Vector3 tangent, const Vector3 &normal) {
	tangent = tangent.slide(normal);
	if (!usable_direction(tangent)) {
		tangent = (Math::abs(normal.x) < 0.9f ? Vector3(1, 0, 0) : Vector3(0, 1, 0)).slide(normal);
	}
	return tangent.normalized();
}

// A nearly parallel cross product can underflow before slerp normalizes
// its axis. Interpolate directly in this range. For opposite directions
// choose a stable half-turn instead of passing through a zero vector.
static Vector3 blend_direction(const Vector3 &p_from, const Vector3 &p_to, real_t p_weight) {
	if (p_from.dot(p_to) > real_t(0.9999)) {
		return p_from.lerp(p_to, p_weight).normalized();
	}
	if (p_from.dot(p_to) < 0 && p_from.cross(p_to).length_squared() < real_t(1e-12)) {
		return p_from.rotated(p_from.get_any_perpendicular().normalized(), Math::PI * p_weight);
	}
	return p_from.slerp(p_to, p_weight).normalized();
}

void DynamicSurfaceWriter::Surface::update_frame(const float *p_mask, const Vector3 *p_normals) {
	sums.fill(Vector3());
	tan.fill(Vector3());
	bitan.fill(Vector3());
	Vector3 *sum_ptr = sums.ptrw();
	Vector3 *tan_ptr = tan.ptrw();
	Vector3 *bitan_ptr = bitan.ptrw();
	Vector3 *normal_ptr = normals.ptrw();
	float *tangent_ptr = tangents.ptrw();
	const int count = vertices.size();
	const int total = indices.is_empty() ? count : indices.size();
	for (int j = 0; j < total; j += 3) {
		const int a = indices.is_empty() ? j : indices[j], b = indices.is_empty() ? j + 1 : indices[j + 1], c = indices.is_empty() ? j + 2 : indices[j + 2];
		const Vector3 x = vertices[b] - vertices[a], y = vertices[c] - vertices[a];
		const Vector3 normal = y.cross(x); // Godot uses clockwise front faces.
		if (!usable_direction(normal)) {
			continue;
		}
		for (int i : { a, b, c }) {
			if (!p_mask || p_mask[i]) {
				sum_ptr[i] += normal;
			}
		}
		if (uv.is_empty()) {
			continue;
		}
		const Vector2 u = uv[b] - uv[a], v = uv[c] - uv[a];
		const real_t det = u.cross(v);
		if (!Math::is_finite(det) || Math::abs(det) < 1e-12) {
			continue;
		}
		const Vector3 t = (x * v.y - y * u.y) / det, bt = (y * u.x - x * v.x) / det;
		for (int i : { a, b, c }) {
			if (p_mask && !p_mask[i]) {
				continue;
			}
			tan_ptr[i] += t;
			bitan_ptr[i] += bt;
		}
	}
	for (int i = 0; i < count; ++i) {
		if (p_mask && !p_mask[i]) {
			normal_ptr[i] = p_normals[i];
			memcpy(tangent_ptr + 4 * i, animated_tangents.ptr() + 4 * i, 4 * sizeof(float));
			continue;
		}
		Vector3 n = usable_direction(sum_ptr[i]) ? sum_ptr[i] : normal_ptr[i];
		n = usable_direction(n) ? n.normalized() : Vector3(0, 0, 1);
		if (p_mask && p_mask[i] < 1) {
			n = blend_direction(p_normals[i], n, p_mask[i]);
			if (!usable_direction(n)) {
				n = p_normals[i];
			}
		}
		normal_ptr[i] = n;
		float *dst = tangent_ptr + 4 * i;
		Vector3 t = tan_ptr[i].slide(n);
		if (!usable_direction(t)) {
			t = Vector3(dst[0], dst[1], dst[2]).slide(n);
		}
		if (!usable_direction(t)) {
			t = (Math::abs(n.x) < 0.9f ? Vector3(1, 0, 0) : Vector3(0, 1, 0)).slide(n);
		}
		t.normalize();
		if (p_mask && p_mask[i] < 1) {
			const float *orig = animated_tangents.ptr() + 4 * i;
			Vector3 bind = Vector3(orig[0], orig[1], orig[2]).slide(n);
			if (usable_direction(bind)) {
				Vector3 mixed = blend_direction(bind.normalized(), t, p_mask[i]).slide(n);
				if (usable_direction(mixed)) {
					t = mixed.normalized();
				}
			}
		}
		const real_t sign = n.cross(t).dot(bitan_ptr[i]);
		dst[0] = t.x;
		dst[1] = t.y;
		dst[2] = t.z;
		dst[3] = p_mask && p_mask[i] < 0.5f ? animated_tangents[4 * i + 3] : Math::is_finite(sign) && Math::abs(sign) > 1e-12 ? (sign < 0 ? -1 : 1)
																															  : (dst[3] < 0 ? -1 : 1);
	}
}

Error DynamicSurfaceWriter::create(const Ref<Mesh> &p_source, Ref<ArrayMesh> &r_target, bool p_snapshot_only) {
	if (p_source.is_null() || p_source->get_surface_count() == 0) {
		return ERR_UNAVAILABLE;
	}
	morph_weights.resize(p_source->get_blend_shape_count());
	morph_weights.fill(0);
	Ref<ArrayMesh> array_mesh = p_source;
	normalized_shapes = array_mesh.is_valid() && array_mesh->get_blend_shape_mode() == Mesh::BLEND_SHAPE_MODE_NORMALIZED;
	for (int i = 0; i < p_source->get_surface_count(); ++i) {
		const uint64_t format = p_source->surface_get_format(i);
		if (p_source->surface_get_primitive_type(i) != Mesh::PRIMITIVE_TRIANGLES || (format & Mesh::ARRAY_FLAG_USE_2D_VERTICES)) {
			return ERR_UNAVAILABLE;
		}
		Array data = p_source->surface_get_arrays(i);
		if (data.size() != Mesh::ARRAY_MAX) {
			return ERR_INVALID_DATA;
		}
		surfaces.emplace_back();
		Surface &s = surfaces.back();
		s.start = rest.size();
		s.vertices = data[Mesh::ARRAY_VERTEX];
		const int count = s.vertices.size();
		if (count <= 0 || count > INT32_MAX / 4 || s.start > INT32_MAX - count) {
			return ERR_INVALID_DATA;
		}
		if (format & (Mesh::ARRAY_FORMAT_BONES | Mesh::ARRAY_FORMAT_WEIGHTS)) {
			const int stride = (format & Mesh::ARRAY_FLAG_USE_8_BONE_WEIGHTS) ? 8 : 4;
			s.bones = data[Mesh::ARRAY_BONES];
			s.weights = data[Mesh::ARRAY_WEIGHTS];
			if (count > INT32_MAX / stride || s.bones.size() != count * stride || s.weights.size() != s.bones.size()) {
				return ERR_INVALID_DATA;
			}
			for (int j = 0; j < count; ++j) {
				float total_weight = 0;
				for (int k = 0; k < stride; ++k) {
					float w = s.weights[j * stride + k];
					if (!Math::is_finite(w) || w < 0) {
						return ERR_INVALID_DATA;
					}
					total_weight += w;
				}
				if (!Math::is_finite(total_weight) || total_weight <= 0) {
					return ERR_INVALID_DATA;
				}
				for (int k = 0; k < stride; ++k) {
					s.weights.write[j * stride + k] /= total_weight;
				}
			}
			skinned = true;
			data[Mesh::ARRAY_BONES] = Variant();
			data[Mesh::ARRAY_WEIGHTS] = Variant();
		}
		if (data[Mesh::ARRAY_INDEX].get_type() != Variant::NIL) {
			s.indices = data[Mesh::ARRAY_INDEX];
		}
		if (format & Mesh::ARRAY_FORMAT_TEX_UV) {
			s.uv = data[Mesh::ARRAY_TEX_UV];
		}
		if (format & Mesh::ARRAY_FORMAT_NORMAL) {
			s.normals = data[Mesh::ARRAY_NORMAL];
		}
		if (format & Mesh::ARRAY_FORMAT_TANGENT) {
			s.tangents = data[Mesh::ARRAY_TANGENT];
		}
		if (!s.uv.is_empty() && s.uv.size() != count) {
			return ERR_INVALID_DATA;
		}
		if (s.normals.size() != count) {
			s.normals.resize(count);
			s.normals.fill(Vector3());
		}
		if (s.tangents.size() != 4 * count) {
			s.tangents.resize(4 * count);
			s.tangents.fill(0);
		}
		s.tan.resize(count);
		s.bitan.resize(count);
		s.sums.resize(count);
		const int total = s.indices.is_empty() ? count : s.indices.size();
		if (total % 3) {
			return ERR_INVALID_DATA;
		}
		for (int j = 0; j < total; j += 3) {
			cloth_sim::ClothBuildData::Triangle face;
			for (int k = 0; k < 3; ++k) {
				const int index = s.indices.is_empty() ? j + k : s.indices[j + k];
				if (index < 0 || index >= count) {
					return ERR_INVALID_DATA;
				}
				face[k] = s.start + index;
			}
			triangles.push_back(face);
		}
		for (const Vector3 &v : s.vertices) {
			if (!v.is_finite()) {
				return ERR_INVALID_DATA;
			}
		}
		s.update_frame();
		rest.append_array(s.vertices);
		if (format & Mesh::ARRAY_FORMAT_NORMAL) {
			s.authored = true;
			frame_delta.resize(rest.size());
			PackedVector3Array imported = data[Mesh::ARRAY_NORMAL];
			if (imported.size() != count) {
				return ERR_INVALID_DATA;
			}
			for (int j = 0; j < count; ++j) {
				normals.push_back(usable_direction(imported[j]) ? imported[j].normalized() : s.normals[j]);
			}
		} else {
			normals.append_array(s.normals);
		}
		s.bind_tangents = s.tangents;
		if (format & Mesh::ARRAY_FORMAT_TANGENT) {
			PackedFloat32Array imported = data[Mesh::ARRAY_TANGENT];
			if (imported.size() != 4 * count) {
				return ERR_INVALID_DATA;
			}
			float *dst = s.bind_tangents.ptrw();
			for (int j = 0; j < count; ++j) {
				const float *t = imported.ptr() + 4 * j;
				Vector3 dir(t[0], t[1], t[2]);
				if (usable_direction(dir)) {
					dir.normalize();
					for (int k = 0; k < 3; ++k) {
						dst[4 * j + k] = dir[k];
					}
					dst[4 * j + 3] = t[3] < 0 ? -1 : 1;
				}
			}
		}
		if (!morph_weights.is_empty()) {
			auto shapes = p_source->surface_get_blend_shape_arrays(i);
			if (shapes.size() != morph_weights.size()) {
				return ERR_INVALID_DATA;
			}
			for (int j = 0; j < shapes.size(); ++j) {
				Array shape = shapes[j];
				if (shape.size() != Mesh::ARRAY_MAX) {
					return ERR_INVALID_DATA;
				}
				auto &m = s.morphs.emplace_back();
				m.vertices = shape[Mesh::ARRAY_VERTEX];
				m.normals = shape[Mesh::ARRAY_NORMAL];
				m.tangents = shape[Mesh::ARRAY_TANGENT];
				if (m.vertices.size() != count || (!m.normals.is_empty() && m.normals.size() != count) || (!m.tangents.is_empty() && m.tangents.size() != count * 4)) {
					return ERR_INVALID_DATA;
				}
			}
		}
		s.animated_tangents = s.bind_tangents;
		s.initial = std::make_shared<InitialSurface>();
		s.initial->arrays = data;
	}
	if (!frame_delta.empty()) {
		frame_delta.resize(rest.size());
	}
	positions = rest;
	animated = rest;
	animated_normals = normals;
	simulated.resize(rest.size());
	bounds = p_source->get_aabb();
	return p_snapshot_only ? OK : materialize(p_source, r_target);
}

Array DynamicSurfaceWriter::build_inputs() const {
	Array inputs{ rest };
	for (const auto &surface : surfaces) {
		inputs.push_back(Array{ surface.start, surface.indices, surface.bones, surface.weights });
	}
	return inputs;
}

Error DynamicSurfaceWriter::materialize(const Ref<Mesh> &p_source, Ref<ArrayMesh> &r_target) {
	Ref<ArrayMesh> copy;
	copy.instantiate();
	for (int i = 0; i < morph_weights.size(); ++i) {
		copy->add_blend_shape(p_source->get_blend_shape_name(i));
	}
	copy->set_blend_shape_mode(Mesh::BLEND_SHAPE_MODE_RELATIVE);
	Ref<ArrayMesh> array_source = p_source;
	for (int i = 0; i < int(surfaces.size()); ++i) {
		Surface &s = surfaces[i];
		if (!s.initial) {
			return ERR_INVALID_DATA;
		}
		RenderingServerTypes::SurfaceData gpu_layout;
		auto &layout = gpu ? gpu_layout : s.initial->data;
		if (layout.vertex_count == 0) {
			Array data = s.initial->arrays.duplicate(false);
			if (data.size() != Mesh::ARRAY_MAX) {
				return ERR_INVALID_DATA;
			}
			data[Mesh::ARRAY_NORMAL] = s.normals;
			data[Mesh::ARRAY_TANGENT] = s.tangents;
			const uint64_t format = p_source->surface_get_format(i);
			constexpr uint64_t custom = ((uint64_t(1) << Mesh::ARRAY_COMPRESS_FLAGS_BASE) - 1) & ~((uint64_t(1) << Mesh::ARRAY_FORMAT_CUSTOM_BASE) - 1);
			// Same conversion as ArrayMesh::add_surface_from_arrays, once per
			// generation. Source LOD and shadow meshes assume a static silhouette.
			uint64_t flags = Mesh::ARRAY_FLAG_USE_DYNAMIC_UPDATE | (format & custom);
			if (gpu && !s.bones.is_empty()) {
				data[Mesh::ARRAY_BONES] = s.bones;
				data[Mesh::ARRAY_WEIGHTS] = s.weights;
				flags |= format & Mesh::ARRAY_FLAG_USE_8_BONE_WEIGHTS;
			}
			Array shapes;
			if (!morph_weights.is_empty()) {
				Array neutral;
				neutral.resize(Mesh::ARRAY_MAX);
				PackedVector3Array zero;
				zero.resize(s.vertices.size());
				zero.fill(Vector3());
				neutral[Mesh::ARRAY_VERTEX] = zero;
				neutral[Mesh::ARRAY_NORMAL] = s.normals;
				neutral[Mesh::ARRAY_TANGENT] = s.tangents;
				for (int j = 0; j < morph_weights.size(); ++j) {
					shapes.push_back(neutral);
				}
			}
			Error err = RS::get_singleton()->mesh_create_surface_data_from_arrays(&layout, RSE::PRIMITIVE_TRIANGLES, data, shapes, Dictionary(), flags);
			if (err != OK) {
				layout = RenderingServerTypes::SurfaceData();
				return err;
			}
			if (gpu) {
				s.original_skin = layout.skin_data;
			}
		}
		copy->add_surface(layout.format, Mesh::PRIMITIVE_TRIANGLES, layout.vertex_data, layout.attribute_data, layout.skin_data, layout.vertex_count,
				layout.index_data, layout.index_count, layout.aabb, layout.blend_shape_data, layout.bone_aabbs, layout.lods, layout.uv_scale);
		s.initial.reset();
		if (copy->get_surface_count() != i + 1) {
			return ERR_INVALID_DATA;
		}
		copy->surface_set_material(i, p_source->surface_get_material(i));
		if (array_source.is_valid()) {
			copy->surface_set_name(i, array_source->surface_get_name(i));
		}
	}
	r_target = copy;
	bounds = copy->get_aabb();
	return OK;
}

Vector3 *DynamicSurfaceWriter::begin_composition() {
	// Reuse the previous output, detaching only when a caller still holds
	// a readback or when positions aliases the initial rest snapshot.
	DEV_ASSERT(positions.size() == animated.size());
	Vector3 *points = positions.ptrw();
	memcpy(points, animated.ptr(), animated.size() * sizeof(Vector3));
	simulated.fill(0);
	return points;
}

Error DynamicSurfaceWriter::pack() {
	for (int i = 0; i < int(surfaces.size()); ++i) {
		Surface &s = surfaces[i];
		// Write the simulated base mesh. The renderer adds the
		// active shape. Never inject shape offsets into the solver history.
		if (!s.morphs.empty() && !s.shape_delta.is_empty()) {
			auto *display = positions.ptrw() + s.start;
			for (int j = 0; j < s.vertices.size(); ++j) {
				// Moving vertices follow the renderer center. Only native
				// vertices receive the original bones' rotation of the morph.
				display[j] += simulated[s.start + j] > 0 ? s.morphed[j] - rest[s.start + j] : s.shape_delta[j];
			}
		}
		memcpy(s.vertices.ptrw(), positions.ptr() + s.start, s.vertices.size() * sizeof(Vector3));
		bool rebuild = !s.authored;
		for (int j = 0; !rebuild && j < s.vertices.size(); ++j) {
			const int src = s.start + j;
			rebuild = simulated[src] > 0 && frame_delta[src].length_squared() == 0;
		}
		const Vector3 *display_normals = s.display_normals.is_empty() ? animated_normals.ptr() + s.start : s.display_normals.ptr();
		if (rebuild) {
			s.update_frame(simulated.ptr() + s.start, display_normals);
		}
		if (s.authored) {
			// UV splits retain independent tangents and handedness. Welded
			// copies receive the same rotation, not separate half-face normals.
			Vector3 *dst = s.normals.ptrw();
			float *tangent = s.tangents.ptrw();
			for (int j = 0; j < s.vertices.size(); ++j) {
				const int src = s.start + j;
				const Quaternion &q = frame_delta[src];
				if (rebuild && (simulated[src] <= 0 || q.length_squared() == 0)) {
					continue;
				}
				const float *t = s.animated_tangents.ptr() + 4 * j;
				const Vector3 n = display_normals[j];
				const Vector3 a(t[0], t[1], t[2]);
				const bool active = simulated[src] > 0;
				dst[j] = active ? q.xform(n) : n;
				Vector3 x = (active ? q.xform(a) : a).slide(dst[j]);
				x = usable_direction(x) ? x.normalized() : dst[j].get_any_perpendicular().normalized();
				for (int k = 0; k < 3; ++k) {
					tangent[4 * j + k] = x[k];
				}
				tangent[4 * j + 3] = t[3];
			}
		}
		AABB box, display_box;
		if (gpu && !s.bones.is_empty()) {
			const int stride = s.bones.size() / s.vertices.size();
			if (s.original_skin.size() != s.bones.size() * 4 || s.morphed.size() != s.vertices.size()) {
				return ERR_INVALID_DATA;
			}
			s.skin_buffer = s.original_skin;
			auto *skin = reinterpret_cast<uint16_t *>(s.skin_buffer.ptrw());
			Vector3 *v = s.vertices.ptrw(), *n = s.normals.ptrw();
			float *t = s.tangents.ptrw();
			display_box.position = v[0];
			for (int j = 0; j < s.vertices.size(); ++j) {
				display_box.expand_to(v[j]);
				if (simulated[s.start + j] <= 0) {
					v[j] = s.morphed[j];
					n[j] = s.morphed_normals[j];
					memcpy(t + j * 4, s.morphed_tangents.ptr() + 4 * j, 4 * sizeof(float));
					continue;
				}
				// The extra slot duplicates bind zero. Cancel it in the
				// upload only. Solver and readback stay in display space.
				uint16_t *row = skin + j * stride * 2;
				std::fill(row, row + stride * 2, uint16_t(0));
				row[0] = uint16_t(rigid_slot);
				row[stride] = 65535;
				v[j] = rigid_inverse.xform(v[j]);
				// Undo skeleton.glsl's direct matrix multiplication of both xyz
				// vectors. The shader leaves tangent.w unchanged, even for reflections.
				n[j] = rigid_inverse.basis.xform(n[j]).normalized();
				Vector3 dir = rigid_inverse.basis.xform(Vector3(t[j * 4], t[j * 4 + 1], t[j * 4 + 2])).normalized();
				for (int k = 0; k < 3; ++k) {
					t[4 * j + k] = dir[k];
				}
			}
		}
		Error err = ClothDynamicMesh::pack(s.buffer, box, s.vertices, s.normals, s.tangents);
		if (err != OK) {
			return err;
		}
		if (gpu && !s.bones.is_empty()) {
			box = display_box.grow(MAX(real_t(CMP_EPSILON), display_box.size[display_box.size.max_axis_index()] * real_t(2 * FLT_EPSILON)));
		}
		bounds = i == 0 ? box : bounds.merge(box);
	}
	return OK;
}

Error DynamicSurfaceWriter::commit(ArrayMesh *p_target) {
	if (p_target->get_surface_count() != int(surfaces.size())) {
		return ERR_INVALID_DATA;
	}
	for (int i = 0; i < int(surfaces.size()); ++i) {
		Error err = ClothDynamicMesh::validate_layout(p_target, i, surfaces[i].vertices.size());
		if (err != OK) {
			return err;
		}
	}
	uploaded = 0;
	for (int i = 0; i < int(surfaces.size()); ++i) {
		auto &s = surfaces[i];
		auto submit = [&](const Vector<uint8_t> &data, Vector<uint8_t> &last, bool skin) {
			if (!skin && !use_partial_upload) {
				p_target->surface_update_vertex_region(i, 0, data);
				uploaded += data.size();
				return;
			}
			if (data.is_empty()) {
				return;
			}
			// Positions and packed directions occupy separate contiguous streams.
			const bool compare = last.size() == data.size();
			const int streams = compare && !skin ? 2 : 1;
			const int split = s.vertices.size() * 12;
			for (int stream = 0; stream < streams; ++stream) {
				int a = stream == 0 ? 0 : split;
				int b = stream + 1 == streams ? data.size() : split;
				if (compare) {
					while (a < b && memcmp(data.ptr() + a, last.ptr() + a, 4) == 0) {
						a += 4;
					}
					while (b > a && memcmp(data.ptr() + b - 4, last.ptr() + b - 4, 4) == 0) {
						b -= 4;
					}
				}
				if (a == b) {
					continue;
				}
				const Vector<uint8_t> region = b - a == data.size() ? data : data.slice(a, b);
				if (skin) {
					p_target->surface_update_skin_region(i, a, region);
				} else {
					p_target->surface_update_vertex_region(i, a, region);
				}
				uploaded += b - a;
			}
			last = data;
		};
		submit(s.buffer, s.submitted, false);
		submit(s.skin_buffer, s.submitted_skin, true);
	}
	p_target->set_custom_aabb(bounds);
	return OK;
}

Quaternion DynamicSurfaceWriter::skin_rotation(int p_source) const {
	for (const Surface &s : surfaces) {
		const int i = p_source - s.start;
		if (i < 0 || i >= s.vertices.size()) {
			continue;
		}
		const float *t = (s.bones.is_empty() ? s.bind_tangents : s.animated_tangents).ptr() + 4 * i;
		const Vector3 x = s.pose_tangents.is_empty() ? Vector3(t[0], t[1], t[2]) : s.pose_tangents[i];
		const Vector3 z = animated_normals[p_source];
		const Vector3 tangent = frame_tangent(x, z);
		return Basis(tangent, z.cross(tangent), z).get_rotation_quaternion();
	}
	return Quaternion();
}

Error DynamicSurfaceWriter::sample(const Vector<Transform3D> &p_matrices) {
	if (gpu) {
		rigid_bind = 0;
		while (rigid_bind < p_matrices.size() && (!p_matrices[rigid_bind].is_finite() || Math::abs(p_matrices[rigid_bind].basis.determinant()) < CMP_EPSILON)) {
			++rigid_bind;
		}
		if (rigid_bind == p_matrices.size()) {
			return ERR_INVALID_DATA;
		}
		rigid_inverse = p_matrices[rigid_bind].affine_inverse();
		rigid_slot = p_matrices.size();
	}
	Vector3 *pos = animated.ptrw(), *norm = animated_normals.ptrw();
	for (Surface &surface : surfaces) {
		if (gpu || !surface.morphs.empty()) {
			const int n = surface.vertices.size();
			surface.morphed.resize(n);
			if (!surface.morphs.empty()) {
				surface.shape_delta.resize(n);
			}
			surface.morphed_normals.resize(n);
			surface.morphed_tangents = surface.bind_tangents;
			auto *v = surface.morphed.ptrw(), *normal = surface.morphed_normals.ptrw();
			float *t = surface.morphed_tangents.ptrw();
			for (int i = 0; i < n; ++i) {
				const int src = surface.start + i;
				v[i] = rest[src];
				normal[i] = normals[src];
				for (int j = 0; j < morph_weights.size(); ++j) {
					const auto &m = surface.morphs[j];
					const float w = morph_weights[j];
					if (!w) {
						continue;
					}
					v[i] += (m.vertices[i] - (normalized_shapes ? rest[src] : Vector3())) * w;
					if (!m.normals.is_empty()) {
						normal[i] += (m.normals[i] - (normalized_shapes ? normals[src] : Vector3())) * w;
					}
					if (!m.tangents.is_empty()) {
						for (int k = 4 * i; k < 4 * i + 3; ++k) {
							t[k] += (m.tangents[k] - (normalized_shapes ? surface.bind_tangents[k] : 0)) * w;
						}
					}
				}
				if (!v[i].is_finite() || !normal[i].is_finite()) {
					return ERR_INVALID_DATA;
				}
				normal[i] = usable_direction(normal[i]) ? normal[i].normalized() : normals[src];
				// GPU native vertices bypass the CPU skinning loop. Prepare their frame here too.
				float *xyz = t + 4 * i;
				const Vector3 dir = frame_tangent(Vector3(xyz[0], xyz[1], xyz[2]), normal[i]);
				for (int k = 0; k < 3; ++k) {
					xyz[k] = dir[k];
				}
				pos[src] = rest[src];
				if (!surface.morphs.empty()) {
					surface.shape_delta.write[i] = v[i] - rest[src];
				}
				norm[src] = normals[src];
			}
			if (!surface.morphs.empty()) {
				surface.display_normals = surface.morphed_normals;
			}
			surface.animated_tangents = surface.morphed_tangents;
		}
		if (surface.bones.is_empty()) {
			continue;
		}
		const bool shaped = !surface.morphs.empty();
		if (shaped) {
			surface.pose_tangents.resize(surface.vertices.size());
		}
		float *tangents = surface.animated_tangents.ptrw();
		const int stride = surface.bones.size() / surface.vertices.size();
		for (int i = 0; i < surface.vertices.size(); ++i) {
			int src = surface.start + i;
			Vector3 vertex, normal, tangent, delta, pose_normal, pose_tangent;
			const float *bind = surface.bind_tangents.ptr() + 4 * i;
			const float *t = (surface.morphed.is_empty() ? surface.bind_tangents : surface.morphed_tangents).ptr() + 4 * i;
			const Vector3 bind_tangent(t[0], t[1], t[2]);
			for (int k = 0; k < stride; ++k) {
				int slot = surface.bones[i * stride + k];
				float w = surface.weights[i * stride + k];
				if (w == 0) {
					continue;
				}
				if (slot < 0 || slot >= p_matrices.size()) {
					return ERR_INVALID_DATA;
				}
				const Transform3D &matrix = p_matrices[slot];
				vertex += matrix.xform(rest[src]) * w;
				if (!surface.morphs.empty()) {
					delta += matrix.basis.xform(surface.morphed[i] - rest[src]) * w;
					pose_normal += matrix.basis.xform(normals[src]) * w;
					pose_tangent += matrix.basis.xform(Vector3(bind[0], bind[1], bind[2])) * w;
				}
				normal += matrix.basis.xform(surface.morphed.is_empty() ? normals[src] : surface.morphed_normals[i]) * w;
				tangent += matrix.basis.xform(bind_tangent) * w;
			}
			if (!vertex.is_finite() || !normal.is_finite()) {
				return ERR_INVALID_DATA;
			}
			pos[src] = vertex;
			const Vector3 display_normal = usable_direction(normal) ? normal.normalized() : normals[src];
			if (shaped) {
				surface.shape_delta.write[i] = delta;
				surface.display_normals.write[i] = display_normal;
				norm[src] = usable_direction(pose_normal) ? pose_normal.normalized() : normals[src];
				surface.pose_tangents.write[i] = frame_tangent(pose_tangent, norm[src]);
			} else {
				norm[src] = display_normal;
			}
			tangent = frame_tangent(tangent, display_normal);
			for (int k = 0; k < 3; ++k) {
				tangents[4 * i + k] = tangent[k];
			}
			tangents[4 * i + 3] = t[3];
		}
	}
	return OK;
}
