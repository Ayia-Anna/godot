/**************************************************************************/
/*  cloth_mesh_3d.cpp                                                     */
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

#include "cloth_collider_3d.h"
#include "cloth_rig_modifier_3d.h"
#include "cloth_space.h"

#include "core/config/engine.h"
#include "core/object/callable_mp.h"
#include "core/object/class_db.h"
#include "scene/3d/mesh_instance_3d.h"
#include "scene/3d/skeleton_3d.h"

#include <chrono>

PackedVector3Array ClothMesh3D::get_contact_lines() const {
	PackedVector3Array lines;
	if (!reset_pending) {
		for (const auto &p : chain.get_particles()) {
			if (p.deepest_contact.dot(p.deepest_contact) > 1e-12f) {
				lines.push_back(origin + cloth_sim::unpack(p.pos - p.deepest_contact));
				lines.push_back(origin + cloth_sim::unpack(p.pos));
			}
		}
	}
	return lines;
}

Skeleton3D *ClothMesh3D::resolve_rig(MeshInstance3D *p_target) const {
	auto *driver = Object::cast_to<ClothRigModifier3D>(ObjectDB::get_instance(driver_id));
	if (driver && driver->get_mode() == ClothRigModifier3D::MESH_DRIVER && driver->is_inside_tree()) {
		return driver->get_skeleton();
	}
	if (!p_target) {
		return nullptr;
	}
	const NodePath path = group && group->writer.skinned ? group->path : p_target->get_skeleton_path();
	auto *rig = path.is_empty() ? nullptr : Object::cast_to<Skeleton3D>(p_target->get_node_or_null(path));
	if (!rig) {
		for (Node *node = p_target->get_parent(); node && !rig; node = node->get_parent()) {
			rig = Object::cast_to<Skeleton3D>(node);
		}
	}
	return rig && rig->is_inside_tree() && rig->get_world_3d() == get_world_3d() ? rig : nullptr;
}

PackedStringArray ClothMesh3D::get_configuration_warnings() const {
	auto warnings = Node3D::get_configuration_warnings();
	if (!is_inside_tree()) {
		return warnings;
	}
	auto *target = Object::cast_to<MeshInstance3D>(get_node_or_null(target_path));
	auto *skeleton = target ? resolve_rig(target) : nullptr;
	if (skeleton && !target->get_global_transform().is_equal_approx(skeleton->get_global_transform())) {
		auto named = [](Node *node) {
			auto *shape = Object::cast_to<ClothCollider3D>(node);
			return shape && !shape->get_bone_name().is_empty();
		};
		bool found = false;
		for (int i = 0; i < get_child_count() && !found; ++i) {
			found = named(get_child(i));
		}
		for (int i = 0; i < collider_paths.size() && !found; ++i) {
			found = named(get_node_or_null(collider_paths[i]));
		}
		if (found) {
			warnings.push_back(RTR("Named cloth colliders follow Skeleton3D, while the mesh has a different global transform. Check collider offsets."));
		}
	}
	if (update_clock != CLOCK_SKELETON) {
		return warnings;
	}
	auto *driver = driver_path.is_empty() ? nullptr : Object::cast_to<ClothRigModifier3D>(get_node_or_null(driver_path));
	if (!driver || !driver->get_skeleton() || driver->get_world_3d() != get_world_3d()) {
		warnings.push_back("driver_path must point to a ClothRigModifier3D under a Skeleton3D in this world.");
		return warnings;
	}
	if (!driver->is_active()) {
		warnings.push_back("The inactive driver will not advance this mesh.");
	}
	if (driver->get_mode() != ClothRigModifier3D::MESH_DRIVER) {
		warnings.push_back("Use an independent Mesh Driver to keep the mesh running when bone cloth is disabled.");
	}
	auto *rig = driver->get_skeleton();
	for (int i = driver->get_index() + 1; i < rig->get_child_count(); ++i) {
		if (Object::cast_to<SkeletonModifier3D>(rig->get_child(i))) {
			warnings.push_back("Move the mesh driver after all other skeleton modifiers to sample the final pose.");
			break;
		}
	}
	return warnings;
}

void ClothMesh3D::set_update_clock(UpdateClock p_clock) {
	ERR_FAIL_INDEX(int(p_clock), CLOCK_MANUAL_UNSCALED + 1);
	if (update_clock == p_clock) {
		return;
	}
	disconnect_driver();
	release();
	update_clock = p_clock;
	if (is_inside_tree()) {
		set_physics_process_internal(update_clock == CLOCK_PHYSICS && !Engine::get_singleton()->is_editor_hint());
		bind_driver();
	}
	notify_property_list_changed();
	update_configuration_warnings();
}

void ClothMesh3D::disconnect_driver() {
	Object *driver = ObjectDB::get_instance(driver_id);
	if (driver) {
		driver->disconnect(SNAME("modification_processed"), callable_mp(this, &ClothMesh3D::on_driver));
	}
	driver_id = ObjectID();
}
void ClothMesh3D::set_driver_path(const NodePath &p_path) {
	if (driver_path == p_path) {
		return;
	}
	disconnect_driver();
	driver_path = p_path;
	release();
	update_configuration_warnings();
	reset_pending = true;
	if (is_inside_tree()) {
		bind_driver();
	}
}
void ClothMesh3D::bind_driver() {
	auto *driver = update_clock != CLOCK_SKELETON || driver_path.is_empty() ? nullptr : Object::cast_to<ClothRigModifier3D>(get_node_or_null(driver_path));
	if (driver && driver->get_mode() == ClothRigModifier3D::MESH_DRIVER && driver->is_inside_tree() && driver->get_world_3d() == get_world_3d() && driver->get_skeleton()) {
		if (driver->get_instance_id() == driver_id) {
			return;
		}
		disconnect_driver();
		driver_id = driver->get_instance_id();
		driver->connect(SNAME("modification_processed"), callable_mp(this, &ClothMesh3D::on_driver));
		reset_pending = true;
	} else {
		disconnect_driver();
	}
}
void ClothMesh3D::on_driver() {
	auto *driver = Object::cast_to<ClothRigModifier3D>(ObjectDB::get_instance(driver_id));
	if (driver && driver == get_node_or_null(driver_path) && driver->get_mode() == ClothRigModifier3D::MESH_DRIVER && update_clock == CLOCK_SKELETON && enabled && !saving && !replaced && !Engine::get_singleton()->is_editor_hint()) {
		const Error err = tick(driver->get_modification_delta(), true);
		if (err != OK && err != ERR_BUSY) {
			WARN_PRINT_ONCE(diagnostic.is_empty() ? String("ClothMesh3D could not submit a skeleton-driven mesh. Check the target and fixed indices.") : diagnostic);
		}
	}
}

void ClothMesh3D::_notification(int p_what) {
	if (p_what == NOTIFICATION_INTERNAL_PROCESS && !jobs.empty()) {
		retire_jobs(false);
	}
	if (p_what == NOTIFICATION_ENTER_TREE) {
		set_process_internal(!Engine::get_singleton()->is_editor_hint());
		set_physics_process_internal(update_clock == CLOCK_PHYSICS && !Engine::get_singleton()->is_editor_hint());
	}
	if (p_what == NOTIFICATION_POST_ENTER_TREE) {
		bind_sync();
		bind_driver();
	}
	if (p_what == NOTIFICATION_EXIT_TREE) {
		bind_sync(true);
		disconnect_driver();
		retire_jobs(true);
		release();
		saving = false;
	}
#ifdef TOOLS_ENABLED
	if (p_what == NOTIFICATION_EDITOR_PRE_SAVE && !saving) {
		saving = true;
		auto *target = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(target_id));
		restore_preview = target && group && group->published && group->matches(target);
		if (restore_preview) {
			group->restore(target);
		}
	}
	if (p_what == NOTIFICATION_EDITOR_POST_SAVE && saving) {
		auto *target = Object::cast_to<MeshInstance3D>(ObjectDB::get_instance(target_id));
		if (restore_preview && target && enabled && group) {
			group->publish(target);
		}
		saving = false;
		restore_preview = false;
	}
#endif
	if (p_what == (update_clock == CLOCK_PHYSICS ? NOTIFICATION_INTERNAL_PHYSICS_PROCESS : NOTIFICATION_INTERNAL_PROCESS) && enabled && !is_manual_clock() && !replaced && !saving) {
		if (update_clock == CLOCK_SKELETON) {
			bind_driver();
			return; // The modifier owns the clock even when it is paused.
		}
		Error err = tick(update_clock == CLOCK_PHYSICS ? get_physics_process_delta_time() : update_clock == CLOCK_UNSCALED ? Engine::get_singleton()->get_process_step()
																														   : get_process_delta_time(),
				true);
		if (err != OK && err != ERR_UNCONFIGURED && err != ERR_BUSY) {
			WARN_PRINT_ONCE(diagnostic.is_empty() ? String("ClothMesh3D could not take ownership. Check target, surfaces and fixed indices.") : diagnostic);
		}
	}
}

void ClothMesh3D::sample_contacts(Skeleton3D *p_rig) {
	input.colliders.clear();
	if (!chain.settings.collision_enabled) {
		return;
	}
	auto add = [&](Node *p_node) {
		ClothCollider3D *collider = Object::cast_to<ClothCollider3D>(p_node);
		if (!collider || !collider->is_inside_tree() || collider->get_world_3d() != get_world_3d()) {
			return;
		}
		cloth_sim::ContactShape contact;
		if (!collider->get_bone_name().is_empty() && (!p_rig || p_rig->find_bone(collider->get_bone_name()) < 0)) {
			WARN_PRINT_ONCE("ClothMesh3D cannot resolve a named collider bone. Check the target skeleton and driver_path.");
			return;
		}
		if (collider->sample(p_rig, origin, contact)) {
			for (const auto &existing : input.colliders) {
				if (existing.id == contact.id) {
					return;
				}
			}
			input.colliders.push_back(contact);
			if (collider->get_symmetry() && collider->sample(p_rig, origin, contact, true)) {
				input.colliders.push_back(contact);
			}
		}
	};
	for (int i = 0; i < get_child_count(); ++i) {
		add(get_child(i));
	}
	for (int i = 0; i < collider_paths.size(); ++i) {
		add(get_node_or_null(collider_paths[i]));
	}
	std::sort(input.colliders.begin(), input.colliders.end(), [](const auto &a, const auto &b) { return a.id < b.id; });
}

Error ClothMesh3D::advance(double p_delta) {
	// Zero delta may register a target without consuming a simulation step.
	if (p_delta > 0 && !is_manual_clock()) {
		return ERR_UNAVAILABLE;
	}
	return tick(p_delta, false);
}

Error ClothMesh3D::tick(double p_delta, bool p_automatic) {
	if (!jobs.empty()) {
		retire_jobs(false);
	}
	if (loading) {
		return ERR_BUSY;
	}
	if (saving || !enabled || !is_inside_tree() || replaced) {
		return ERR_UNCONFIGURED;
	}
	if (update_clock == CLOCK_SKELETON) {
		bind_driver();
		if (!driver_id.is_valid()) {
			return ERR_UNCONFIGURED;
		}
	}
	if (!Math::is_finite(p_delta) || p_delta < 0) {
		return ERR_INVALID_PARAMETER;
	}
	MeshInstance3D *target = Object::cast_to<MeshInstance3D>(get_node_or_null(target_path));
	if (!target || !target->is_inside_tree() || target->get_world_3d() != get_world_3d()) {
		release();
		return ERR_UNCONFIGURED;
	}
	if (group && target_id == target->get_instance_id() && !group->matches(target)) {
		detach_replaced(*group);
		return ERR_BUSY;
	}
	if (target_id.is_valid() && target_id != target->get_instance_id()) {
		release();
		replaced = true;
		return ERR_BUSY;
	}
	const Transform3D world = target->get_global_transform();
	if (!world.is_finite() || !world.basis.is_conformal() || Math::abs(world.basis.determinant()) <= CMP_EPSILON) {
		release();
		return ERR_INVALID_PARAMETER;
	}
	if (!group) {
		Error err = attach(target, world);
		if (err != OK) {
			bool stale = ready && err == ERR_BUSY;
			release();
			replaced = stale;
			return err;
		}
	}

	if ((p_automatic || p_delta > 0) && !is_group_leader()) {
		return OK;
	}
	return submit_group(target, p_delta, true, p_automatic);
}

void ClothMesh3D::add_force(const Vector3 &p_direction, float p_velocity, ForceMode p_mode) {
	if (frozen || !p_direction.is_finite() || p_direction.is_zero_approx() || !Math::is_finite(p_velocity) || p_velocity <= 0) {
		return;
	}
	pending_force = p_direction.normalized() * p_velocity;
	force_mode = p_mode;
}

void ClothMesh3D::teleport(const Transform3D &p_delta) {
	if (pending_count) {
		flush_pending_mesh_cloths();
	}
	last_anchor_id = ObjectID();
	if (reset_pending || !p_delta.is_finite() || !p_delta.basis.is_rotation()) {
		reset_pending = true;
		return;
	}
	chain.teleport(cloth_sim::pack_rotation(p_delta.basis.get_rotation_quaternion()), {});
	previous = p_delta * previous;
	origin = p_delta.xform(origin);
	pending_force = p_delta.basis.xform(pending_force);
}

void ClothMesh3D::follow_anchor(bool p_resume) {
	Node3D *anchor = anchor_path.is_empty() ? nullptr : Object::cast_to<Node3D>(get_node_or_null(anchor_path));
	if (!anchor || !anchor->is_inside_tree() || anchor->get_world_3d() != get_world_3d()) {
		last_anchor_id = ObjectID();
		return;
	}
	Transform3D current = anchor->get_global_transform();
	if (!current.is_finite() || !current.basis.is_conformal() || current.basis.determinant() <= CMP_EPSILON) {
		last_anchor_id = ObjectID();
		return;
	}
	current.basis.orthonormalize();
	if (!reset_pending && !p_resume && last_anchor_id == anchor->get_instance_id() && anchor_inertia < 1) {
		const Transform3D delta = ClothEnvironment::anchor_delta(current * last_anchor.inverse(), origin + cloth_sim::unpack(input.origin), anchor_inertia);
		chain.teleport(cloth_sim::pack_rotation(delta.basis.get_rotation_quaternion()), cloth_sim::pack(delta.xform(origin) - origin), false);
	}
	last_anchor_id = anchor->get_instance_id();
	last_anchor = current;
}

void ClothMesh3D::sample_custom_skin(Skeleton3D *rig, const Transform3D &world) {
	if (!rig || custom_skinning_bones.is_empty()) {
		return;
	}
	const Transform3D local = world.affine_inverse() * rig->get_global_transform();
	if (Math::abs(local.basis.determinant()) < CMP_EPSILON) {
		return;
	}
	if (custom_weights.size() != input.pose.size() || custom_version != rig->get_version() || custom_rig != rig->get_instance_id()) {
		Vector<int> joints;
		for (const String &name : custom_skinning_bones) {
			int idx = rig->find_bone(name);
			if (idx < 0 || joints.has(idx) || Math::abs(rig->get_bone_global_rest(idx).basis.determinant()) < CMP_EPSILON) {
				diagnostic = "Invalid custom skinning bones. Using the original binding.";
				return;
			}
			joints.push_back(idx);
		}
		custom_version = rig->get_version();
		custom_rig = rig->get_instance_id();
		custom_weights.assign(input.pose.size(), {});
		std::vector<Vector3> rest(input.pose.size()), rest_normals(input.pose.size());
		for (size_t i = 0; i < sources.size(); ++i) {
			const auto &m = proxy->mapping[i];
			rest[m.representative] += group->writer.rest[sources[i]] * m.center_weight;
			rest_normals[m.representative] += group->writer.normals[sources[i]] * m.center_weight;
		}
		const auto inverse = local.affine_inverse();
		for (size_t i = 0; i < rest.size(); ++i) {
			if (proxy->topology->parent[i] < 0) {
				continue;
			}
			const auto point = inverse.xform(rest[i]);
			std::vector<std::pair<real_t, int>> ordered;
			for (int joint : joints) {
				ordered.emplace_back(point.distance_to(rig->get_bone_global_rest(joint).origin), joint);
			}
			std::sort(ordered.begin(), ordered.end());
			// Weight up to four nearest rest joints by adjusted inverse-square distance.
			float sum = 0;
			auto &row = custom_weights[i];
			for (size_t j = 0; j < std::min<size_t>(4, ordered.size()); ++j) {
				const float d = ordered[j].first - .6f * ordered.front().first;
				const int joint = ordered[j].second;
				row[j] = { joint, d * d < 1e-8f ? 1.f : 1.f / (d * d), rig->get_bone_global_rest(joint).affine_inverse().xform(point),
					(local * rig->get_bone_global_rest(joint)).basis.transposed().xform(rest_normals[i]).normalized() };
				sum += row[j].weight;
				if (d * d < 1e-8f) {
					break;
				}
			}
			float retained = 0;
			for (auto &w : row) {
				if (w.weight < sum * .001f) {
					w.weight = 0;
				}
				retained += w.weight;
			}
			for (auto &w : row) {
				w.weight /= retained;
			}
		}
	}
	for (size_t i = 0; i < custom_weights.size(); ++i) {
		if (proxy->topology->parent[i] < 0) {
			continue;
		}
		Vector3 point, normal;
		for (const auto &w : custom_weights[i]) {
			if (w.weight > 0) {
				const Transform3D joint = rig->get_bone_global_pose(w.slot);
				point += joint.xform(w.point) * w.weight;
				const Basis basis = local.basis * joint.basis;
				if (Math::abs(basis.determinant()) > CMP_EPSILON) {
					normal += basis.inverse().transposed().xform(w.normal) * w.weight;
				}
			}
		}
		input.pose[i] = cloth_sim::pack(local.xform(point));
		if (!normal.is_zero_approx()) {
			normal_sums[i] = normal.normalized();
		}
	}
}

void ClothMesh3D::sample_pose(MeshInstance3D *p_target, const Transform3D &world, ClothEnvironment::Visibility prior_state) {
	auto &writer = group->writer;
	const bool mirrored = world.basis.determinant() < 0;
	if (mirrored != input.reflected_surface) {
		reset_pending = true;
		input.reflected_surface = mirrored;
	}
	const auto &order = proxy->order;
	const AABB box = world.xform(writer.bounds);
	chain.settings.distance_weight = environment.weight;
	chain.settings.prediction = prediction;
	if (reset_pending) {
		origin = world.origin;
	}
	const bool resume = !reset_pending && prior_state == ClothEnvironment::KEEP;
	follow_anchor(resume);
	if (!reset_pending && (world.origin - origin).length_squared() > 1024) {
		chain.teleport({}, cloth_sim::pack(origin - world.origin));
		origin = world.origin;
	}
	const Vector3 offset = world.origin - origin;
	input.origin = cloth_sim::pack(offset);
	input.world_rotation = cloth_sim::pack_rotation(world.basis.get_rotation_quaternion());
	environment.discover_wind = discover_wind;
	input.wind = environment.wind(this, wind_path, additional_wind_paths, box.get_center());
	std::fill(input.pose.begin(), input.pose.end(), cloth_sim::Vec{});
	std::fill(normal_sums.begin(), normal_sums.end(), Vector3());
	for (size_t i = 0; i < sources.size(); ++i) {
		const auto &m = proxy->mapping[i];
		normal_sums[m.representative] += writer.animated_normals[sources[i]];
		if (m.center_weight > 0) {
			input.pose[m.representative] = input.pose[m.representative] + cloth_sim::pack(writer.animated[sources[i]]) * m.center_weight;
		}
	}
	if (!custom_skinning_bones.is_empty()) {
		native_pose = input.pose;
		for (auto &v : native_pose) {
			v = cloth_sim::pack(world.basis.xform(cloth_sim::unpack(v)) + offset);
		}
		sample_custom_skin(resolve_rig(p_target), world);
	}
	for (size_t i = 0; i < order.size(); ++i) {
		int source = sources[order[i]];
		if (group->has_skin_frames && proxy->topology->parent[i] < 0) {
			input.rotations[i] = cloth_sim::pack_rotation(group->skin_rotation(source));
		}
		input.pose[i] = cloth_sim::pack(world.basis.xform(cloth_sim::unpack(input.pose[i])) + offset);
		const Vector3 n = normal_sums[i].is_zero_approx() ? writer.animated_normals[source] : normal_sums[i];
		input.normals[i] = cloth_sim::pack(world.basis.xform(n).normalized());
	}
	if (normal_alignment) {
		Node3D *center_node = normal_alignment == 2 && !normal_center.is_empty() ? Object::cast_to<Node3D>(get_node_or_null(normal_center)) : nullptr;
		const Vector3 fallback = normal_alignment == 2 ? get_global_position() : box.get_center();
		const auto center = cloth_sim::pack((center_node ? center_node->get_global_position() : fallback) - origin);
		for (size_t i = 0; i < input.normals.size(); ++i) {
			input.normals[i] = (input.pose[i] - center).unit(input.normals[i]);
		}
	}
	// Only non-default backstop axes need the full tangent frame.
	const int axis = int(chain.settings.normal_axis);
	if (axis != 1 && chain.settings.backstop_radius > 0) {
		for (size_t i = 0; i < input.normals.size(); ++i) {
			const Vector3 up = cloth_sim::unpack(input.normals[i]);
			Vector3 dir = up;
			if (axis % 3 != 1) {
				const Vector3 tangent = world.basis.xform(group->skin_rotation(sources[order[i]]).xform(Vector3(1, 0, 0)));
				Vector3 forward = up.cross(tangent).normalized();
				if (forward.is_zero_approx()) {
					forward = up.get_any_perpendicular().normalized();
				}
				dir = axis % 3 == 0 ? up.cross(forward) : forward;
			}
			input.normals[i] = cloth_sim::pack(axis < 3 ? dir : -dir);
		}
	}
	fixed_frame.sample(input, proxy->topology->parent, chain.settings.gravity_direction, reset_pending);
	sample_contacts(resolve_rig(p_target));
	if (reset_pending) {
		chain.reset(input, proxy->topology);
		current_scale = bind_scale;
		reset_pending = false;
	} else if (resume) {
		const Basis rotation = world.basis * previous.basis.inverse();
		cloth_sim::RigidDelta delta = { cloth_sim::pack_rotation(rotation.get_rotation_quaternion()), cloth_sim::pack(offset - rotation.xform(previous.origin - origin)) };
		chain.resume(input, std::vector<cloth_sim::RigidDelta>(order.size(), delta));
	}
	const real_t sampled_scale = world.basis.get_column(1).length();
	if (!Math::is_equal_approx(sampled_scale, current_scale)) {
		chain.rescale(sampled_scale / current_scale);
		current_scale = sampled_scale;
	}
	if (!frozen && !pending_force.is_zero_approx()) {
		chain.add_force(cloth_sim::pack(pending_force), force_mode == VELOCITY_CHANGE || force_mode == VELOCITY_CHANGE_WITHOUT_DEPTH, force_mode >= VELOCITY_ADD_WITHOUT_DEPTH);
		pending_force = Vector3();
	}
	previous = world;
}
ClothMesh3D::Display ClothMesh3D::display_view() {
	return { *proxy, sources, weights.ptr(), input, chain, native_pose, frames, displacement, frame_rotations, previous, origin,
		proxy->is_reduced, preserve_authored_frames };
}

void ClothMesh3D::Display::map(const DynamicSurfaceWriter &writer, bool rotation_only) const {
	const Vector3 offset = world.origin - origin;
	const Basis inv = world.basis.inverse();
	// Custom skinning changes the movable proxy reference, but the render
	// base still uses the authored skin. Account for both in the blend.
	std::vector<cloth_sim::Vec> mapped;
	const auto &source_pose = native_pose.empty() ? input.pose : native_pose;
	if (!native_pose.empty() && chain.effective_weight < 1) {
		mapped = chain.output;
		for (size_t j = 0; j < mapped.size(); ++j) {
			mapped[j] = mapped[j] + (native_pose[j] - input.pose[j]) * (1 - chain.effective_weight);
		}
	}
	const auto &display_pose = mapped.empty() ? chain.output : mapped;
	if (reduced || (preserve && !rotations.empty())) {
		frames.update(*proxy.topology, source_pose, display_pose);
	}
	for (size_t i = 0; i < sources.size(); ++i) {
		const auto &m = proxy.mapping[i];
		const int j = m.representative;
		cloth_sim::Vec delta;
		if (!rotation_only && proxy.topology->parent[j] >= 0 && chain.effective_weight > 0) {
			if (reduced) {
				const auto point = cloth_sim::pack(world.basis.xform(writer.animated[sources[i]]) + offset);
				delta = frames.map(m, point, source_pose, display_pose);
			} else {
				delta = display_pose[j] - source_pose[j];
			}
		}
		if (!rotation_only) {
			displacement[i] = inv.xform(cloth_sim::unpack(delta));
		}
		if (preserve && !rotations.empty()) {
			const Quaternion q = cloth_sim::unpack_rotation(input.world_rotation);
			Quaternion turn = cloth_sim::unpack_rotation(frames.rotation[j]);
			if (reduced) {
				Quaternion weighted(0, 0, 0, 0);
				for (int k = 0; k < 4; ++k) {
					if (m.weight[k] > 0) {
						const auto part = cloth_sim::unpack_rotation(frames.rotation[m.index[k]]);
						weighted += part * (turn.dot(part) < 0 ? -m.weight[k] : m.weight[k]);
					}
				}
				if (weighted.length_squared() > CMP_EPSILON2) {
					turn = weighted.normalized();
				}
			}
			rotations[i] = (q.inverse() * turn * q).normalized();
		}
	}
}

void ClothMesh3D::Display::compose(Vector3 *positions, float *mask, std::vector<Quaternion> &deltas) const {
	for (size_t i = 0; i < sources.size(); ++i) {
		const int src = sources[i];
		const float weight = weights ? weights[src] : 1.f;
		positions[src] += displacement[i] * weight;
		if (chain.effective_weight > 0 && proxy.topology->parent[proxy.mapping[i].representative] >= 0) {
			mask[src] = chain.effective_weight * weight;
			if (!rotations.empty()) {
				deltas[src] = !preserve ? Quaternion(0, 0, 0, 0) : weight < 1 ? Quaternion().slerp(rotations[i], weight).normalized()
																			  : rotations[i];
			}
		}
	}
}

void ClothMesh3D::refresh_profile() {
	ClothProfile::apply(profile, overrides, chain.settings);
#ifdef TOOLS_ENABLED
	if (is_inside_tree() && Engine::get_singleton()->is_editor_hint()) {
		update_gizmos();
	}
#endif
}

void ClothMesh3D::set_preserve_authored_frames(bool p_value) {
	if (preserve_authored_frames == p_value) {
		return;
	}
	if (pending_count) {
		flush_pending_mesh_cloths();
	}
	preserve_authored_frames = p_value;
	if (group && proxy && !reset_pending && !frame_rotations.empty()) {
		if (p_value) {
			// A frozen piece skips display mapping. Rebuild its frame from
			// the last pose without advancing or changing its displacement.
			display_view().map(group->writer, true);
		}
		frames_dirty = true;
	}
}

void ClothMesh3D::set_profile(const Ref<ClothProfile> &p_profile) {
	if (profile == p_profile) {
		return;
	}
	const Callable changed = callable_mp(this, &ClothMesh3D::refresh_profile);
	if (profile.is_valid()) {
		profile->disconnect_changed(changed);
	}
	profile = p_profile;
	if (profile.is_valid()) {
		profile->connect_changed(changed);
	}
	refresh_profile();
	notify_property_list_changed();
}

void ClothMesh3D::clear_profile_overrides() {
	overrides.reset();
	refresh_profile();
	notify_property_list_changed();
}

Dictionary ClothMesh3D::get_instance_values() const {
	return profile.is_valid() ? ClothProfile::save_overrides(this, overrides) : Dictionary();
}
void ClothMesh3D::set_instance_values(const Dictionary &p_values) {
	if (profile.is_null() && p_values.is_empty()) {
		return;
	}
	clear_profile_overrides();
	ClothProfile::load_overrides(this, p_values, overrides);
}

Vector3 ClothMesh3D::get_gravity_direction() const {
	return cloth_sim::unpack(chain.settings.gravity_direction);
}
void ClothMesh3D::set_gravity_direction(const Vector3 &p_direction) {
	if (!p_direction.is_finite() || !Math::is_finite(p_direction.length_squared())) {
		return;
	}
	chain.settings.gravity_direction = cloth_sim::pack(p_direction.normalized());
	overrides[ClothProfile::GRAVITY_DIRECTION] = profile.is_null() || !get_gravity_direction().is_equal_approx(profile->get_gravity_direction());
}
