/**************************************************************************/
/*  cloth_mesh_lifecycle.cpp                                              */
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

#include "cloth_collider_3d.h"
#include "cloth_mesh_3d.h"
#include "cloth_rig_modifier_3d.h"
#include "cloth_space.h"

#include "core/config/engine.h"
#include "core/object/callable_mp.h"
#include "core/object/class_db.h"
#include "scene/3d/mesh_instance_3d.h"
#include "scene/3d/skeleton_3d.h"

#include <chrono>

HashMap<ObjectID, std::shared_ptr<ClothTarget>> ClothMesh3D::owners;

void ClothMesh3D::detach_replaced(ClothTarget &p_group) {
	// A replacement invalidates the target, including sleeping manual peers.
	auto members = p_group.members;
	for (ObjectID id : members) {
		auto *piece = Object::cast_to<ClothMesh3D>(ObjectDB::get_instance(id));
		if (piece) {
			piece->release();
			piece->replaced = true;
		}
	}
}

void ClothMesh3D::reset_to_pose() {
	if (pending_count) {
		flush_pending_mesh_cloths();
	}
	ResetCache saved;
	auto *target = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(target_id));
	if (group && target && group->members.size() == 1 && group->parts.empty() && group->matches(target) &&
			group->decoded.is_valid() && !group->decoded->dirty.load()) {
		saved = { group, proxy, target_id, bind_scale, rig_signature(*group) };
		const auto &points = group->writer.animated;
		AABB box(points[0], Vector3());
		for (const Vector3 &point : points) {
			box.expand_to(point);
		}
		group->writer.bounds = box;
	}
	release();
	reset_cache = std::move(saved);
}

void ClothMesh3D::change_enabled() {
	// A disabled shared piece must leave the active membership, without
	// releasing another piece's writer or losing its own particle history.
	if (enabled && !group) {
		auto saved = parked_group.lock();
		parked_group.reset();
		auto *target = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(target_id));
		if (saved && target && saved->matches(target) && !saved->members.is_empty()) {
			for (ObjectID member : saved->members) {
				auto *other = Object::cast_to<ClothMesh3D>(ObjectDB::get_instance(member));
				if (!other || !other->enabled || other->update_clock != update_clock || other->use_partial_upload != use_partial_upload || other->gpu_skinning != gpu_skinning || other->driver_id != driver_id) {
					release();
					return;
				}
				for (int i : other->sources) {
					if (weights.is_empty() || (i < weights.size() && weights[i] > 0)) {
						release();
						return;
					}
				}
			}
			group = saved;
			group->members.push_back(get_instance_id());
			environment.state = ClothEnvironment::KEEP;
			return;
		}
	}
	if (!enabled && keep_on_disable && group && group->members.size() > 1 && !reset_pending) {
		if (pending_count) {
			flush_pending_mesh_cloths();
		}
		auto *target = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(target_id));
		if (group && target && group->matches(target)) {
			++generation;
			group->members.erase(get_instance_id());
			parked_group = group;
			publish_target(target, true);
			group.reset();
			return;
		}
	}
	if (keep_on_disable && group && group->members.size() == 1 && !reset_pending) {
		auto *target = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(target_id));
		if (target && group->matches(target) && (group->decoded.is_null() || !group->decoded->dirty.load())) {
			++generation;
			if (!enabled) {
				group->restore(target);
			}
			environment.state = ClothEnvironment::KEEP;
			return;
		}
	}
	release();
}

void ClothMesh3D::release() {
	reset_cache = {};
	parked_group.reset();
	++generation;
	last_anchor_id = ObjectID();
	pending_force = Vector3();
	pending_count = 0;
	collision_stats = {};
	// A completed build can be superseded before attach, including a
	// synchronous cache hit. Running jobs are counted by retire_jobs().
	if (ready) {
		++discarded;
	}
	clear_pending();
	loading = false;
	restore_preview = false;
	cache_hit = false;
	shared_proxy_hit = false;
	if (group) {
		auto *target = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(target_id));
		group->members.erase(get_instance_id());
		if (has_connections(SNAME("mesh_changed"))) {
			call_deferred("emit_signal", "mesh_changed", false);
		}
		if (group->members.is_empty()) {
			owners.erase(target_id);
			for (const auto &part : group->parts) {
				secondary_owners.erase(part.id);
			}
			if (target || !group->parts.empty()) {
				group->restore(target);
			}
		} else if (target && target->is_inside_tree() && group->matches(target) && group->published) {
			Node *ancestor = target;
			while (ancestor && !ancestor->is_queued_for_deletion()) {
				ancestor = ancestor->get_parent();
			}
			if (!ancestor) {
				submit_group(target, 0, false);
			}
		}
		group.reset();
	}
	target_id = ObjectID();
	native_pose.clear();
	custom_weights.clear();
	sources.clear();
	proxy = {};
	frames = {};
	displacement.clear();
	frame_rotations.clear();
	normal_sums.clear();
	input = cloth_sim::Input();
	const auto settings = chain.settings;
	chain = cloth_sim::Chain();
	chain.settings = settings;
	reset_pending = true;
	replaced = false;

	environment = ClothEnvironment();
}

Error ClothMesh3D::attach(MeshInstance3D *p_target, const Transform3D &p_world) {
	diagnostic = String();
	auto id = p_target->get_instance_id();
	auto *entry = owners.getptr(id);
	if (entry && !(*entry)->matches(p_target)) {
		detach_replaced(**entry);
		entry = nullptr;
	}
	auto shared = entry ? *entry : pending;
	// A synchronous sibling may claim the surface before a background
	// build is attached. Materialize the same snapshot in either order.
	if (!entry && !ready) {
		shared.reset();
		if (auto *slot = pending_targets.getptr(id)) {
			shared = slot->lock();
			if (shared && !shared->matches(p_target)) {
				shared.reset();
			}
		}
	}
	// Keep the weak proxy variant alive through prepare_job(), which rechecks
	// the complete selection and bake key. Active and pending owners win.
	ResetCache saved = std::move(reset_cache);
	if (!shared && !ready && saved.target && saved.id == id && saved.target->matches(p_target) &&
			!saved.target->decoded->dirty.load() && Math::is_equal_approx(saved.scale, p_world.basis.get_column(1).length())) {
		auto *rig = saved.target->skin.is_valid() ? p_target->get_node_or_null(saved.target->path) : nullptr;
		if (saved.target->skin.is_null() || (rig && rig->get_instance_id() == saved.target->rig_id && saved.rig == rig_signature(*saved.target))) {
			shared = std::move(saved.target);
		}
	}
	if (ready && (!pending_matches(p_target) || ready->ticket != generation)) {
		diagnostic = "Stale cloth build at attachment.";
		return ERR_BUSY;
	}
	if (secondary_owners.has(id)) {
		return ERR_ALREADY_IN_USE;
	}
	if (!ready && shared && !entry && (!shared->parts.empty() || !additional_targets.is_empty() || (shared->writer.skinned && shared->writer.gpu != gpu_skinning))) {
		shared.reset();
	}
	if (entry) {
		if (!additional_targets.is_empty() || !shared->parts.empty()) {
			return ERR_ALREADY_IN_USE;
		}
		for (ObjectID member : shared->members) {
			auto *other = Object::cast_to<ClothMesh3D>(ObjectDB::get_instance(member));
			if (!other || !other->enabled || other->update_clock != update_clock || other->use_partial_upload != use_partial_upload || other->gpu_skinning != gpu_skinning || other->driver_id != driver_id) {
				diagnostic = "All cloth pieces on one mesh must use the same clock.";
				return ERR_ALREADY_IN_USE;
			}
			for (int i : other->sources) {
				if (weights.is_empty() || (i < weights.size() && weights[i] > 0)) {
					diagnostic = vformat("Cloth pieces %s and %s overlap at vertex %d.", other->get_name(), get_name(), i);
					return ERR_ALREADY_IN_USE;
				}
			}
		}
	} else if (shared) {
		if (shared->output.is_null()) {
			Error err = shared->materialize();
			if (err != OK) {
				return err;
			}
		}
	} else {
		shared = std::make_shared<ClothTarget>();
		Error err = prepare_targets(p_target, *shared, false);
		if (err != OK) {
			diagnostic = "Check mesh surfaces, nonzero weights, uniform scale and skin bind slots.";
			return err;
		}
	}
	current_scale = bind_scale = p_world.basis.get_column(1).length();
	Job local;
	Job &job = ready ? *ready : local;
	if (!ready) {
		Error err = prepare_job(p_target, *shared, bind_scale, job);
		if (err != OK) {
			return err;
		}
		if (!job.reused && !job.from_bake && !job.result.build(job.input)) {
			return ERR_INVALID_DATA;
		}
	} else if (!job.variant.inputs.is_empty() && (shared->decoded.is_null() || shared->decoded->dirty.load() || !job.variant.matches(build_variant(*shared, bind_scale)))) {
		diagnostic = "Source or bake changed before cloth attachment.";
		return ERR_BUSY;
	}
	// Another target may have published the same proxy while this job was
	// running. Only verified bakes or builds without a bake can be shared.
	const bool cacheable = !job.variant.inputs.is_empty() && (job.from_bake || bake_data.is_null()) && !shared->decoded->dirty.load();
	if (ready && !job.reused && cacheable) {
		if (auto *entry = shared->decoded->find_variant(job.variant)) {
			job.reused = entry->proxy.lock();
		}
	}
	cache_hit = job.from_bake;
	shared_proxy_hit = bool(job.reused);
	proxy = job.reused ? job.reused : std::make_shared<const cloth_sim::Proxy>(std::move(job.result));
	sources = std::move(job.selected);
	if (!cache_hit && bake_data.is_valid()) {
		diagnostic = "Stale or invalid bake. Rebuilt from source.";
	} else if (!shared_proxy_hit && cacheable) {
		auto &entries = shared->decoded->variants;
		if (entries.size() >= 8) {
			entries.erase(entries.begin());
		}
		entries.push_back({ job.variant, proxy, sources });
	}
	if (ready) {
		clear_pending();
	}
	if (proxy->reduction_fallback) {
		diagnostic = "Reduction disconnected the surface. Using welded topology.";
	}
	for (auto &part : shared->parts) {
		if (part.id != id && (owners.has(part.id) || secondary_owners.has(part.id))) {
			return ERR_ALREADY_IN_USE;
		}
	}
	for (auto &part : shared->parts) {
		if (part.id != id) {
			secondary_owners.insert(part.id, id);
		}
	}
	target_id = id;
	group = shared;
	group->writer.use_partial_upload = use_partial_upload;
	for (auto &part : group->parts) {
		part.target->writer.use_partial_upload = use_partial_upload;
	}
	group->members.push_back(get_instance_id());
	if (has_connections(SNAME("build_completed"))) {
		call_deferred("emit_signal", "build_completed", true);
	}
	if (has_connections(SNAME("mesh_changed"))) {
		call_deferred("emit_signal", "mesh_changed", true);
	}
	if (!entry) {
		static uint64_t next_registration = 0;
		group->registration = ++next_registration;
		owners.insert(id, group);
		pending_targets.erase(id);
	}
	input.rotations.resize(group->has_skin_frames ? proxy->order.size() : 0);
	input.motion_mask.clear();
	if (!motion_mask.is_empty()) {
		input.motion_mask.resize(proxy->order.size(), 1);
		for (size_t i = 0; i < sources.size(); ++i) {
			if (!motion_mask[sources[i]]) {
				input.motion_mask[proxy->mapping[i].representative] = 0;
			}
		}
	}
	input.pose.resize(proxy->order.size());
	input.normals.resize(proxy->order.size());
	normal_sums.resize(proxy->order.size());
	displacement.resize(sources.size());
	if (!group->writer.frame_delta.empty()) {
		frame_rotations.resize(sources.size());
	}
	return OK;
}

Error ClothMesh3D::publish_target(MeshInstance3D *p_target, bool p_sample, uint64_t *r_commit_us) {
	if (!group || !p_target || !group->matches(p_target)) {
		return ERR_BUSY;
	}
	auto &writer = group->writer;
	std::vector<ClothMesh3D *> pieces;
	for (ObjectID id : group->members) {
		auto *member = Object::cast_to<ClothMesh3D>(ObjectDB::get_instance(id));
		if (!member || member->saving || !member->is_inside_tree()) {
			return ERR_BUSY;
		}
		if (member->pause_mesh_updates) {
			return OK;
		}
		pieces.push_back(member);
	}
	Error err = p_sample ? group->sample(p_target) : OK;
	if (err != OK) {
		return err;
	}
	auto *positions = writer.begin_composition();
	float *mask = writer.simulated.ptrw();
	for (auto *piece : pieces) {
		piece->display_view().compose(positions, mask, writer.frame_delta);
	}
	err = writer.pack();
	if (err == OK) {
		using Clock = std::chrono::steady_clock;
		const auto start = r_commit_us ? Clock::now() : Clock::time_point{};
		const Error result = group->commit(p_target);
		if (r_commit_us) {
			*r_commit_us += std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - start).count();
		}
		return result;
	}
	group->restore(p_target);
	return err;
}
