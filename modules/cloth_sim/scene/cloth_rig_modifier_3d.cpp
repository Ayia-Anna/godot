/**************************************************************************/
/*  cloth_rig_modifier_3d.cpp                                             */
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

#include "cloth_rig_modifier_3d.h"

#include "../solver/proxy.h"
#include "../solver/simulation_group.h"
#include "cloth_collider_3d.h"
#include "cloth_space.h"

#include "core/object/callable_mp.h"
#include "core/object/class_db.h"
#include "core/string/translation.h"
#include "scene/resources/3d/world_3d.h"

#include <algorithm>

PackedVector3Array ClothRigModifier3D::get_contact_lines() const {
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

void ClothRigModifier3D::invalidate() {
	prepared_network.reset();
	prepared_rest.clear();
	prepared_parents.clear();
	bones.clear();
	reset_to_pose();
	update_configuration_warnings();
#ifdef TOOLS_ENABLED
	if (is_inside_tree()) {
		update_gizmos();
	}
#endif
}

void ClothRigModifier3D::set_mode(Mode p_mode) {
	ERR_FAIL_INDEX(int(p_mode), 3);
	if (mode != p_mode) {
		mode = p_mode;
		chain.settings.spring = mode == BONE_SPRING;
		invalidate();
		notify_property_list_changed();
	}
}

void ClothRigModifier3D::set_bone_name(const StringName &p_name) {
	if (bone_name != p_name) {
		bone_name = p_name;
		invalidate();
	}
}

void ClothRigModifier3D::set_tip_bone_name(const StringName &p_name) {
	if (tip_bone_name != p_name) {
		tip_bone_name = p_name;
		invalidate();
	}
}

void ClothRigModifier3D::set_frequency(int p_frequency) {
	int frequency = CLAMP(p_frequency, 30, 150);
	if (chain.settings.frequency != frequency) {
		chain.settings.frequency = frequency;
		reset_to_pose();
	}
}

void ClothRigModifier3D::refresh_profile() {
	ClothProfile::apply(profile, overrides, chain.settings);
	gravity_direction = cloth_sim::unpack(chain.settings.gravity_direction);
#ifdef TOOLS_ENABLED
	if (is_inside_tree()) {
		update_gizmos();
	}
#endif
}

void ClothRigModifier3D::set_profile(const Ref<ClothProfile> &p_profile) {
	if (profile == p_profile) {
		return;
	}
	const Callable changed = callable_mp(this, &ClothRigModifier3D::refresh_profile);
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

void ClothRigModifier3D::clear_profile_overrides() {
	overrides.reset();
	refresh_profile();
	notify_property_list_changed();
}

Dictionary ClothRigModifier3D::get_instance_values() const {
	return profile.is_valid() ? ClothProfile::save_overrides(this, overrides) : Dictionary();
}
void ClothRigModifier3D::set_instance_values(const Dictionary &p_values) {
	if (profile.is_null() && p_values.is_empty()) {
		return;
	}
	clear_profile_overrides();
	ClothProfile::load_overrides(this, p_values, overrides);
}

void ClothRigModifier3D::set_gravity_direction(const Vector3 &p_direction) {
	if (p_direction.is_finite() && Math::is_finite(p_direction.length_squared())) {
		gravity_direction = p_direction.normalized();
		overrides[ClothProfile::GRAVITY_DIRECTION] = profile.is_null() || !gravity_direction.is_equal_approx(profile->get_gravity_direction());
		chain.settings.gravity_direction = cloth_sim::pack(gravity_direction);
	}
}

void ClothRigModifier3D::reset_to_pose() {
	reset_pending = true;
	resume_pending = false;
	last_anchor_id = ObjectID();
	pending_force = Vector3();
	cached_local.clear();
	swings.clear();
}

void ClothRigModifier3D::set_frozen(bool p_frozen) {
	if (frozen && !p_frozen && !reset_pending) {
		resume_pending = true;
	}
	frozen = p_frozen;
	if (frozen) {
		pending_force = Vector3();
	}
}

void ClothRigModifier3D::_set_active(bool p_active) {
	if (keep_on_disable && !reset_pending) {
		resume_pending = true;
		environment.state = ClothEnvironment::KEEP;
	} else {
		reset_to_pose();
	}
}

void ClothRigModifier3D::_notification(int p_what) {
	if (p_what == NOTIFICATION_EXIT_TREE) {
		reset_to_pose();
	}
}

void ClothRigModifier3D::transport(const Transform3D &p_delta, bool p_teleport) {
	Vector3 next_origin = p_delta.xform(origin);
	// Rebase histories, including contacts, before taking fresh world samples.
	// An explicit teleport also changes the floating origin and pending force.
	Vector3 shift = p_teleport ? Vector3() : next_origin - origin;
	chain.teleport(cloth_sim::pack_rotation(p_delta.basis.get_rotation_quaternion()), cloth_sim::pack(shift), p_teleport);
	if (p_teleport) {
		origin = next_origin;
		pending_force = p_delta.basis.xform(pending_force);
		for (uint32_t i = 0; i < bones.size(); ++i) {
			if (parents[i] < 0 || input.is_pin(i)) {
				last_carriers[i] = p_delta * last_carriers[i];
			}
		}
	}
}

void ClothRigModifier3D::teleport(const Transform3D &p_delta) {
	if (reset_pending || !p_delta.is_finite() || !p_delta.basis.is_rotation()) {
		reset_to_pose();
		return;
	}
	transport(p_delta, true);
	last_anchor_id = ObjectID();
}

void ClothRigModifier3D::follow_anchor(Skeleton3D *p_rig) {
	Node3D *anchor = anchor_path.is_empty() ? nullptr : Object::cast_to<Node3D>(get_node_or_null(anchor_path));
	if (!anchor || !anchor->is_inside_tree() || anchor->get_world_3d() != p_rig->get_world_3d()) {
		last_anchor_id = ObjectID();
		return;
	}
	Transform3D current = anchor->get_global_transform();
	if (!current.is_finite() || !current.basis.is_conformal() || current.basis.determinant() <= CMP_EPSILON) {
		last_anchor_id = ObjectID();
		return;
	}
	current.basis.orthonormalize();
	if (!reset_pending && !resume_pending && last_anchor_id == anchor->get_instance_id() && anchor_inertia < 1) {
		transport(ClothEnvironment::anchor_delta(current * last_anchor.inverse(), origin + cloth_sim::unpack(input.origin), anchor_inertia), false);
	}
	last_anchor_id = anchor->get_instance_id();
	last_anchor = current;
}

void ClothRigModifier3D::sample_contacts(Skeleton3D *p_rig) {
	input.colliders.clear();
	if (!chain.settings.collision_enabled) {
		return;
	}
	auto sample = [&](Node *p_node) {
		const ClothCollider3D *collider = Object::cast_to<ClothCollider3D>(p_node);
		if (!collider) {
			return;
		}
		for (const auto &existing : input.colliders) {
			if (existing.id == uint64_t(collider->get_instance_id())) {
				return;
			}
		}
		cloth_sim::ContactShape shape;
		if (collider->sample(p_rig, origin, shape)) {
			input.colliders.push_back(shape);
			if (collider->get_symmetry() && collider->sample(p_rig, origin, shape, true)) {
				input.colliders.push_back(shape);
			}
		}
	};
	for (int i = 0; i < get_child_count(); ++i) {
		sample(get_child(i));
	}
	for (int i = 0; i < collider_paths.size(); ++i) {
		NodePath path = collider_paths[i];
		if (!path.is_empty()) {
			sample(get_node_or_null(path));
		}
	}
	std::sort(input.colliders.begin(), input.colliders.end(), [](const auto &a, const auto &b) { return a.id < b.id; });
}

void ClothRigModifier3D::add_force(const Vector3 &p_direction, float p_velocity, ForceMode p_mode) {
	if (frozen || !p_direction.is_finite() || p_direction.is_zero_approx() || !Math::is_finite(p_velocity) || p_velocity <= 0) {
		return;
	}
	pending_force = p_direction.normalized() * p_velocity;
	force_mode = p_mode;
}

PackedStringArray ClothRigModifier3D::get_configuration_warnings() const {
	PackedStringArray warnings = SkeletonModifier3D::get_configuration_warnings();
	if (mode == MESH_DRIVER) {
		return warnings;
	}
	Skeleton3D *rig = get_skeleton();
	if (!rig) {
		return warnings;
	}
	const int root = rig->find_bone(bone_name);
	if (root < 0) {
		warnings.push_back(RTR("Select a valid root bone."));
	}
	{
		int tip = rig->find_bone(tip_bone_name);
		int ancestor = tip;
		for (int n = 0; n < rig->get_bone_count() && ancestor >= 0 && ancestor != root; ++n) {
			ancestor = rig->get_bone_parent(ancestor);
		}
		if (!include_descendants && (tip == root || ancestor < 0)) {
			warnings.push_back(RTR("The tip must be a descendant of the chain root."));
		}
		if (include_descendants || !additional_chains.is_empty() || !connection_groups.is_empty()) {
			LocalVector<int> indices;
			std::vector<int> links;
			if (!collect_paths(rig, indices, links)) {
				warnings.push_back(RTR("Each additional chain needs a valid root and descendant tip. Shared paths must start at the same root and diverge before either tip."));
			} else if (connection_mode && !connection_groups.is_empty() && connection_groups.size() != std::count(links.begin(), links.end(), -1)) {
				warnings.push_back(RTR("Specify one connection group for each distinct root."));
			}
		}
		const Basis basis = rig->get_global_transform().basis;
		if (!basis.is_conformal() || Math::abs(basis.determinant()) <= CMP_EPSILON) {
			warnings.push_back(RTR("Bone simulation requires a nonzero uniform skeleton scale."));
		}
	}
	if (!Math::is_equal_approx(get_influence(), real_t(1))) {
		warnings.push_back(RTR("Use full influence and adjust blend_weight to keep the sampled pose in sync."));
	}
	for (int i = get_index() + 1; i < rig->get_child_count(); ++i) {
		Node *other = rig->get_child(i);
		if (Object::cast_to<SkeletonModifier3D>(other) && !Object::cast_to<ClothRigModifier3D>(other)) {
			warnings.push_back(RTR("Place cloth modifiers after IK and other pose modifiers."));
			break;
		}
	}
	return warnings;
}

void ClothRigModifier3D::set_additional_chains(const PackedStringArray &p_pairs) {
	if (additional_chains != p_pairs) {
		additional_chains = p_pairs;
		invalidate();
	}
}

bool ClothRigModifier3D::collect_paths(Skeleton3D *p_rig, LocalVector<int> &r_bones, std::vector<int> &r_parents) const {
	if (include_descendants) {
		int root = p_rig->find_bone(bone_name);
		if (root < 0 || excluded_branches.has(String(bone_name))) {
			return false;
		}
		r_bones.push_back(root);
		r_parents.push_back(-1);
		for (uint32_t i = 0; i < r_bones.size(); ++i) {
			for (int child : p_rig->get_bone_children(r_bones[i])) {
				if (excluded_branches.has(String(p_rig->get_bone_name(child)))) {
					continue;
				}
				if (r_bones.has(child)) {
					return false;
				}
				r_bones.push_back(child);
				r_parents.push_back(int(i));
			}
		}
		return r_bones.size() > 1;
	}
	if (additional_chains.size() % 2) {
		return false;
	}
	for (int pair = -2; pair < additional_chains.size(); pair += 2) {
		const int root = p_rig->find_bone(pair < 0 ? bone_name : StringName(additional_chains[pair]));
		int bone = p_rig->find_bone(pair < 0 ? tip_bone_name : StringName(additional_chains[pair + 1]));
		if (root < 0 || bone < 0 || bone == root) {
			return false;
		}
		LocalVector<int> path;
		while (bone >= 0 && bone != root && path.size() < uint32_t(p_rig->get_bone_count())) {
			path.push_back(bone);
			bone = p_rig->get_bone_parent(bone);
		}
		if (bone != root || path.is_empty() || r_bones.has(path[0])) {
			return false;
		}
		const auto previous_count = r_bones.size();
		int parent = r_bones.find(root);
		if (parent < 0) {
			parent = int(r_bones.size());
			r_bones.push_back(root);
			r_parents.push_back(-1);
		} else if (r_parents[parent] != -1) {
			return false;
		}
		path.reverse();
		for (int index : path) {
			int existing = r_bones.find(index);
			if (existing >= 0) {
				if (r_parents[existing] != parent) {
					return false;
				}
				parent = existing;
			} else {
				// A previously selected tip cannot also be an interior node.
				if (parent >= 0 && r_parents[parent] >= 0 && parent < int(previous_count) &&
						std::find(r_parents.begin(), r_parents.end(), parent) == r_parents.end()) {
					return false;
				}
				r_parents.push_back(parent);
				parent = int(r_bones.size());
				r_bones.push_back(index);
			}
		}
	}
	return true;
}

PackedStringArray ClothRigModifier3D::get_simulation_bones() {
	PackedStringArray result;
	auto *rig = get_skeleton();
	LocalVector<int> indices;
	std::vector<int> links;
	if (rig && collect_paths(rig, indices, links)) {
		for (int i : indices) {
			result.push_back(rig->get_bone_name(i));
		}
	}
	return result;
}

bool ClothRigModifier3D::replace_bones(const Dictionary &mapping) {
	auto *rig = get_skeleton();
	if (!rig) {
		return false;
	}
	Dictionary renamed;
	for (const Variant &key : mapping.keys()) {
		String name = mapping[key];
		if (rig->find_bone(name) < 0 || renamed.values().has(name)) {
			return false;
		}
		renamed[String(key)] = name;
	}
	auto rename = [&](const String &name) -> String { return renamed.get(name, name); };
	const StringName root = bone_name, tip = tip_bone_name;
	const auto paths = additional_chains, excluded = excluded_branches;
	bone_name = rename(root);
	tip_bone_name = rename(tip);
	for (int i = 0; i < paths.size(); ++i) {
		additional_chains.set(i, rename(paths[i]));
	}
	for (int i = 0; i < excluded.size(); ++i) {
		excluded_branches.set(i, rename(excluded[i]));
	}
	const PackedStringArray names = get_simulation_bones();
	auto map_list = [&](PackedStringArray &values) {
		PackedStringArray result;
		for (const String &value : values) {
			const String next = rename(value);
			if (!names.has(next) || result.has(next)) {
				return false;
			}
			result.push_back(next);
		}
		values = result;
		return true;
	};
	auto fixed = fixed_bones, excluded_contacts = collision_exclusions;
	if (names.is_empty() || !map_list(fixed) || !map_list(excluded_contacts)) {
		bone_name = root;
		tip_bone_name = tip;
		additional_chains = paths;
		excluded_branches = excluded;
		return false;
	}
	fixed_bones = fixed;
	collision_exclusions = excluded_contacts;
	initial_pose = Dictionary();
	invalidate();
	return true;
}

bool ClothRigModifier3D::capture_initial_pose() {
	auto names = get_simulation_bones();
	if (names.is_empty()) {
		return false;
	}
	Dictionary pose;
	for (const String &name : names) {
		pose[name] = get_skeleton()->get_bone_global_pose(get_skeleton()->find_bone(name));
	}
	set_initial_pose(pose);
	return build();
}

std::vector<uint8_t> ClothRigModifier3D::collect_flags(Skeleton3D *p_rig, const LocalVector<int> &p_bones) const {
	std::vector<uint8_t> flags;
	if (!fixed_bones.is_empty() || !collision_exclusions.is_empty()) {
		flags.reserve(p_bones.size());
		for (int bone : p_bones) {
			const String name = p_rig->get_bone_name(bone);
			flags.push_back((fixed_bones.has(name) ? cloth_sim::Input::PIN : 0) | (collision_exclusions.has(name) ? cloth_sim::Input::NO_CONTACT : 0));
		}
	}
	return flags;
}

std::shared_ptr<const cloth_sim::ClothBuildData> ClothRigModifier3D::make_network(const std::vector<cloth_sim::Vec> &p_rest, const std::vector<int> &p_parents, const std::vector<uint8_t> &p_flags) const {
	std::vector<int> groups;
	for (int group : connection_groups) {
		groups.push_back(group);
	}
	using Data = cloth_sim::ClothBuildData;
	return Data::network(p_rest, p_parents, mode == BONE_SPRING ? Data::LINE : Data::Connection(connection_mode), groups, p_flags);
}

// Build the same connections before the first simulation tick without
// modifying cached animation poses or the running solver.
Dictionary ClothRigModifier3D::get_bone_preview() const {
	Skeleton3D *rig = get_skeleton();
	LocalVector<int> indices;
	std::vector<int> links;
	if (!rig || mode == MESH_DRIVER || !collect_paths(rig, indices, links)) {
		return {};
	}
	const Basis world = rig->get_global_transform().basis;
	std::vector<cloth_sim::Vec> rest;
	PackedVector3Array positions;
	for (int bone : indices) {
		const Transform3D current = rig->get_bone_global_pose(bone);
		const Transform3D pose = initial_pose.get(String(rig->get_bone_name(bone)), current);
		positions.push_back(current.origin);
		rest.push_back(cloth_sim::pack(world.xform(pose.origin)));
	}
	const auto flags = collect_flags(rig, indices);
	const auto network = make_network(rest, links, flags);
	if (!network) {
		return {};
	}
	PackedInt32Array edges;
	PackedFloat32Array radii, depths;
	PackedByteArray fixed, excluded;
	for (const auto &edge : network->edges) {
		edges.push_back(edge[0]);
		edges.push_back(edge[1]);
	}
	for (uint32_t i = 0; i < indices.size(); ++i) {
		const uint8_t flag = flags.empty() ? 0 : flags[i];
		fixed.push_back((mode != BONE_SPRING && links[i] < 0) || (flag & cloth_sim::Input::PIN));
		excluded.push_back(bool(flag & cloth_sim::Input::NO_CONTACT));
		depths.push_back(network->depth[i]);
		radii.push_back(chain.settings.particle_radius * chain.settings.particle_radius_curve(network->depth[i]));
	}
	Dictionary preview;
	preview["positions"] = positions;
	preview["edges"] = edges;
	preview["radii"] = radii;
	preview["depth"] = depths;
	preview["fixed"] = fixed;
	preview["excluded"] = excluded;
	return preview;
}

bool ClothRigModifier3D::build() {
	auto *rig = get_skeleton();
	if (!rig || !bind_chain(rig)) {
		return false;
	}
	std::vector<cloth_sim::Vec> rest;
	for (int bone : bones) {
		const Transform3D pose = initial_pose.get(String(rig->get_bone_name(bone)), rig->get_bone_global_pose(bone));
		if (!pose.is_finite()) {
			return false;
		}
		rest.push_back(cloth_sim::pack(rig->get_global_transform().basis.xform(pose.origin)));
	}
	prepared_network = make_network(rest, parents, input.bone_flags);
	reset_to_pose();
	prepared_parents = parents;
	prepared_rest.clear();
	for (auto v : rest) {
		prepared_rest.push_back(cloth_sim::unpack(v));
	}
	return bool(prepared_network);
}

bool ClothRigModifier3D::bind_chain(Skeleton3D *p_rig) {
	if (rig_id == p_rig->get_instance_id() && version == p_rig->get_version() && !bones.is_empty()) {
		bool valid = true;
		for (uint32_t i = 0; i < bones.size(); ++i) {
			if (p_rig->get_bone_parent(bones[i]) != parent_bones[i]) {
				valid = false;
				break;
			}
		}
		if (valid) {
			return true;
		}
	}
	bones.clear();
	parents.clear();
	if (!collect_paths(p_rig, bones, parents)) {
		bones.clear();
		return false;
	}
	input.bone_flags = collect_flags(p_rig, bones);
	prepared_network.reset();
	parent_bones.resize(bones.size());
	children_on_path.assign(bones.size(), {});
	last_carriers.resize(bones.size());
	for (uint32_t i = 0; i < bones.size(); ++i) {
		parent_bones[i] = p_rig->get_bone_parent(bones[i]);
		if (parents[i] >= 0) {
			children_on_path[parents[i]].push_back(i);
		}
	}
	poses.resize(bones.size());
	swings.clear();
	input.rotations.resize(bones.size());
	input.pose.resize(bones.size());
	input.normals.resize(bones.size());
	rig_id = p_rig->get_instance_id();
	version = p_rig->get_version();
	cached_local.clear();
	reset_pending = true;
	return true;
}

void ClothRigModifier3D::write_chain(Skeleton3D *p_rig, const Transform3D &p_world) {
	// Convert the displayed positions back into skeleton space before rotating parents.
	const Basis inverse = p_world.basis.inverse();
	cloth_sim::ProxyFrames surface_frames;
	if (surface_twist && !build_data->triangles.empty()) {
		surface_frames.update(*build_data, input.pose, chain.output);
	}
	swings.resize(bones.size());
	for (uint32_t i = 0; i < bones.size(); ++i) {
		poses[i].origin = inverse.xform(cloth_sim::unpack(chain.output[i]) + (origin - p_world.origin));
		if (parents[i] >= 0) {
			const Vector3 source = inverse.xform(cloth_sim::unpack(input.pose[i] - input.pose[parents[i]]));
			const Vector3 target = poses[i].origin - poses[parents[i]].origin;
			const auto old = cloth_sim::pack_rotation(swings[i]);
			Quaternion next = cloth_sim::unpack_rotation(cloth_sim::Rotation::between(cloth_sim::pack(source), cloth_sim::pack(target), old.v));
			if (Math::abs(next.w) < 0.01f && swings[i].dot(next) < 0) {
				next = -next;
			}
			swings[i] = next;
		}
	}

	cached_local.resize(bones.size());
	// Cache the actual written pose for each parent, independent of path order.
	for (uint32_t i = 0; i < bones.size(); ++i) {
		const int parent = parents[i];
		const auto &children = children_on_path[i];
		Quaternion outgoing;
		if (!children.empty()) {
			outgoing = swings[children.front()];
			if (children.size() > 1) {
				// All swings are relative to the animated pose. Align to
				// identity, not to the first child: +100 and -100 degrees
				// must cancel instead of flipping their parent by 180 degrees.
				outgoing = Quaternion(0, 0, 0, 0);
				for (int child : children) {
					const Quaternion &next = swings[child];
					outgoing += next.w < 0 ? -next : next;
				}
				outgoing = outgoing.length_squared() > CMP_EPSILON2 ? outgoing.normalized() : Quaternion();
			}
		}
		const bool has_surface = !surface_frames.rotation.empty() && surface_frames.from_normal[i].dot(surface_frames.from_normal[i]) > 1e-8f && surface_frames.to_normal[i].dot(surface_frames.to_normal[i]) > 1e-8f;
		if (has_surface) {
			Quaternion q = p_world.basis.get_rotation_quaternion();
			outgoing = q.inverse() * cloth_sim::unpack_rotation(surface_frames.rotation[i]) * q;
		}
		Transform3D parent_pose;
		if (parent >= 0) {
			parent_pose = poses[parent];
		} else if (parent_bones[i] >= 0) {
			parent_pose = p_rig->get_bone_global_pose(parent_bones[i]);
		}
		Quaternion swing;
		if (parent < 0) {
			const Quaternion &first = outgoing;
			swing = first.w < 0 ? Quaternion().slerpni(first, root_rotation_weight) : Quaternion().slerp(first, root_rotation_weight);
		} else if (has_surface || !children.empty()) {
			swing = swings[i].slerp(outgoing, joint_rotation_blend);
		} else {
			swing = swings[i];
		}
		if (input.is_pin(i)) {
			swing = Quaternion();
		}
		const Quaternion global_rotation = swing * poses[i].basis.get_rotation_quaternion();
		const Quaternion local_rotation = parent_pose.basis.get_rotation_quaternion().inverse() * global_rotation;
		if (parents[i] >= 0 || mode == BONE_SPRING) {
			p_rig->set_bone_pose_position(bones[i], parent_pose.affine_inverse().xform(poses[i].origin));
		}
		p_rig->set_bone_pose_rotation(bones[i], local_rotation.normalized());
		cached_local[i] = p_rig->get_bone_pose(bones[i]);
		poses[i] = parent_pose * cached_local[i];
	}
}

void ClothRigModifier3D::_process_modification(double p_delta) {
	modification_delta = p_delta;
	if (mode == MESH_DRIVER) {
		return;
	}
	Skeleton3D *rig = get_skeleton();
	if (!rig || bone_name.is_empty()) {
		return;
	}
	if (!bind_chain(rig)) {
		return;
	}
	const bool was_kept = environment.state == ClothEnvironment::KEEP;
	AABB bounds(rig->get_global_position(), Vector3());
	if (camera_culling || discover_wind || cull_distance > 0 || !wind_path.is_empty() || !additional_wind_paths.is_empty()) {
		bounds.position = rig->to_global(rig->get_bone_global_pose(bones[0]).origin);
		for (int bone : bones) {
			bounds.expand_to(rig->to_global(rig->get_bone_global_pose(bone).origin));
		}
	}
	environment.state = environment.evaluate(this, get_global_position(), bounds.grow(chain.settings.particle_radius), camera_culling, distance_reference, cull_distance, fade_ratio, visibility_notifier);
	if (environment.state == ClothEnvironment::RESET || environment.state == ClothEnvironment::DISTANT) {
		reset_to_pose();
		chain.last_steps = 0;
		chain.effective_weight = 0;
		chain.max_speed = 0;
		return;
	}
	if (environment.state == ClothEnvironment::KEEP && !reset_pending) {
		resume_pending = true;
	}
	if (frozen || environment.state == ClothEnvironment::KEEP) {
		chain.last_steps = 0;
		chain.max_speed = 0;
		if (!pause_mesh_updates && cached_local.size() == bones.size()) {
			for (uint32_t i = 0; i < bones.size(); ++i) {
				rig->set_bone_pose(bones[i], cached_local[i]);
			}
		}
		return;
	}

	const Transform3D world = rig->get_global_transform();
	if (!world.is_finite() || !world.basis.is_conformal() || Math::abs(world.basis.determinant()) <= CMP_EPSILON) {
		reset_to_pose();
		return;
	}
	const bool mirrored = world.basis.determinant() < 0;
	if (mirrored != reflected) {
		reset_to_pose();
		reflected = mirrored;
	}
	const real_t scale = world.basis.get_column(1).length();
	if (!reset_pending && !Math::is_equal_approx(scale, initial_scale)) {
		chain.rescale(scale / initial_scale);
		initial_scale = scale;
	}
	if (reset_pending) {
		origin = world.origin;
		initial_scale = scale;
		reset_pending = true;
	}
	follow_anchor(rig);
	Vector3 offset = world.origin - origin;
	if (offset.length_squared() > 1024) {
		chain.teleport({}, cloth_sim::pack(-offset));
		origin = world.origin;
		offset = Vector3();
	}
	if (resume_pending && !reset_pending) {
		resume_deltas.resize(bones.size());
	}
	for (uint32_t i = 0; i < bones.size(); ++i) {
		if (parents[i] >= 0 && !input.is_pin(i)) {
			continue;
		}
		const int parent = input.is_pin(i) ? bones[i] : parent_bones[i];
		Transform3D carrier = parent >= 0 ? world * rig->get_bone_global_pose(parent) : world;
		if (!carrier.is_finite() || !carrier.basis.is_conformal() || Math::abs(carrier.basis.determinant()) <= CMP_EPSILON) {
			reset_to_pose();
			return;
		}
		carrier.basis.orthonormalize();
		if (resume_pending && !reset_pending) {
			const Transform3D &old = last_carriers[i];
			const Basis rotation = carrier.basis * old.basis.transposed();
			const Vector3 shift = carrier.origin - origin - rotation.xform(old.origin - origin);
			resume_deltas[i] = { cloth_sim::pack_rotation(rotation.get_rotation_quaternion()), cloth_sim::pack(shift) };
		}
		last_carriers[i] = carrier;
	}
	input.origin = cloth_sim::pack(offset);
	input.world_rotation = cloth_sim::pack_rotation(world.basis.get_rotation_quaternion());
	for (uint32_t i = 0; i < bones.size(); ++i) {
		poses[i] = rig->get_bone_global_pose(bones[i]);
		if (!poses[i].is_finite() || poses[i].basis.determinant() <= CMP_EPSILON || !poses[i].basis.is_conformal()) {
			reset_to_pose();
			return;
		}
		input.rotations[i] = cloth_sim::pack_rotation(poses[i].basis.get_rotation_quaternion());
		input.pose[i] = cloth_sim::pack(world.basis.xform(poses[i].origin) + offset);
		const int axis = int(chain.settings.normal_axis);
		input.normals[i] = cloth_sim::pack(world.basis.xform(poses[i].basis.get_column(axis % 3)).normalized() * (axis < 3 ? 1 : -1));
	}
	fixed_frame.sample(input, parents, chain.settings.gravity_direction, reset_pending);
	sample_contacts(rig);
	if (reset_pending || chain.output.size() != input.pose.size()) {
		cloth_sim::Input rest = input;
		bool valid_pose = !initial_pose.is_empty();
		for (uint32_t i = 0; valid_pose && i < bones.size(); ++i) {
			Variant value = initial_pose.get(String(rig->get_bone_name(bones[i])), Variant());
			if (value.get_type() != Variant::TRANSFORM3D) {
				valid_pose = false;
				break;
			}
			const Transform3D bind = value;
			if (!bind.is_finite() || bind.basis.determinant() <= CMP_EPSILON) {
				valid_pose = false;
				break;
			}
			rest.pose[i] = cloth_sim::pack(world.basis.xform(bind.origin) + offset);
			rest.rotations[i] = cloth_sim::pack_rotation(bind.basis.get_rotation_quaternion());
		}
		if (!valid_pose) {
			rest = input;
		}
		bool reusable = prepared_network && prepared_parents == parents && size_t(prepared_rest.size()) == rest.pose.size();
		for (int i = 0; reusable && i < prepared_rest.size(); ++i) {
			reusable = prepared_rest[i].is_equal_approx(cloth_sim::unpack(rest.pose[i]) - offset);
		}
		// Bone networks are built in world space, so the signed rest
		// hinges and volumes already include reflection. Mesh proxies differ.
		build_data = reusable ? prepared_network : make_network(rest.pose, parents, input.bone_flags);
		if (!build_data) {
			if (has_connections(SNAME("build_completed"))) {
				call_deferred("emit_signal", "build_completed", false);
			}
			reset_to_pose();
			return;
		}
		chain.reset(rest, build_data);
		if (has_connections(SNAME("build_completed"))) {
			call_deferred("emit_signal", "build_completed", true);
		}
		reset_pending = false;
	} else if (resume_pending) {
		chain.resume(input, resume_deltas);
	}
	resume_pending = false;
	if (!pending_force.is_zero_approx()) {
		chain.add_force(cloth_sim::pack(pending_force), force_mode == VELOCITY_CHANGE || force_mode == VELOCITY_CHANGE_WITHOUT_DEPTH, force_mode >= VELOCITY_ADD_WITHOUT_DEPTH);
		pending_force = Vector3();
	}
	environment.discover_wind = discover_wind;
	input.wind = environment.wind(this, wind_path, additional_wind_paths, bounds.get_center());
	if (has_connections(SNAME("pre_simulation"))) {
		call_deferred("emit_signal", "pre_simulation");
	}
	const auto prior_settings = chain.settings;
	ClothEnvironment::apply_clock(chain.settings, use_project_clock);
	chain.settings.distance_weight *= environment.weight;
	if (mode == BONE_CLOTH && (self_collision || !collision_partner.is_empty())) {
		std::vector<cloth_sim::SimulationPiece> pieces(1);
		pieces[0].chain = &chain;
		pieces[0].input = &input;
		pieces[0].delta = was_kept ? 0 : p_delta;
		pieces[0].self_collision = self_collision;
		pieces[0].thickness = surface_thickness * chain.get_scale_ratio();
		auto *peer = collision_partner.is_empty() ? nullptr : Object::cast_to<ClothRigModifier3D>(get_node_or_null(collision_partner));
		if (peer && peer != this && peer->mode == BONE_CLOTH && peer->is_active() && !peer->reset_pending && peer->get_world_3d() == get_world_3d() && !peer->chain.output.empty()) {
			pieces[0].partner = 1;
			auto &other = pieces.emplace_back();
			other.chain = &peer->chain;
			other.input = &peer->input;
			other.held_pose = peer->chain.output;
			other.offset = cloth_sim::pack(peer->origin - origin);
			other.thickness = peer->surface_thickness * peer->chain.get_scale_ratio();
		}
		cloth_sim::SimulationGroup::advance(pieces);
	} else {
		chain.advance(input, was_kept ? 0 : p_delta);
	}
	chain.settings = prior_settings;
	if (has_connections(SNAME("post_simulation"))) {
		call_deferred("emit_signal", "post_simulation");
	}
	if (!pause_mesh_updates && chain.effective_weight > 0) {
		write_chain(rig, world);
	} else if (!pause_mesh_updates) {
		cached_local.clear();
	}
}

PackedVector3Array ClothRigModifier3D::get_connection_lines() const {
	PackedVector3Array lines;
	Skeleton3D *rig = get_skeleton();
	if (!rig || reset_pending || !build_data) {
		return lines;
	}
	for (const auto &edge : build_data->edges) {
		for (int index : edge) {
			lines.push_back(rig->to_local(origin + cloth_sim::unpack(chain.output[index])));
		}
	}
	return lines;
}
