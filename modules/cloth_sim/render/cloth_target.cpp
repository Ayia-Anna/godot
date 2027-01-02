/**************************************************************************/
/*  cloth_target.cpp                                                      */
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

#include "cloth_target.h"

#include "core/object/callable_mp.h"
#include "scene/3d/mesh_instance_3d.h"
#include "scene/3d/skeleton_3d.h"
#include "servers/rendering/rendering_server.h"

#include <algorithm>

// Only accessed during main-thread attachment/release. The changed signal
// may come from another thread, so it just marks that generation stale.
static HashMap<ObjectID, ClothSource *> live_sources;

void ClothSource::check_released() {
	if (!live_sources.is_empty()) {
		WARN_PRINT(vformat("%d cloth source snapshots still live at scheduler shutdown.", live_sources.size()));
	}
}

const ClothSource::VariantData *ClothSource::find_variant(const Key &p_key) {
	// Main thread only. Purge expired entries before choosing a victim.
	variants.erase(std::remove_if(variants.begin(), variants.end(), [](const VariantData &p_entry) {
		return p_entry.proxy.expired();
	}),
			variants.end());
	for (const auto &entry : variants) {
		if (entry.key.matches(p_key)) {
			return &entry;
		}
	}
	return nullptr;
}

ClothSource::~ClothSource() {
	if (auto slot = live_sources.getptr(id); slot && *slot == this) {
		live_sources.erase(id);
	}
}

static MeshInstance3D *part_mesh(ObjectID id) {
	return Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(id));
}

Error ClothTarget::materialize() {
	if (output.is_valid()) {
		return OK;
	}
	if (parts.empty()) {
		return writer.materialize(source, output);
	}
	for (const auto &part : parts) {
		Error err = part.target->materialize();
		if (err != OK) {
			return err;
		}
	}
	output = parts.front().target->output;
	return OK;
}

Error ClothTarget::join(const Vector<MeshInstance3D *> &targets, bool gpu, bool snapshot_only) {
	for (auto *node : targets) {
		auto &part = parts.emplace_back();
		part.id = node->get_instance_id();
		part.target = std::make_shared<ClothTarget>();
		Error err = part.target->prepare(node, snapshot_only, gpu);
		if (err != OK) {
			return err;
		}
	}
	// Keep primary binding identity separate from the presence of skinned parts.
	path = parts.front().target->path;
	rig_id = parts.front().target->rig_id;
	writer.skinned = parts.front().target->writer.skinned;
	writer.gpu = parts.front().target->writer.gpu;
	for (const auto &part : parts) {
		has_skin_frames |= part.target->writer.skinned;
	}
	source = parts.front().target->source;
	output = parts.front().target->output;
	return sample_parts(targets[0], true);
}

Quaternion ClothTarget::skin_rotation(int p_source) const {
	if (parts.empty()) {
		return writer.skin_rotation(p_source);
	}
	for (const auto &part : parts) {
		const auto &w = part.target->writer;
		if (p_source < w.rest.size()) {
			return part.local.basis.get_rotation_quaternion() * w.skin_rotation(p_source);
		}
		p_source -= w.rest.size();
	}
	ERR_FAIL_V(Quaternion());
}

Error ClothTarget::sample_parts(MeshInstance3D *root, bool initial) {
	const Transform3D base = root->get_global_transform();
	if (Math::abs(base.basis.determinant()) <= CMP_EPSILON) {
		return ERR_INVALID_DATA;
	}
	int start = 0;
	for (auto &part : parts) {
		auto *mesh = part_mesh(part.id);
		if (!mesh || !mesh->is_inside_tree() || mesh->get_world_3d() != root->get_world_3d() || !part.target->matches(mesh)) {
			return ERR_BUSY;
		}
		part.local = base.affine_inverse() * mesh->get_global_transform();
		if (!part.local.is_finite() || !part.local.basis.is_conformal() || part.local.basis.determinant() <= CMP_EPSILON) {
			return ERR_INVALID_DATA;
		}
		Error err = part.target->sample(mesh);
		if (err != OK) {
			return err;
		}
		const auto &w = part.target->writer;
		if (initial) {
			for (auto face : w.triangles) {
				for (auto &idx : face) {
					idx += start;
				}
				writer.triangles.push_back(face);
			}
			for (const Vector3 &v : w.rest) {
				writer.rest.push_back(part.local.xform(v));
			}
			for (const Vector3 &normal : w.normals) {
				writer.normals.push_back(part.local.basis.xform(normal).normalized());
			}
			writer.animated.resize(writer.rest.size());
			writer.animated_normals.resize(writer.rest.size());
			writer.simulated.resize(writer.rest.size());
			writer.frame_delta.resize(writer.rest.size());
		}
		for (int i = 0; i < w.animated.size(); ++i) {
			writer.animated.write[start + i] = part.local.xform(w.animated[i]);
			writer.animated_normals.write[start + i] = part.local.basis.xform(w.animated_normals[i]).normalized();
		}
		const AABB box = part.local.xform(w.bounds);
		writer.bounds = start ? writer.bounds.merge(box) : box;
		start += w.rest.size();
	}
	if (initial) {
		writer.positions = writer.animated;
	}
	return OK;
}

Error ClothTarget::prepare(MeshInstance3D *p_target, bool p_snapshot_only, bool p_gpu) {
	source = p_target->get_mesh();
	if (source.is_null()) {
		return ERR_UNCONFIGURED;
	}
	Error err = OK;
	// ArrayMesh signals changes to vertex, skin and attribute regions.
	// Do not assume a procedural Mesh has the same invalidation contract.
	if (Object::cast_to<ArrayMesh>(source.ptr()) && source->get_script().is_null()) {
		const ObjectID id = source->get_instance_id();
		auto slot = live_sources.getptr(id);
		if (slot && !(*slot)->dirty.load()) {
			decoded = *slot;
			shared_source_hit = true;
		} else {
			decoded.instantiate();
			decoded->id = id;
			source->connect_changed(callable_mp(decoded.ptr(), &ClothSource::invalidate));
			err = decoded->snapshot.create(source, output, true);
			if (err != OK || decoded->dirty.load()) {
				return err == OK ? ERR_BUSY : err;
			}
			live_sources.insert(id, decoded.ptr());
		}
		writer = decoded->snapshot;
	} else {
		err = writer.create(source, output, true);
	}
	writer.gpu = p_gpu && writer.skinned;
	if (!p_snapshot_only && err == OK) {
		err = materialize();
	}
	has_skin_frames = writer.skinned;
	if (err != OK || !writer.skinned) {
		return err == OK ? sample(p_target) : err;
	}
	path = p_target->get_skeleton_path();
	explicit_skin = p_target->get_skin();
	Ref<SkinReference> ref = p_target->get_skin_reference();
	auto *rig = path.is_empty() ? nullptr : Object::cast_to<Skeleton3D>(p_target->get_node_or_null(path));
	if (!rig || ref.is_null()) {
		return ERR_UNCONFIGURED;
	}
	rig_id = rig->get_instance_id();
	skin = ref->get_skin();
	if (skin.is_null()) {
		return ERR_UNCONFIGURED;
	}
	if (writer.gpu) {
		if (skin->get_bind_count() < 1 || skin->get_bind_count() >= 65535) {
			return ERR_UNAVAILABLE;
		}
		private_skin = skin->duplicate();
		private_skin->add_bind(skin->get_bind_bone(0), skin->get_bind_pose(0));
		private_skin->set_bind_name(skin->get_bind_count(), skin->get_bind_name(0));
	}
	return sample(p_target);
}

Error ClothTarget::sample(MeshInstance3D *p_target, bool *r_unchanged) {
	if (!parts.empty()) {
		if (r_unchanged) {
			*r_unchanged = false;
		}
		return sample_parts(p_target, false);
	}
	if (r_unchanged) {
		*r_unchanged = published;
	}
	bool morph_changed = false;
	for (int i = 0; i < writer.morph_weights.size(); ++i) {
		const float w = p_target->get_blend_shape_value(i);
		if (!Math::is_finite(w)) {
			return ERR_INVALID_DATA;
		}
		morph_changed |= writer.morph_weights[i] != w;
		writer.morph_weights.write[i] = w;
	}
	if (r_unchanged && morph_changed) {
		*r_unchanged = false;
	}
	if (!writer.skinned) {
		return morph_changed ? writer.sample(matrices) : OK;
	}
	auto *rig = Object::cast_to<Skeleton3D>(p_target->get_node_or_null(path));
	if (!rig || rig->get_instance_id() != rig_id || !rig->is_inside_tree() || rig->get_world_3d() != p_target->get_world_3d()) {
		return ERR_INVALID_PARAMETER;
	}
	// For a frozen target only the animated base can change. Compare the
	// actual skin matrices, since Skeleton3D's version is not a pose counter.
	bool unchanged = !morph_changed && r_unchanged && published && matrices.size() == skin->get_bind_count();
	matrices.resize(skin->get_bind_count());
	for (int i = 0; i < matrices.size(); ++i) {
		const StringName name = skin->get_bind_name(i);
		int bone = name == StringName() ? skin->get_bind_bone(i) : rig->find_bone(name);
		if (bone < 0 || bone >= rig->get_bone_count()) {
			return ERR_INVALID_DATA;
		}
		const Transform3D matrix = rig->get_bone_global_pose(bone) * skin->get_bind_pose(i);
		unchanged = unchanged && matrices[i] == matrix;
		matrices.write[i] = matrix;
	}
	if (r_unchanged) {
		*r_unchanged = unchanged;
	}
	return unchanged ? OK : writer.sample(matrices);
}

bool ClothTarget::matches(MeshInstance3D *p_target) const {
	if (!parts.empty()) {
		for (const auto &part : parts) {
			auto *node = part_mesh(part.id);
			if (!node || !node->is_inside_tree() || node->is_queued_for_deletion() ||
					node->get_world_3d() != p_target->get_world_3d() || !part.target->matches(node) ||
					(part.target->decoded.is_valid() && part.target->decoded->dirty.load())) {
				return false;
			}
			// A deferred submission may outlive a secondary skeleton, including
			// when the primary is unskinned and only a secondary has a binding.
			if (part.target->writer.skinned) {
				Node *rig = node->get_node_or_null(part.target->path);
				if (!rig || rig->is_queued_for_deletion() || rig->get_instance_id() != part.target->rig_id) {
					return false;
				}
			}
		}
		return p_target == part_mesh(parts.front().id);
	}
	if (p_target->get_mesh() != (published ? Ref<Mesh>(output) : source)) {
		return false;
	}
	if (!writer.skinned) {
		return true;
	}
	if (p_target->get_skin() != (published && writer.gpu ? private_skin : explicit_skin) || p_target->get_skeleton_path() != (published && !writer.gpu ? NodePath() : path)) {
		return false;
	}
	if (published) {
		return true;
	}
	Ref<SkinReference> ref = p_target->get_skin_reference();
	return ref.is_valid() && ref->get_skin() == skin;
}

void ClothTarget::restore(MeshInstance3D *p_target) {
	if (!parts.empty()) {
		for (auto &part : parts) {
			if (auto *node = part_mesh(part.id)) {
				part.target->restore(node);
			}
		}
		published = false;
		return;
	}
	if (!published) {
		return;
	}
	if (p_target->get_mesh() == output) {
		p_target->set_mesh(source);
		for (int i = 0; i < source->get_blend_shape_count(); ++i) {
			p_target->set_blend_shape_value(i, p_target->get_blend_shape_value(i));
		}
	}
	if (writer.gpu && p_target->get_skin() == private_skin) {
		p_target->set_skin(explicit_skin);
	}
	if (writer.skinned && !writer.gpu && p_target->get_skeleton_path().is_empty()) {
		p_target->set_skeleton_path(path);
	}
	published = false;
}

void ClothTarget::publish(MeshInstance3D *p_target) {
	if (!parts.empty()) {
		for (auto &part : parts) {
			if (auto *node = part_mesh(part.id)) {
				part.target->publish(node);
			}
		}
		published = true;
		return;
	}
	if (published || !matches(p_target)) {
		return;
	}
	if (writer.gpu) {
		p_target->set_skin(private_skin);
	} else if (writer.skinned) {
		p_target->set_skeleton_path(NodePath());
	}
	p_target->set_mesh(output);
	published = true;
}

Error ClothTarget::commit(MeshInstance3D *p_target) {
	if (!p_target || !matches(p_target)) {
		return ERR_BUSY;
	}
	if (!parts.empty()) {
		int start = 0;
		writer.uploaded = 0;
		for (auto &part : parts) {
			auto &w = part.target->writer;
			auto *dst = w.begin_composition();
			const Transform3D inv = part.local.affine_inverse();
			const Quaternion q = part.local.basis.get_rotation_quaternion();
			for (int j = 0; j < w.positions.size(); ++j, ++start) {
				dst[j] = inv.xform(writer.positions[start]);
				w.simulated.write[j] = writer.simulated[start];
				if (!w.frame_delta.empty()) {
					w.frame_delta[j] = q.inverse() * writer.frame_delta[start] * q;
				}
			}
			if (w.pack() != OK || part.target->commit(part_mesh(part.id)) != OK) {
				restore(p_target);
				return ERR_INVALID_DATA;
			}
			writer.uploaded += w.upload_bytes();
			if (!w.morph_weights.is_empty()) {
				for (int j = 0; j < w.positions.size(); ++j) {
					writer.positions.write[start - w.positions.size() + j] = part.local.xform(w.positions[j]);
				}
			}
		}
		published = true;
		++submissions;
		return OK;
	}
	if (writer.gpu && private_bind != writer.rigid_bind) {
		private_bind = writer.rigid_bind;
		const int slot = private_skin->get_bind_count() - 1;
		private_skin->set_bind_bone(slot, skin->get_bind_bone(private_bind));
		private_skin->set_bind_name(slot, skin->get_bind_name(private_bind));
		private_skin->set_bind_pose(slot, skin->get_bind_pose(private_bind));
	}
	Error err = writer.commit(output.ptr());
	if (err == OK) {
		++submissions;
		publish(p_target);
		// Keep the animation tracks on MeshInstance3D. The CPU has already
		// evaluated them once, with the position delta after cloth deformation.
		for (int i = 0; i < writer.morph_weights.size(); ++i) {
			RS::get_singleton()->instance_set_blend_shape_weight(p_target->get_instance(), i, 0);
		}
	} else {
		restore(p_target);
	}
	return err;
}
