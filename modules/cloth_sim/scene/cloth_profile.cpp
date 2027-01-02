/**************************************************************************/
/*  cloth_profile.cpp                                                     */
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

#include "cloth_profile.h"

#include "cloth_space.h"

#include "core/object/callable_mp.h"
#include "core/object/class_db.h"

namespace {
struct Field {
	const char *name;
	float cloth_sim::Settings::*member;
	float minimum;
	float maximum;
};
constexpr Field fields[] = {
	{ "gravity", &cloth_sim::Settings::gravity, 0, 100 },
	{ "gravity_falloff", &cloth_sim::Settings::gravity_falloff, 0, 1 },
	{ "damping", &cloth_sim::Settings::damping, 0, 1 },
	{ "world_inertia", &cloth_sim::Settings::world_inertia, 0, 1 },
	{ "local_inertia", &cloth_sim::Settings::local_inertia, 0, 1 },
	{ "particle_speed_limit", &cloth_sim::Settings::particle_speed_limit, -1, 1000 },
	{ "tether_compression", &cloth_sim::Settings::tether_compression, 0, 1 },
	{ "distance_stiffness", &cloth_sim::Settings::distance_stiffness, 0, 1 },
	{ "angle_recovery_stiffness", &cloth_sim::Settings::angle_recovery_stiffness, 0, 1 },
	{ "angle_limit", &cloth_sim::Settings::angle_limit, 0, 180 },
	{ "max_displacement", &cloth_sim::Settings::max_displacement, 0, 100 },
	{ "backstop_radius", &cloth_sim::Settings::backstop_radius, 0, 100 },
	{ "spring_stiffness", &cloth_sim::Settings::spring_stiffness, 0, 1 },
	{ "spring_max_offset", &cloth_sim::Settings::spring_max_offset, 0, 100 },
	{ "particle_radius", &cloth_sim::Settings::particle_radius, 0, 10 },
	{ "friction", &cloth_sim::Settings::friction, 0, 1 },
	{ "spring_normal_ratio", &cloth_sim::Settings::spring_normal_ratio, 0, 1 },
	{ "world_angular_speed_limit", &cloth_sim::Settings::world_angular_speed_limit, -1, 10000 },
	{ "bending", &cloth_sim::Settings::bending, 0, 1 },
	{ "wind_influence", &cloth_sim::Settings::wind_influence, 0, 2 },
	{ "wind_depth_falloff", &cloth_sim::Settings::wind_depth_falloff, 0, 1 },
	{ "wind_frequency", &cloth_sim::Settings::wind_frequency, 0, 2 },
	{ "wind_turbulence", &cloth_sim::Settings::wind_turbulence, 0, 2 },
	{ "wind_blend", &cloth_sim::Settings::wind_blend, 0, 1 },
	{ "wind_synchronization", &cloth_sim::Settings::wind_synchronization, 0, 1 },
	{ "motion_wind_strength", &cloth_sim::Settings::motion_wind_strength, 0, 10 },
	{ "angle_limit_stiffness", &cloth_sim::Settings::angle_limit_stiffness, 0, 1 },
	{ "angle_gravity_falloff", &cloth_sim::Settings::angle_gravity_falloff, 0, 1 },
	{ "restoration_attenuation", &cloth_sim::Settings::restoration_attenuation, 0, 1 },
	{ "motion_stiffness", &cloth_sim::Settings::motion_stiffness, 0, 1 },
	{ "backstop_distance", &cloth_sim::Settings::backstop_distance, 0, 100 },
	{ "animation_pose_ratio", &cloth_sim::Settings::animation_pose_ratio, 0, 1 },
	{ "depth_inertia", &cloth_sim::Settings::depth_inertia, 0, 1 },
	{ "movement_smoothing", &cloth_sim::Settings::movement_smoothing, 0, 1 },
	{ "world_linear_speed_limit", &cloth_sim::Settings::world_linear_speed_limit, -1, 1000 },
	{ "local_linear_speed_limit", &cloth_sim::Settings::local_linear_speed_limit, -1, 1000 },
	{ "local_angular_speed_limit", &cloth_sim::Settings::local_angular_speed_limit, -1, 10000 },
	{ "centrifugal_acceleration", &cloth_sim::Settings::centrifugal_acceleration, 0, 1 },
	{ "teleport_mode", &cloth_sim::Settings::teleport_mode, 0, 2 },
	{ "teleport_distance", &cloth_sim::Settings::teleport_distance, 0, 10000 },
	{ "teleport_rotation", &cloth_sim::Settings::teleport_rotation, 0, 3600 },
	{ "spring_noise", &cloth_sim::Settings::spring_noise, 0, 1 },
	{ "normal_axis", &cloth_sim::Settings::normal_axis, 0, 5 },
	{ "spring_contact_limit", &cloth_sim::Settings::spring_contact_limit, 0, 10 },
};
struct CurveField {
	const char *name;
	cloth_sim::DepthCurve cloth_sim::Settings::*member;
};
constexpr CurveField depth_fields[] = {
	{ "damping_curve", &cloth_sim::Settings::damping_curve },
	{ "distance_stiffness_curve", &cloth_sim::Settings::distance_stiffness_curve },
	{ "angle_recovery_curve", &cloth_sim::Settings::angle_recovery_curve },
	{ "angle_limit_curve", &cloth_sim::Settings::angle_limit_curve },
	{ "particle_radius_curve", &cloth_sim::Settings::particle_radius_curve },
	{ "max_displacement_curve", &cloth_sim::Settings::max_displacement_curve },
	{ "backstop_curve", &cloth_sim::Settings::backstop_curve },
	{ "surface_thickness_curve", &cloth_sim::Settings::surface_thickness_curve },
	{ "spring_contact_limit_curve", &cloth_sim::Settings::spring_contact_limit_curve },
};
static_assert(std::size(fields) == ClothProfile::SCALAR_COUNT);
} // namespace

void ClothProfile::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_collision_enabled", "value"), &ClothProfile::set_collision_enabled);
	ClassDB::bind_method(D_METHOD("get_collision_enabled"), &ClothProfile::get_collision_enabled);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "collision_enabled"), "set_collision_enabled", "get_collision_enabled");
	ClassDB::bind_method(D_METHOD("set_edge_collision", "value"), &ClothProfile::set_edge_collision);
	ClassDB::bind_method(D_METHOD("get_edge_collision"), &ClothProfile::get_edge_collision);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "edge_collision"), "set_edge_collision", "get_edge_collision");
	ClassDB::bind_method(D_METHOD("set_gravity_direction", "direction"), &ClothProfile::set_gravity_direction);
	ClassDB::bind_method(D_METHOD("get_gravity_direction"), &ClothProfile::get_gravity_direction);
	ADD_PROPERTY(PropertyInfo(Variant::VECTOR3, "gravity_direction"), "set_gravity_direction", "get_gravity_direction");
	ClassDB::bind_method(D_METHOD("_set_option", "index", "value"), &ClothProfile::set_option);
	ClassDB::bind_method(D_METHOD("_get_option", "index"), &ClothProfile::get_option);
	ClassDB::bind_method(D_METHOD("set_parameter", "index", "value"), &ClothProfile::set_parameter);
	ClassDB::bind_method(D_METHOD("get_parameter", "index"), &ClothProfile::get_parameter);
	ClassDB::bind_method(D_METHOD("set_depth_curve", "index", "curve"), &ClothProfile::set_depth_curve);
	ClassDB::bind_method(D_METHOD("get_depth_curve", "index"), &ClothProfile::get_depth_curve);
	for (int i = 0; i < SCALAR_COUNT; ++i) {
		switch (i) {
			case GRAVITY:
				ADD_GROUP("Forces", "");
				break;
			case WORLD_INERTIA:
				ADD_GROUP("Inertia", "");
				break;
			case TETHER_COMPRESSION:
				ADD_GROUP("Constraints", "");
				break;
			case SPRING_STIFFNESS:
				ADD_GROUP("Spring", "");
				break;
			case PARTICLE_RADIUS:
				ADD_GROUP("Contact and limits", "");
				break;
			case WIND_INFLUENCE:
				ADD_GROUP("Wind", "");
				break;
			case ANGLE_LIMIT_STIFFNESS:
				ADD_GROUP("Pose and motion", "");
				break;
			case MOVEMENT_SMOOTHING:
				ADD_GROUP("Movement and teleport", "");
				break;
			case SPRING_NOISE:
				ADD_GROUP("Bone spring", "");
				break;
		}
		const PropertyInfo info = ClothProfile::scalar_property(i);
		if (info.hint == PROPERTY_HINT_ENUM) {
			ADD_PROPERTYI(info, "_set_option", "_get_option", i);
		} else {
			ADD_PROPERTYI(info, "set_parameter", "get_parameter", i);
		}
	}
	ADD_GROUP("Depth curves", "");
	for (int i = 0; i < int(std::size(depth_fields)); ++i) {
		ADD_PROPERTYI(PropertyInfo(Variant::OBJECT, depth_fields[i].name, PROPERTY_HINT_RESOURCE_TYPE, "Curve"), "set_depth_curve", "get_depth_curve", i);
	}
}

PropertyInfo ClothProfile::scalar_property(int p_index) {
	ERR_FAIL_INDEX_V(p_index, SCALAR_COUNT, PropertyInfo());
	const auto &field = fields[p_index];
	if (p_index == TELEPORT_MODE || p_index == NORMAL_AXIS) {
		return PropertyInfo(Variant::INT, field.name, PROPERTY_HINT_ENUM, p_index == TELEPORT_MODE ? "None,Reset,Keep" : "+X,+Y,+Z,-X,-Y,-Z");
	}
	return PropertyInfo(Variant::FLOAT, field.name, PROPERTY_HINT_RANGE, itos(int(field.minimum)) + "," + itos(int(field.maximum)) + ",0.001");
}

StringName ClothProfile::parameter_name(int p_index) {
	ERR_FAIL_INDEX_V(p_index, PARAMETER_COUNT, StringName());
	if (p_index == COLLISION_ENABLED) {
		return SNAME("collision_enabled");
	}
	if (p_index == EDGE_COLLISION) {
		return SNAME("edge_collision");
	}
	return p_index == GRAVITY_DIRECTION ? StringName("gravity_direction") : StringName(fields[p_index].name);
}

void ClothProfile::set_gravity_direction(const Vector3 &p_direction) {
	if (p_direction.is_finite() && Math::is_finite(p_direction.length_squared())) {
		settings.gravity_direction = cloth_sim::pack(p_direction.normalized());
		emit_changed();
	}
}

Vector3 ClothProfile::get_gravity_direction() const {
	return cloth_sim::unpack(settings.gravity_direction);
}

int ClothProfile::find_parameter(const StringName &p_name) {
	if (p_name == SNAME("collision_enabled")) {
		return COLLISION_ENABLED;
	}
	if (p_name == SNAME("edge_collision")) {
		return EDGE_COLLISION;
	}
	if (p_name == SNAME("gravity_direction")) {
		return GRAVITY_DIRECTION;
	}
	for (int i = 0; i < SCALAR_COUNT; ++i) {
		if (p_name == fields[i].name) {
			return i;
		}
	}
	return -1;
}

static float clamp_parameter(int p_index, float p_value) {
	const Field &field = fields[p_index];
	const bool discrete = p_index == ClothProfile::NORMAL_AXIS || p_index == ClothProfile::TELEPORT_MODE;
	return CLAMP(discrete ? Math::round(p_value) : p_value, field.minimum, field.maximum);
}

void ClothProfile::set_parameter(int p_index, float p_value) {
	ERR_FAIL_INDEX(p_index, SCALAR_COUNT);
	if (Math::is_finite(p_value)) {
		const Field &field = fields[p_index];
		settings.*field.member = clamp_parameter(p_index, p_value);
		emit_changed();
	}
}

float ClothProfile::get_parameter(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, SCALAR_COUNT, 0);
	return settings.*fields[p_index].member;
}

void ClothProfile::set_depth_curve(int p_index, const Ref<Curve> &p_curve) {
	static_assert(sizeof(curves) / sizeof(curves[0]) == std::size(depth_fields));
	ERR_FAIL_INDEX(p_index, int(std::size(curves)));
	Ref<Curve> &curve = curves[p_index];
	if (curve == p_curve) {
		return;
	}
	const Callable changed = callable_mp(this, &ClothProfile::bake_curves);
	if (curve.is_valid()) {
		curve->disconnect_changed(changed);
	}
	curve = p_curve;
	if (curve.is_valid()) {
		curve->connect_changed(changed, CONNECT_REFERENCE_COUNTED);
	}
	bake_curves();
}

Ref<Curve> ClothProfile::get_depth_curve(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, int(std::size(curves)), Ref<Curve>());
	return curves[p_index];
}

void ClothProfile::bake_curves() {
	settings.variable_thickness = false;
	for (size_t i = 0; i < std::size(curves); ++i) {
		auto &table = (settings.*depth_fields[i].member).samples;
		for (size_t j = 0; j < table.size(); ++j) {
			const real_t value = curves[i].is_valid() && curves[i]->get_point_count() ? curves[i]->sample(real_t(j) / (table.size() - 1)) : 1;
			const auto field = depth_fields[i].member;
			const bool normalized = field == &cloth_sim::Settings::damping_curve || field == &cloth_sim::Settings::angle_recovery_curve || field == &cloth_sim::Settings::distance_stiffness_curve;
			table[j] = Math::is_finite(value) ? CLAMP(float(value), 0.0f, normalized ? 1.0f : 16.0f) : 1;
			if (field == &cloth_sim::Settings::surface_thickness_curve && table[j] != 1) {
				settings.variable_thickness = true;
			}
		}
	}
	emit_changed();
}

void ClothProfile::apply(const Ref<ClothProfile> &p_profile, const Overrides &p_overrides, cloth_sim::Settings &r_settings) {
	static const cloth_sim::Settings defaults;
	const auto &source = p_profile.is_valid() ? p_profile->settings : defaults;
	for (int i = 0; i < SCALAR_COUNT; ++i) {
		if (!p_overrides[i]) {
			r_settings.*fields[i].member = source.*fields[i].member;
		}
	}
	if (!p_overrides[COLLISION_ENABLED]) {
		r_settings.collision_enabled = source.collision_enabled;
	}
	if (!p_overrides[EDGE_COLLISION]) {
		r_settings.edge_collision = source.edge_collision;
	}
	if (!p_overrides[GRAVITY_DIRECTION]) {
		r_settings.gravity_direction = source.gravity_direction;
	}
	r_settings.variable_thickness = source.variable_thickness;
	for (const CurveField &field : depth_fields) {
		r_settings.*field.member = source.*field.member;
	}
}

void ClothProfile::set_instance_parameter(int p_index, float p_value, const Ref<ClothProfile> &p_profile, Overrides &r_overrides, cloth_sim::Settings &r_settings) {
	ERR_FAIL_INDEX(p_index, SCALAR_COUNT);
	if (!Math::is_finite(p_value)) {
		return;
	}
	const auto &field = fields[p_index];
	const float value = clamp_parameter(p_index, p_value);
	r_settings.*field.member = value;
	r_overrides[p_index] = p_profile.is_null() || p_profile->get_parameter(p_index) != value;
}
float ClothProfile::read_parameter(int p_index, const cloth_sim::Settings &p_settings) {
	ERR_FAIL_INDEX_V(p_index, SCALAR_COUNT, 0);
	return p_settings.*fields[p_index].member;
}

// PackedScene can omit native defaults even when they deliberately mask
// different profile values. Store those overrides by stable field name.
Dictionary ClothProfile::save_overrides(const Object *p_owner, const Overrides &p_overrides) {
	Dictionary values;
	for (int i = 0; i < PARAMETER_COUNT; ++i) {
		if (p_overrides[i]) {
			const StringName key = parameter_name(i);
			values[key] = p_owner->get(key);
		}
	}
	return values;
}
void ClothProfile::load_overrides(Object *p_owner, const Dictionary &p_values, Overrides &r_overrides) {
	for (int i = 0; i < PARAMETER_COUNT; ++i) {
		const StringName key = parameter_name(i);
		if (p_values.has(key)) {
			bool valid = false;
			p_owner->set(key, p_values[key], &valid);
			if (valid) {
				r_overrides.set(i);
			}
		}
	}
}
