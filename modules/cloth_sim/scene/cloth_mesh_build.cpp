/**************************************************************************/
/*  cloth_mesh_build.cpp                                                  */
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

#include "cloth_mesh_3d.h"
#include "cloth_space.h"

#include "core/config/engine.h"
#include "core/object/callable_mp.h"
#include "scene/3d/mesh_instance_3d.h"
#include "scene/3d/skeleton_3d.h"

#include <algorithm>

Error ClothMesh3D::prepare_targets(MeshInstance3D *target, ClothTarget &result, bool snapshot_only) const {
	if (secondary_owners.has(target->get_instance_id())) {
		return ERR_ALREADY_IN_USE;
	}
	if (additional_targets.is_empty()) {
		return result.prepare(target, snapshot_only, gpu_skinning);
	}
	Vector<MeshInstance3D *> nodes;
	nodes.push_back(target);
	for (const String &path : additional_targets) {
		auto *node = Object::cast_to<MeshInstance3D>(get_node_or_null(NodePath(path)));
		if (!node || nodes.has(node) || !node->is_inside_tree() || node->get_world_3d() != get_world_3d()) {
			return ERR_INVALID_PARAMETER;
		}
		if (owners.has(node->get_instance_id()) || secondary_owners.has(node->get_instance_id())) {
			return ERR_ALREADY_IN_USE;
		}
		nodes.push_back(node);
	}
	return result.join(nodes, gpu_skinning, snapshot_only);
}

Error ClothMesh3D::capture(MeshInstance3D *p_target, const ClothTarget &p_group, cloth_sim::SurfaceInput &r_input, std::vector<int> &r_sources, PackedByteArray *r_key) const {
	const auto &writer = p_group.writer;
	const int count = writer.rest.size();
	const Basis basis = p_target->get_global_transform().basis;
	if (!basis.is_finite() || !basis.is_conformal() || Math::abs(basis.determinant()) <= CMP_EPSILON) {
		return ERR_INVALID_PARAMETER;
	}
	const real_t scale = basis.get_column(1).length();
	if ((!motion_mask.is_empty() && motion_mask.size() != count) || (!weights.is_empty() && weights.size() != count)) {
		return ERR_INVALID_DATA;
	}
	std::vector<int> local(count, -1);
	real_t top = -1e30f;
	for (int i = 0; i < count; ++i) {
		if (!weights.is_empty()) {
			float w = weights[i];
			if (!Math::is_finite(w) || w < 0 || w > 1) {
				return ERR_INVALID_DATA;
			}
			if (w == 0) {
				continue;
			}
		}
		top = MAX(top, writer.rest[i].y);
		local[i] = int(r_sources.size());
		r_sources.push_back(i);
		r_input.vertices.push_back(cloth_sim::pack(writer.rest[i] * scale));
	}
	if (r_sources.empty()) {
		return ERR_INVALID_DATA;
	}
	for (auto f : writer.triangles) {
		for (int &i : f) {
			i = local[i];
		}
		if (f[0] >= 0 && f[1] >= 0 && f[2] >= 0) {
			r_input.faces.push_back(f);
		}
	}
	if (fixed_indices.is_empty()) {
		for (int i : r_sources) {
			if (top - writer.rest[i].y <= CMP_EPSILON) {
				r_input.pins.push_back(local[i]);
			}
		}
	} else {
		for (int i : fixed_indices) {
			if (i < 0 || i >= count || local[i] < 0) {
				return ERR_INVALID_DATA;
			}
			r_input.pins.push_back(local[i]);
		}
	}
	r_input.weld = weld_distance;
	r_input.reduction = reduction_distance;
	r_input.staged = reduction_mode == 1;
	if (r_key) {
		Array inputs{ reduction_mode ? "cloth-proxy-staged-3" : "cloth-proxy-2", scale, weights, fixed_indices, weld_distance, reduction_distance, writer.build_inputs(), rig_signature(p_group) };
		if (reduction_mode) {
			inputs.push_back(reduction_mode);
		}
		*r_key = ClothBakeData::fingerprint(inputs);
		if (r_key->is_empty()) {
			return ERR_INVALID_DATA;
		}
	}
	return OK;
}

Error ClothMesh3D::snapshot(Job &r_job) const {
	if (!is_inside_tree()) {
		return ERR_UNCONFIGURED;
	}
	auto *target = Object::cast_to<MeshInstance3D>(get_node_or_null(target_path));
	if (!target || !target->is_inside_tree() || target->get_world_3d() != get_world_3d()) {
		return ERR_UNCONFIGURED;
	}
	const ObjectID id = target->get_instance_id();

	if (auto *existing = owners.getptr(id)) {
		if (!(*existing)->matches(target)) {
			return ERR_BUSY;
		}
		return capture(target, **existing, r_job.input, r_job.selected, &r_job.key);
	}
	if (target->get_mesh().is_null()) {
		return ERR_UNCONFIGURED;
	}

	ClothTarget temporary;
	Error err = prepare_targets(target, temporary, true);
	return err == OK ? capture(target, temporary, r_job.input, r_job.selected, &r_job.key) : err;
}

PackedInt32Array ClothMesh3D::get_weld_map(const PackedVector3Array &p_points, real_t p_scale) const {
	if (!Math::is_finite(p_scale) || p_scale <= 0) {
		return {};
	}
	std::vector<cloth_sim::Vec> points;
	points.reserve(p_points.size());
	for (const Vector3 &v : p_points) {
		points.push_back(cloth_sim::pack(v * p_scale));
	}
	int count;
	const auto map = cloth_sim::ClothBuildData::weld_vertices(points, weld_distance, count);
	PackedInt32Array result;
	result.resize(map.size());
	std::copy(map.begin(), map.end(), result.ptrw());
	return result;
}

Dictionary ClothMesh3D::get_proxy_preview() const {
	Job job;
	if (snapshot(job) != OK || !job.result.build(job.input)) {
		return {};
	}
	auto *target = Object::cast_to<MeshInstance3D>(get_node_or_null(target_path));
	const Transform3D local = get_global_transform().affine_inverse() * target->get_global_transform();
	const real_t scale = target->get_global_transform().basis.get_column(1).length();
	const auto &model = *job.result.topology;
	PackedVector3Array positions;
	PackedFloat32Array depths;
	PackedInt32Array edges;
	positions.resize(model.parent.size());
	positions.fill(Vector3());
	for (size_t i = 0; i < job.result.mapping.size(); ++i) {
		const auto &m = job.result.mapping[i];
		const auto &v = job.input.vertices[i];
		positions.write[m.representative] += local.xform(Vector3(v.x, v.y, v.z) / scale) * m.center_weight;
	}
	for (float depth : model.depth) {
		depths.push_back(depth);
	}
	for (const auto &e : model.edges) {
		edges.push_back(e[0]);
		edges.push_back(e[1]);
	}
	Dictionary result;
	PackedVector3Array normals, tangents;
	normals.resize(positions.size());
	normals.fill(Vector3());
	tangents.resize(positions.size());
	tangents.fill(Vector3());
	for (const auto &f : model.triangles) {
		const Vector3 edge = positions[f[1]] - positions[f[0]];
		const Vector3 n = (positions[f[2]] - positions[f[0]]).cross(edge);
		for (int i : f) {
			normals.write[i] += n;
			tangents.write[i] += edge;
		}
	}
	PackedByteArray limits;
	limits.resize(positions.size());
	limits.fill(1);
	if (!motion_mask.is_empty()) {
		for (size_t i = 0; i < job.selected.size(); ++i) {
			if (!motion_mask[job.selected[i]]) {
				limits.write[job.result.mapping[i].representative] = 0;
			}
		}
	}
	for (int i = 0; i < positions.size(); ++i) {
		const Vector3 n = normals[i].normalized();
		normals.write[i] = n;
		tangents.write[i] = tangents[i].slide(n).normalized();
	}
	result["motion_mask"] = limits;
	result["normals"] = normals;
	result["tangents"] = tangents;
	result["positions"] = positions;
	result["depth"] = depths;
	result["edges"] = edges;
	return result;
}

Error ClothMesh3D::bake() {
	Job job;
	Error err = snapshot(job);
	if (err != OK) {
		return err;
	}
	if (!job.result.build(job.input)) {
		return ERR_INVALID_DATA;
	}
	Ref<ClothBakeData> resource;
	resource.instantiate();
	resource->store(job.key, job.result);
	if (resource->get_data().is_empty()) {
		return ERR_INVALID_DATA;
	}
	set_bake_data(resource);
	return OK;
}

HashMap<ObjectID, std::weak_ptr<ClothTarget>> ClothMesh3D::pending_targets;

ClothMesh3D::~ClothMesh3D() {
	if (!jobs.empty()) {
		retire_jobs(true);
	}
	clear_pending();
}

Array ClothMesh3D::rig_signature(const ClothTarget &p_target) const {
	Array signature;
	if (!p_target.parts.empty()) {
		for (const auto &part : p_target.parts) {
			signature.push_back(rig_signature(*part.target));
		}
		return signature;
	}
	if (p_target.skin.is_null()) {
		return signature;
	}
	auto *rig = Object::cast_to<Skeleton3D>(ObjectDB::get_instance(p_target.rig_id));
	if (!rig) {
		return signature;
	}
	for (int i = 0; i < rig->get_bone_count(); ++i) {
		signature.push_back(Array{ rig->get_bone_name(i), rig->get_bone_parent(i), rig->get_bone_rest(i) });
	}
	for (int i = 0; i < p_target.skin->get_bind_count(); ++i) {
		signature.push_back(Array{ p_target.skin->get_bind_name(i), p_target.skin->get_bind_bone(i), p_target.skin->get_bind_pose(i) });
	}
	return signature;
}

void ClothMesh3D::mark_dirty() {
	dirty = true;
	if (auto *slot = pending_targets.getptr(pending_id)) {
		if (slot->lock() == pending) {
			pending_targets.erase(pending_id);
		}
	}
}

void ClothMesh3D::clear_pending() {
	ready.reset();
	if (!pending) {
		return;
	}
	Callable changed = callable_mp(this, &ClothMesh3D::mark_dirty);
	pending->source->disconnect_changed(changed);
	if (pending->skin.is_valid()) {
		pending->skin->disconnect_changed(changed);
	}
	pending.reset();
	if (auto *slot = pending_targets.getptr(pending_id)) {
		if (slot->expired() || owners.has(pending_id)) {
			pending_targets.erase(pending_id);
		}
	}
	pending_id = ObjectID();
	pending_rig.clear();
}

bool ClothMesh3D::pending_matches(MeshInstance3D *p_target) const {
	if (!pending || dirty || !p_target || !p_target->is_inside_tree() || p_target->get_instance_id() != pending_id || p_target->get_world_3d() != get_world_3d()) {
		return false;
	}
	if (!pending->matches(p_target) || (pending->parts.empty() && pending->source->get_surface_count() != pending->writer.surface_count())) {
		return false;
	}
	if (!pending->parts.empty()) {
		if (pending->parts.size() != size_t(additional_targets.size() + 1)) {
			return false;
		}
		const auto base = p_target->get_global_transform();
		if (Math::abs(base.basis.determinant()) < CMP_EPSILON) {
			return false;
		}
		for (size_t i = 1; i < pending->parts.size(); ++i) {
			const auto &part = pending->parts[i];
			auto *node = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(part.id));
			if (!node || node != get_node_or_null(NodePath(additional_targets[i - 1])) ||
					!part.local.is_equal_approx(base.affine_inverse() * node->get_global_transform())) {
				return false;
			}
		}
	}
	if (!Math::is_equal_approx(pending_scale, p_target->get_global_transform().basis.get_column(1).length())) {
		return false;
	}
	if (!pending->parts.empty() && pending_rig != rig_signature(*pending)) {
		return false;
	}
	if (pending->skin.is_valid()) {
		auto *rig = p_target->get_node_or_null(pending->path);
		if (!rig || rig->get_instance_id() != pending->rig_id || pending_rig != rig_signature(*pending)) {
			return false;
		}
	}
	return true;
}

ClothSource::Key ClothMesh3D::build_variant(const ClothTarget &p_target, real_t p_scale) const {
	// Source identity and invalidation belong to the snapshot. Compare bind
	// data, all selection settings and the actual (copy-on-write) bake bytes.
	// Rotation can perturb the axis length by a few ULPs. Only the
	// in-memory scale follows pending_matches(), never the bake bytes.
	return { p_scale, Array{ weights, fixed_indices, weld_distance, reduction_distance, reduction_mode, rig_signature(p_target), bake_data.is_valid(), bake_data.is_valid() ? bake_data->get_data() : PackedByteArray() } };
}

Error ClothMesh3D::prepare_job(MeshInstance3D *p_target, ClothTarget &p_group, real_t p_scale, Job &r_job) const {
	r_job.ticket = generation;
	if (p_group.decoded.is_valid()) {
		if (p_group.decoded->dirty.load()) {
			return ERR_BUSY;
		}
		r_job.variant = build_variant(p_group, p_scale);
		if (auto *entry = p_group.decoded->find_variant(r_job.variant)) {
			r_job.reused = entry->proxy.lock();
			r_job.selected = entry->selected;
			r_job.from_bake = bake_data.is_valid();
			return OK;
		}
	}
	Error err = capture(p_target, p_group, r_job.input, r_job.selected, bake_data.is_valid() ? &r_job.key : nullptr);
	if (err == OK && bake_data.is_valid()) {
		r_job.from_bake = bake_data->load_proxy(r_job.key, r_job.input, r_job.result);
	}
	return err;
}

Error ClothMesh3D::request_build() {
	release();
	if (!enabled || !is_inside_tree()) {
		return ERR_UNCONFIGURED;
	}
	auto *target = Object::cast_to<MeshInstance3D>(get_node_or_null(target_path));
	if (!target || !target->is_inside_tree() || target->get_world_3d() != get_world_3d()) {
		return ERR_UNCONFIGURED;
	}
	pending_id = target->get_instance_id();
	if (auto *existing = owners.getptr(pending_id); existing && !(*existing)->matches(target)) {
		detach_replaced(**existing);
	}
	if (auto *existing = owners.getptr(pending_id)) {
		pending = *existing;
	} else {
		if (auto *slot = pending_targets.getptr(pending_id)) {
			pending = slot->lock();
		}
		if (!pending || !pending->matches(target) || !additional_targets.is_empty() || !pending->parts.empty() ||
				(pending->writer.skinned && pending->writer.gpu != gpu_skinning)) {
			auto candidate = std::make_shared<ClothTarget>();
			Error err = prepare_targets(target, *candidate, true);
			if (err != OK) {
				pending.reset();
				return err;
			}
			pending = candidate;
			pending_targets.insert(pending_id, pending);
		}
	}
	dirty = false;
	Callable changed = callable_mp(this, &ClothMesh3D::mark_dirty);
	pending->source->connect_changed(changed);
	if (pending->skin.is_valid()) {
		pending->skin->connect_changed(changed);
	}
	pending_scale = target->get_global_transform().basis.get_column(1).length();
	pending_rig = rig_signature(*pending);
	auto job = std::make_unique<Job>();
	Error err = prepare_job(target, *pending, pending_scale, *job);
	if (err != OK) {
		clear_pending();
		return err;
	}
	if (job->from_bake || job->reused) {
		ready = std::move(job);
		return OK;
	}
	job->task = WorkerThreadPool::get_singleton()->add_native_task([](void *p_job) {
		auto *work = static_cast<Job *>(p_job);
		if (!work->result.build(work->input)) {
			work->result = {};
		}
	},
			job.get(), false, "Cloth proxy");
	if (job->task < 0) {
		clear_pending();
		return ERR_CANT_CREATE;
	}
	jobs.push_back(std::move(job));
	loading = true;
	set_process_internal(true);
	return OK;
}

void ClothMesh3D::retire_jobs(bool p_wait) {
	auto *pool = WorkerThreadPool::get_singleton();
	for (size_t i = jobs.size(); i > 0; --i) {
		auto &job = *jobs[i - 1];
		if (!p_wait && !pool->is_task_completed(job.task)) {
			continue;
		}
		pool->wait_for_task_completion(job.task);
		if (!p_wait && job.ticket == generation) {
			loading = false;
			auto *target = Object::cast_to<MeshInstance3D>(get_node_or_null(target_path));
			if (job.result.topology && pending_matches(target)) {
				ready = std::move(jobs[i - 1]);
			} else {
				++discarded;
				replaced = true;
				if (has_connections(SNAME("build_completed"))) {
					call_deferred("emit_signal", "build_completed", false);
				}
				clear_pending();
				diagnostic = "Discarded invalid or stale cloth build. Request another build before advancing.";
			}
		} else {
			++discarded;
		}
		jobs.erase(jobs.begin() + i - 1);
	}
	if (!p_wait && jobs.empty() && Engine::get_singleton()->is_editor_hint()) {
		set_process_internal(false);
	}
}
