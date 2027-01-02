/**************************************************************************/
/*  cloth_environment.cpp                                                 */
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

#include "cloth_environment.h"

#include "cloth_space.h"

#include "core/config/project_settings.h"
#include "core/object/class_db.h"
#include "scene/3d/camera_3d.h"
#include "scene/3d/visible_on_screen_notifier_3d.h"
#include "scene/main/scene_tree.h"
#include "scene/main/viewport.h"
#include "scene/resources/3d/world_3d.h"

Transform3D ClothEnvironment::anchor_delta(const Transform3D &p_motion, const Vector3 &p_previous_origin, real_t p_inertia) {
	if (p_inertia <= 0) {
		return p_motion;
	}
	// Weight the component's displacement separately from
	// the rotation. Interpolating a world transform about (0,0,0) drifts.
	const real_t follow = 1 - p_inertia;
	const Basis turn(Quaternion().slerp(p_motion.basis.get_rotation_quaternion(), follow));
	const Vector3 next = p_previous_origin.lerp(p_motion.xform(p_previous_origin), follow);
	return Transform3D(turn, next - turn.xform(p_previous_origin));
}

void ClothEnvironment::apply_clock(cloth_sim::Settings &settings, bool project, bool unscaled) {
	if (project) {
		settings.frequency = CLAMP(int(GLOBAL_GET("physics/cloth_sim/frequency")), 30, 150);
		settings.max_steps = CLAMP(int(GLOBAL_GET("physics/cloth_sim/max_steps")), 1, 5);
	}
	if (unscaled) {
		return;
	}
	const float factor = GLOBAL_GET("physics/cloth_sim/time_scale");
	if (Math::is_finite(factor)) {
		settings.time_scale *= CLAMP(factor, 0.f, 1.f);
	}
}

int ClothEnvironment::split_threshold(int local, bool project) {
	return project ? CLAMP(int(GLOBAL_GET("physics/cloth_sim/auto_split_threshold")), 257, 1048576) : local;
}

void ClothWindZone3D::_notification(int p_what) {
	if (p_what == NOTIFICATION_ENTER_TREE) {
		add_to_group(SNAME("_cloth_wind_zones"));
	}
	if (p_what == NOTIFICATION_EXIT_TREE) {
		remove_from_group(SNAME("_cloth_wind_zones"));
	}
}

void ClothWindZone3D::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_mode", "mode"), &ClothWindZone3D::set_mode);
	ClassDB::bind_method(D_METHOD("get_mode"), &ClothWindZone3D::get_mode);
	ClassDB::bind_method(D_METHOD("set_attenuation", "curve"), &ClothWindZone3D::set_attenuation);
	ClassDB::bind_method(D_METHOD("get_attenuation"), &ClothWindZone3D::get_attenuation);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "mode", PROPERTY_HINT_ENUM, "Global Direction,Sphere Direction,Box Direction,Sphere Radial"), "set_mode", "get_mode");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "attenuation", PROPERTY_HINT_RESOURCE_TYPE, "Curve"), "set_attenuation", "get_attenuation");
	BIND_ENUM_CONSTANT(GLOBAL_DIRECTION);
	BIND_ENUM_CONSTANT(SPHERE_DIRECTION);
	BIND_ENUM_CONSTANT(BOX_DIRECTION);
	BIND_ENUM_CONSTANT(SPHERE_RADIAL);

	ClassDB::bind_method(D_METHOD("set_additive", "value"), &ClothWindZone3D::set_additive);
	ClassDB::bind_method(D_METHOD("get_additive"), &ClothWindZone3D::get_additive);
	ClassDB::bind_method(D_METHOD("set_box_size", "value"), &ClothWindZone3D::set_box_size);
	ClassDB::bind_method(D_METHOD("get_box_size"), &ClothWindZone3D::get_box_size);
	ClassDB::bind_method(D_METHOD("set_turbulence_seed", "value"), &ClothWindZone3D::set_turbulence_seed);
	ClassDB::bind_method(D_METHOD("get_turbulence_seed"), &ClothWindZone3D::get_turbulence_seed);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "additive"), "set_additive", "get_additive");
	ADD_PROPERTY(PropertyInfo(Variant::VECTOR3, "box_size"), "set_box_size", "get_box_size");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "turbulence_seed"), "set_turbulence_seed", "get_turbulence_seed");

	ClassDB::bind_method(D_METHOD("set_strength", "value"), &ClothWindZone3D::set_strength);
	ClassDB::bind_method(D_METHOD("get_strength"), &ClothWindZone3D::get_strength);
	ClassDB::bind_method(D_METHOD("set_turbulence", "value"), &ClothWindZone3D::set_turbulence);
	ClassDB::bind_method(D_METHOD("get_turbulence"), &ClothWindZone3D::get_turbulence);
	ClassDB::bind_method(D_METHOD("set_radius", "value"), &ClothWindZone3D::set_radius);
	ClassDB::bind_method(D_METHOD("get_radius"), &ClothWindZone3D::get_radius);
	ClassDB::bind_method(D_METHOD("set_enabled", "value"), &ClothWindZone3D::set_enabled);
	ClassDB::bind_method(D_METHOD("get_enabled"), &ClothWindZone3D::get_enabled);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "strength", PROPERTY_HINT_RANGE, "0,100,0.1"), "set_strength", "get_strength");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "turbulence", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_turbulence", "get_turbulence");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "radius", PROPERTY_HINT_RANGE, "0,1000,0.1"), "set_radius", "get_radius");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "enabled"), "set_enabled", "get_enabled");
}

void ClothWindZone3D::_validate_property(PropertyInfo &p_property) const {
	const StringName &name = p_property.name;
	if ((name == "box_size" && mode != BOX_DIRECTION) ||
			(name == "radius" && mode != SPHERE_DIRECTION && mode != SPHERE_RADIAL) ||
			(name == "attenuation" && mode != SPHERE_RADIAL)) {
		p_property.usage &= ~PROPERTY_USAGE_EDITOR;
	}
}

bool ClothWindZone3D::sample(const Vector3 &p_at, Vector3 &r_force, real_t &r_volume) const {
	const Transform3D world = get_global_transform();
	if (!enabled || !world.is_finite() || Math::abs(world.basis.determinant()) < CMP_EPSILON) {
		return false;
	}
	const Vector3 local = world.affine_inverse().xform(p_at);
	const real_t distance = local.length();
	real_t gain = 1;
	const bool is_radial = mode == SPHERE_RADIAL;
	if (mode == BOX_DIRECTION) {
		if (!box_size.is_finite() || box_size[box_size.min_axis_index()] <= 0) {
			return false;
		}
		Vector3 gap = box_size - local.abs() * 2;
		if (gap[gap.min_axis_index()] < 0) {
			return false;
		}
		r_volume = box_size.x * box_size.y * box_size.z * Math::abs(world.basis.determinant());
	} else if (mode == SPHERE_RADIAL || mode == SPHERE_DIRECTION) {
		if (radius <= 0) {
			return false;
		}
		if (distance > radius) {
			return false;
		}
		r_volume = (4.0f * Math::PI / 3.0f) * radius * radius * radius * Math::abs(world.basis.determinant());
		if (is_radial) {
			gain = attenuation.is_valid() ? CLAMP(attenuation->sample_baked(distance / radius), 0.0f, 1.0f) : 1 - distance / radius;
		}
	} else {
		r_volume = INFINITY;
	}
	if (is_radial && distance <= CMP_EPSILON) {
		return false;
	}
	Vector3 dir = is_radial ? (p_at - world.origin).normalized() : -world.basis.get_column(2).normalized();
	r_force = dir * strength * gain;
	return r_force.is_finite();
}

cloth_sim::WindZones ClothEnvironment::wind(Node3D *p_owner, const NodePath &p_path, const TypedArray<NodePath> &p_extra, const Vector3 &p_center) {
	cloth_sim::WindZones zones{};
	real_t volume = INFINITY;
	ClothWindZone3D *additive[3] = {};
	int count = 0;
	Vector<Node *> discovered;
	if (discover_wind) {
		discovered = p_owner->get_tree()->get_nodes_in_group(SNAME("_cloth_wind_zones"));
	}
	HashSet<ObjectID> seen;
	for (int i = -1; i < p_extra.size() + discovered.size(); ++i) {
		ClothWindZone3D *zone = nullptr;
		if (i < p_extra.size()) {
			const NodePath path = i < 0 ? p_path : NodePath(p_extra[i]);
			if (path.is_empty()) {
				continue;
			}
			zone = Object::cast_to<ClothWindZone3D>(p_owner->get_node_or_null(path));
		} else {
			zone = Object::cast_to<ClothWindZone3D>(discovered[i - p_extra.size()]);
		}
		if (zone && discover_wind) {
			if (seen.has(zone->get_instance_id())) {
				continue;
			}
			seen.insert(zone->get_instance_id());
		}
		if (!zone || !zone->is_inside_tree() || zone->get_world_3d() != p_owner->get_world_3d()) {
			continue;
		}
		Vector3 force;
		real_t size;
		if (!zone->sample(p_center, force, size)) {
			continue;
		}
		const cloth_sim::Wind sample = { uint64_t(zone->get_instance_id()), cloth_sim::pack(force), zone->get_turbulence(), zone->get_turbulence_seed() };
		// Select the smallest containing zone plus three additive winds.
		if (zone->get_additive()) {
			if (count < 3 && zone != additive[0] && zone != additive[1] && zone != additive[2]) {
				additive[count++] = zone;
				zones[count] = sample;
			}
		} else if (size <= volume) {
			zones[0] = sample;
			volume = size;
		}
	}
	return zones;
}

ClothEnvironment::Visibility ClothEnvironment::evaluate(Node3D *p_owner, const Vector3 &p_center, const AABB &p_world_bounds, int p_mode, const NodePath &p_reference, float p_distance, float p_fade, const NodePath &p_notifier) {
	Camera3D *camera = p_owner->get_viewport()->get_camera_3d();
	Node3D *reference = p_reference.is_empty() ? camera : Object::cast_to<Node3D>(p_owner->get_node_or_null(p_reference));
	weight = 1;
	if (p_distance > 0 && reference && reference->is_inside_tree() && reference->get_world_3d() == p_owner->get_world_3d()) {
		const float gap = p_distance - reference->get_global_position().distance_to(p_center);
		if (gap <= 0) {
			weight = 0;
			return DISTANT;
		}
		if (p_fade > 0) {
			weight = MIN(1.0f, gap / (p_distance * p_fade));
		}
	}
	if (p_mode && !p_notifier.is_empty()) {
		auto *notifier = Object::cast_to<VisibleOnScreenNotifier3D>(p_owner->get_node_or_null(p_notifier));
		if (notifier && notifier->is_inside_tree() && notifier->get_world_3d() == p_owner->get_world_3d()) {
			return notifier->is_on_screen() ? ACTIVE : (p_mode == 1 ? RESET : KEEP);
		}
	}
	if (p_mode && camera && camera->is_inside_tree()) {
		for (const Plane &plane : camera->get_frustum()) {
			if (plane.distance_to(p_world_bounds.get_center()) > plane.normal.abs().dot(p_world_bounds.size) * 0.5f) {
				return p_mode == 1 ? RESET : KEEP;
			}
		}
	}
	return ACTIVE;
}
