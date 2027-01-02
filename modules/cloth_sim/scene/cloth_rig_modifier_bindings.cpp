/**************************************************************************/
/*  cloth_rig_modifier_bindings.cpp                                       */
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

#include "core/object/class_db.h"

void ClothRigModifier3D::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_contact_lines"), &ClothRigModifier3D::get_contact_lines);
	ClassDB::bind_method(D_METHOD("get_keep_on_disable"), &ClothRigModifier3D::get_keep_on_disable);
	ClassDB::bind_method(D_METHOD("set_keep_on_disable", "value"), &ClothRigModifier3D::set_keep_on_disable);
	ClassDB::bind_method(D_METHOD("get_use_project_clock"), &ClothRigModifier3D::get_use_project_clock);
	ClassDB::bind_method(D_METHOD("set_use_project_clock", "value"), &ClothRigModifier3D::set_use_project_clock);
	ClassDB::bind_method(D_METHOD("get_discover_wind"), &ClothRigModifier3D::get_discover_wind);
	ClassDB::bind_method(D_METHOD("set_discover_wind", "value"), &ClothRigModifier3D::set_discover_wind);
	ADD_SIGNAL(MethodInfo("build_completed", PropertyInfo(Variant::BOOL, "success")));
	ADD_SIGNAL(MethodInfo("post_simulation"));
	ADD_SIGNAL(MethodInfo("pre_simulation"));
	ClassDB::bind_method(D_METHOD("build"), &ClothRigModifier3D::build);
	ClassDB::bind_method(D_METHOD("capture_initial_pose"), &ClothRigModifier3D::capture_initial_pose);
	ClassDB::bind_method(D_METHOD("replace_bones", "mapping"), &ClothRigModifier3D::replace_bones);
	ClassDB::bind_method(D_METHOD("get_simulation_bones"), &ClothRigModifier3D::get_simulation_bones);
	ClassDB::bind_method(D_METHOD("get_initial_pose"), &ClothRigModifier3D::get_initial_pose);
	ClassDB::bind_method(D_METHOD("set_initial_pose", "value"), &ClothRigModifier3D::set_initial_pose);
	ClassDB::bind_method(D_METHOD("get_collision_partner"), &ClothRigModifier3D::get_collision_partner);
	ClassDB::bind_method(D_METHOD("set_collision_partner", "value"), &ClothRigModifier3D::set_collision_partner);
	ClassDB::bind_method(D_METHOD("get_self_collision"), &ClothRigModifier3D::get_self_collision);
	ClassDB::bind_method(D_METHOD("set_self_collision", "value"), &ClothRigModifier3D::set_self_collision);
	ClassDB::bind_method(D_METHOD("get_surface_twist"), &ClothRigModifier3D::get_surface_twist);
	ClassDB::bind_method(D_METHOD("set_surface_twist", "value"), &ClothRigModifier3D::set_surface_twist);
	ClassDB::bind_method(D_METHOD("get_fixed_bones"), &ClothRigModifier3D::get_fixed_bones);
	ClassDB::bind_method(D_METHOD("get_collision_exclusions"), &ClothRigModifier3D::get_collision_exclusions);
	ClassDB::bind_method(D_METHOD("get_excluded_branches"), &ClothRigModifier3D::get_excluded_branches);
	ClassDB::bind_method(D_METHOD("set_fixed_bones", "value"), &ClothRigModifier3D::set_fixed_bones);
	ClassDB::bind_method(D_METHOD("set_collision_exclusions", "value"), &ClothRigModifier3D::set_collision_exclusions);
	ClassDB::bind_method(D_METHOD("set_excluded_branches", "value"), &ClothRigModifier3D::set_excluded_branches);
	ClassDB::bind_method(D_METHOD("get_include_descendants"), &ClothRigModifier3D::get_include_descendants);
	ClassDB::bind_method(D_METHOD("set_include_descendants", "value"), &ClothRigModifier3D::set_include_descendants);
	ClassDB::bind_method(D_METHOD("_set_option", "index", "value"), &ClothRigModifier3D::set_option);
	ClassDB::bind_method(D_METHOD("_get_option", "index"), &ClothRigModifier3D::get_option);
	ClassDB::bind_method(D_METHOD("_set_scalar", "index", "value"), &ClothRigModifier3D::set_scalar);
	ClassDB::bind_method(D_METHOD("_get_scalar", "index"), &ClothRigModifier3D::get_scalar);
	ClassDB::bind_method(D_METHOD("set_visibility_notifier", "path"), &ClothRigModifier3D::set_visibility_notifier);
	ClassDB::bind_method(D_METHOD("get_visibility_notifier"), &ClothRigModifier3D::get_visibility_notifier);
	ClassDB::bind_method(D_METHOD("set_wind_frequency", "value"), &ClothRigModifier3D::set_wind_frequency);
	ClassDB::bind_method(D_METHOD("get_wind_frequency"), &ClothRigModifier3D::get_wind_frequency);
	ClassDB::bind_method(D_METHOD("set_wind_turbulence", "value"), &ClothRigModifier3D::set_wind_turbulence);
	ClassDB::bind_method(D_METHOD("get_wind_turbulence"), &ClothRigModifier3D::get_wind_turbulence);
	ClassDB::bind_method(D_METHOD("set_wind_blend", "value"), &ClothRigModifier3D::set_wind_blend);
	ClassDB::bind_method(D_METHOD("get_wind_blend"), &ClothRigModifier3D::get_wind_blend);
	ClassDB::bind_method(D_METHOD("set_wind_synchronization", "value"), &ClothRigModifier3D::set_wind_synchronization);
	ClassDB::bind_method(D_METHOD("get_wind_synchronization"), &ClothRigModifier3D::get_wind_synchronization);
	ClassDB::bind_method(D_METHOD("set_motion_wind_strength", "value"), &ClothRigModifier3D::set_motion_wind_strength);
	ClassDB::bind_method(D_METHOD("get_motion_wind_strength"), &ClothRigModifier3D::get_motion_wind_strength);
	ClassDB::bind_method(D_METHOD("set_additional_wind_paths", "value"), &ClothRigModifier3D::set_additional_wind_paths);
	ClassDB::bind_method(D_METHOD("get_additional_wind_paths"), &ClothRigModifier3D::get_additional_wind_paths);
	ClassDB::bind_method(D_METHOD("set_connection_mode", "value"), &ClothRigModifier3D::set_connection_mode);
	ClassDB::bind_method(D_METHOD("get_surface_thickness"), &ClothRigModifier3D::get_surface_thickness);
	ClassDB::bind_method(D_METHOD("set_surface_thickness", "value"), &ClothRigModifier3D::set_surface_thickness);
	ClassDB::bind_method(D_METHOD("get_connection_mode"), &ClothRigModifier3D::get_connection_mode);
	ClassDB::bind_method(D_METHOD("set_connection_groups", "value"), &ClothRigModifier3D::set_connection_groups);
	ClassDB::bind_method(D_METHOD("get_connection_groups"), &ClothRigModifier3D::get_connection_groups);
	ClassDB::bind_method(D_METHOD("set_wind_path", "value"), &ClothRigModifier3D::set_wind_path);
	ClassDB::bind_method(D_METHOD("get_wind_path"), &ClothRigModifier3D::get_wind_path);
	ClassDB::bind_method(D_METHOD("set_wind_influence", "value"), &ClothRigModifier3D::set_wind_influence);
	ClassDB::bind_method(D_METHOD("get_wind_influence"), &ClothRigModifier3D::get_wind_influence);
	ClassDB::bind_method(D_METHOD("set_wind_depth_falloff", "value"), &ClothRigModifier3D::set_wind_depth_falloff);
	ClassDB::bind_method(D_METHOD("get_wind_depth_falloff"), &ClothRigModifier3D::get_wind_depth_falloff);
	ClassDB::bind_method(D_METHOD("set_bending", "value"), &ClothRigModifier3D::set_bending);
	ClassDB::bind_method(D_METHOD("get_bending"), &ClothRigModifier3D::get_bending);
	ClassDB::bind_method(D_METHOD("set_collision_enabled", "value"), &ClothRigModifier3D::set_collision_enabled);
	ClassDB::bind_method(D_METHOD("get_collision_enabled"), &ClothRigModifier3D::get_collision_enabled);
	ClassDB::bind_method(D_METHOD("set_edge_collision", "value"), &ClothRigModifier3D::set_edge_collision);
	ClassDB::bind_method(D_METHOD("get_edge_collision"), &ClothRigModifier3D::get_edge_collision);
	ClassDB::bind_method(D_METHOD("set_camera_culling", "value"), &ClothRigModifier3D::set_camera_culling);
	ClassDB::bind_method(D_METHOD("get_camera_culling"), &ClothRigModifier3D::get_camera_culling);
	ClassDB::bind_method(D_METHOD("set_cull_distance", "value"), &ClothRigModifier3D::set_cull_distance);
	ClassDB::bind_method(D_METHOD("get_cull_distance"), &ClothRigModifier3D::get_cull_distance);
	ClassDB::bind_method(D_METHOD("set_fade_ratio", "value"), &ClothRigModifier3D::set_fade_ratio);
	ClassDB::bind_method(D_METHOD("get_fade_ratio"), &ClothRigModifier3D::get_fade_ratio);
	ClassDB::bind_method(D_METHOD("set_distance_reference", "value"), &ClothRigModifier3D::set_distance_reference);
	ClassDB::bind_method(D_METHOD("get_distance_reference"), &ClothRigModifier3D::get_distance_reference);
	ClassDB::bind_method(D_METHOD("get_bone_preview"), &ClothRigModifier3D::get_bone_preview);
	ClassDB::bind_method(D_METHOD("get_connection_lines"), &ClothRigModifier3D::get_connection_lines);
	ClassDB::bind_method(D_METHOD("get_visibility_state"), &ClothRigModifier3D::get_visibility_state);
	ClassDB::bind_method(D_METHOD("set_additional_chains", "pairs"), &ClothRigModifier3D::set_additional_chains);
	ClassDB::bind_method(D_METHOD("get_additional_chains"), &ClothRigModifier3D::get_additional_chains);
	ClassDB::bind_method(D_METHOD("_set_instance_values", "values"), &ClothRigModifier3D::set_instance_values);
	ClassDB::bind_method(D_METHOD("_profile_overrides"), &ClothRigModifier3D::profile_overrides);
	ClassDB::bind_method(D_METHOD("_get_instance_values"), &ClothRigModifier3D::get_instance_values);
	ClassDB::bind_method(D_METHOD("set_profile", "value"), &ClothRigModifier3D::set_profile);
	ClassDB::bind_method(D_METHOD("get_profile"), &ClothRigModifier3D::get_profile);
	ClassDB::bind_method(D_METHOD("set_collider_paths", "value"), &ClothRigModifier3D::set_collider_paths);
	ClassDB::bind_method(D_METHOD("get_collider_paths"), &ClothRigModifier3D::get_collider_paths);
	ClassDB::bind_method(D_METHOD("set_anchor_inertia", "value"), &ClothRigModifier3D::set_anchor_inertia);
	ClassDB::bind_method(D_METHOD("get_anchor_inertia"), &ClothRigModifier3D::get_anchor_inertia);
	ClassDB::bind_method(D_METHOD("set_anchor_path", "value"), &ClothRigModifier3D::set_anchor_path);
	ClassDB::bind_method(D_METHOD("get_anchor_path"), &ClothRigModifier3D::get_anchor_path);
	ClassDB::bind_method(D_METHOD("set_gravity_direction", "value"), &ClothRigModifier3D::set_gravity_direction);
	ClassDB::bind_method(D_METHOD("get_gravity_direction"), &ClothRigModifier3D::get_gravity_direction);
	ClassDB::bind_method(D_METHOD("set_friction", "value"), &ClothRigModifier3D::set_friction);
	ClassDB::bind_method(D_METHOD("get_friction"), &ClothRigModifier3D::get_friction);
	ClassDB::bind_method(D_METHOD("set_spring_normal_ratio", "value"), &ClothRigModifier3D::set_spring_normal_ratio);
	ClassDB::bind_method(D_METHOD("get_spring_normal_ratio"), &ClothRigModifier3D::get_spring_normal_ratio);
	ClassDB::bind_method(D_METHOD("set_world_angular_speed_limit", "value"), &ClothRigModifier3D::set_world_angular_speed_limit);
	ClassDB::bind_method(D_METHOD("get_world_angular_speed_limit"), &ClothRigModifier3D::get_world_angular_speed_limit);
	ClassDB::bind_method(D_METHOD("clear_profile_overrides"), &ClothRigModifier3D::clear_profile_overrides);
	ClassDB::bind_method(D_METHOD("get_collider_count"), &ClothRigModifier3D::get_collider_count);
	ClassDB::bind_method(D_METHOD("set_mode", "value"), &ClothRigModifier3D::set_mode);
	ClassDB::bind_method(D_METHOD("get_mode"), &ClothRigModifier3D::get_mode);
	ClassDB::bind_method(D_METHOD("set_bone_name", "value"), &ClothRigModifier3D::set_bone_name);
	ClassDB::bind_method(D_METHOD("get_bone_name"), &ClothRigModifier3D::get_bone_name);
	ClassDB::bind_method(D_METHOD("set_tip_bone_name", "value"), &ClothRigModifier3D::set_tip_bone_name);
	ClassDB::bind_method(D_METHOD("get_tip_bone_name"), &ClothRigModifier3D::get_tip_bone_name);
	ClassDB::bind_method(D_METHOD("set_frequency", "value"), &ClothRigModifier3D::set_frequency);
	ClassDB::bind_method(D_METHOD("get_frequency"), &ClothRigModifier3D::get_frequency);
	ClassDB::bind_method(D_METHOD("set_max_steps", "value"), &ClothRigModifier3D::set_max_steps);
	ClassDB::bind_method(D_METHOD("get_max_steps"), &ClothRigModifier3D::get_max_steps);
	ClassDB::bind_method(D_METHOD("set_prediction", "value"), &ClothRigModifier3D::set_prediction);
	ClassDB::bind_method(D_METHOD("get_prediction"), &ClothRigModifier3D::get_prediction);
	ClassDB::bind_method(D_METHOD("set_time_scale", "value"), &ClothRigModifier3D::set_time_scale);
	ClassDB::bind_method(D_METHOD("get_time_scale"), &ClothRigModifier3D::get_time_scale);
	ClassDB::bind_method(D_METHOD("set_blend_weight", "value"), &ClothRigModifier3D::set_blend_weight);
	ClassDB::bind_method(D_METHOD("get_blend_weight"), &ClothRigModifier3D::get_blend_weight);
	ClassDB::bind_method(D_METHOD("set_distance_weight", "value"), &ClothRigModifier3D::set_distance_weight);
	ClassDB::bind_method(D_METHOD("get_distance_weight"), &ClothRigModifier3D::get_distance_weight);
	ClassDB::bind_method(D_METHOD("set_stabilization_time", "value"), &ClothRigModifier3D::set_stabilization_time);
	ClassDB::bind_method(D_METHOD("get_stabilization_time"), &ClothRigModifier3D::get_stabilization_time);
	ClassDB::bind_method(D_METHOD("set_gravity", "value"), &ClothRigModifier3D::set_gravity);
	ClassDB::bind_method(D_METHOD("get_gravity"), &ClothRigModifier3D::get_gravity);
	ClassDB::bind_method(D_METHOD("set_gravity_falloff", "value"), &ClothRigModifier3D::set_gravity_falloff);
	ClassDB::bind_method(D_METHOD("get_gravity_falloff"), &ClothRigModifier3D::get_gravity_falloff);
	ClassDB::bind_method(D_METHOD("set_damping", "value"), &ClothRigModifier3D::set_damping);
	ClassDB::bind_method(D_METHOD("get_damping"), &ClothRigModifier3D::get_damping);
	ClassDB::bind_method(D_METHOD("set_world_inertia", "value"), &ClothRigModifier3D::set_world_inertia);
	ClassDB::bind_method(D_METHOD("get_world_inertia"), &ClothRigModifier3D::get_world_inertia);
	ClassDB::bind_method(D_METHOD("set_local_inertia", "value"), &ClothRigModifier3D::set_local_inertia);
	ClassDB::bind_method(D_METHOD("get_local_inertia"), &ClothRigModifier3D::get_local_inertia);
	ClassDB::bind_method(D_METHOD("set_particle_speed_limit", "value"), &ClothRigModifier3D::set_particle_speed_limit);
	ClassDB::bind_method(D_METHOD("get_particle_speed_limit"), &ClothRigModifier3D::get_particle_speed_limit);
	ClassDB::bind_method(D_METHOD("set_tether_compression", "value"), &ClothRigModifier3D::set_tether_compression);
	ClassDB::bind_method(D_METHOD("get_tether_compression"), &ClothRigModifier3D::get_tether_compression);
	ClassDB::bind_method(D_METHOD("set_distance_stiffness", "value"), &ClothRigModifier3D::set_distance_stiffness);
	ClassDB::bind_method(D_METHOD("get_distance_stiffness"), &ClothRigModifier3D::get_distance_stiffness);
	ClassDB::bind_method(D_METHOD("set_angle_recovery_stiffness", "value"), &ClothRigModifier3D::set_angle_recovery_stiffness);
	ClassDB::bind_method(D_METHOD("get_angle_recovery_stiffness"), &ClothRigModifier3D::get_angle_recovery_stiffness);
	ClassDB::bind_method(D_METHOD("set_angle_limit", "value"), &ClothRigModifier3D::set_angle_limit);
	ClassDB::bind_method(D_METHOD("get_angle_limit"), &ClothRigModifier3D::get_angle_limit);
	ClassDB::bind_method(D_METHOD("set_max_displacement", "value"), &ClothRigModifier3D::set_max_displacement);
	ClassDB::bind_method(D_METHOD("get_max_displacement"), &ClothRigModifier3D::get_max_displacement);
	ClassDB::bind_method(D_METHOD("set_backstop_radius", "value"), &ClothRigModifier3D::set_backstop_radius);
	ClassDB::bind_method(D_METHOD("get_backstop_radius"), &ClothRigModifier3D::get_backstop_radius);
	ClassDB::bind_method(D_METHOD("set_spring_stiffness", "value"), &ClothRigModifier3D::set_spring_stiffness);
	ClassDB::bind_method(D_METHOD("get_spring_stiffness"), &ClothRigModifier3D::get_spring_stiffness);
	ClassDB::bind_method(D_METHOD("set_spring_max_offset", "value"), &ClothRigModifier3D::set_spring_max_offset);
	ClassDB::bind_method(D_METHOD("get_spring_max_offset"), &ClothRigModifier3D::get_spring_max_offset);
	ClassDB::bind_method(D_METHOD("set_particle_radius", "value"), &ClothRigModifier3D::set_particle_radius);
	ClassDB::bind_method(D_METHOD("get_particle_radius"), &ClothRigModifier3D::get_particle_radius);
	ClassDB::bind_method(D_METHOD("set_root_rotation_weight", "value"), &ClothRigModifier3D::set_root_rotation_weight);
	ClassDB::bind_method(D_METHOD("get_root_rotation_weight"), &ClothRigModifier3D::get_root_rotation_weight);
	ClassDB::bind_method(D_METHOD("set_joint_rotation_blend", "value"), &ClothRigModifier3D::set_joint_rotation_blend);
	ClassDB::bind_method(D_METHOD("get_joint_rotation_blend"), &ClothRigModifier3D::get_joint_rotation_blend);
	ClassDB::bind_method(D_METHOD("reset_to_pose"), &ClothRigModifier3D::reset_to_pose);
	ClassDB::bind_method(D_METHOD("teleport", "delta"), &ClothRigModifier3D::teleport);
	ClassDB::bind_method(D_METHOD("add_force", "direction", "velocity", "force_mode"), &ClothRigModifier3D::add_force, DEFVAL(VELOCITY_ADD));
	ClassDB::bind_method(D_METHOD("set_frozen", "frozen"), &ClothRigModifier3D::set_frozen);
	ClassDB::bind_method(D_METHOD("set_pause_mesh_updates", "skip"), &ClothRigModifier3D::set_pause_mesh_updates);
	ClassDB::bind_method(D_METHOD("get_last_steps"), &ClothRigModifier3D::get_last_steps);
	ClassDB::bind_method(D_METHOD("get_max_speed"), &ClothRigModifier3D::get_max_speed);
	ClassDB::bind_method(D_METHOD("get_discarded_time"), &ClothRigModifier3D::get_discarded_time);
	ClassDB::bind_method(D_METHOD("get_effective_weight"), &ClothRigModifier3D::get_effective_weight);
	BIND_ENUM_CONSTANT(BONE_CLOTH);
	BIND_ENUM_CONSTANT(BONE_SPRING);
	BIND_ENUM_CONSTANT(MESH_DRIVER);
	BIND_ENUM_CONSTANT(VELOCITY_ADD);
	BIND_ENUM_CONSTANT(VELOCITY_CHANGE);
	BIND_ENUM_CONSTANT(VELOCITY_ADD_WITHOUT_DEPTH);
	BIND_ENUM_CONSTANT(VELOCITY_CHANGE_WITHOUT_DEPTH);

	const auto bind_parameter = [](ClothProfile::Parameter p_parameter) {
		const PropertyInfo info = ClothProfile::scalar_property(p_parameter);
		if (info.hint == PROPERTY_HINT_ENUM) {
			ADD_PROPERTYI(info, "_set_option", "_get_option", p_parameter);
		} else {
			ADD_PROPERTYI(info, "_set_scalar", "_get_scalar", p_parameter);
		}
	};

	ADD_PROPERTY(PropertyInfo(Variant::INT, "mode", PROPERTY_HINT_ENUM, "Bone Cloth,Bone Spring,Mesh Driver"), "set_mode", "get_mode");
	ADD_PROPERTY(PropertyInfo(Variant::STRING_NAME, "bone_name"), "set_bone_name", "get_bone_name");
	ADD_PROPERTY(PropertyInfo(Variant::STRING_NAME, "tip_bone_name"), "set_tip_bone_name", "get_tip_bone_name");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "profile", PROPERTY_HINT_RESOURCE_TYPE, "ClothProfile"), "set_profile", "get_profile");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "_instance_values", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_STORAGE | PROPERTY_USAGE_INTERNAL), "_set_instance_values", "_get_instance_values");

	ADD_GROUP("Bone Chains", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "include_descendants"), "set_include_descendants", "get_include_descendants");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_STRING_ARRAY, "fixed_bones"), "set_fixed_bones", "get_fixed_bones");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_STRING_ARRAY, "collision_exclusions"), "set_collision_exclusions", "get_collision_exclusions");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_STRING_ARRAY, "excluded_branches"), "set_excluded_branches", "get_excluded_branches");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_STRING_ARRAY, "additional_chains"), "set_additional_chains", "get_additional_chains");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "initial_pose"), "set_initial_pose", "get_initial_pose");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "surface_thickness", PROPERTY_HINT_RANGE, "0.001,0.05,0.001,suffix:m"), "set_surface_thickness", "get_surface_thickness");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "connection_mode", PROPERTY_HINT_ENUM, "Line,Automatic,Loop,Open"), "set_connection_mode", "get_connection_mode");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_INT32_ARRAY, "connection_groups"), "set_connection_groups", "get_connection_groups");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "surface_twist"), "set_surface_twist", "get_surface_twist");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "root_rotation_weight", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_root_rotation_weight", "get_root_rotation_weight");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "joint_rotation_blend", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_joint_rotation_blend", "get_joint_rotation_blend");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "distance_weight", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_distance_weight", "get_distance_weight");

	ADD_GROUP("Spring", "");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::SPRING_STIFFNESS), "set_spring_stiffness", "get_spring_stiffness");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::SPRING_MAX_OFFSET), "set_spring_max_offset", "get_spring_max_offset");
	bind_parameter(ClothProfile::SPRING_NOISE);
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::SPRING_NORMAL_RATIO), "set_spring_normal_ratio", "get_spring_normal_ratio");
	bind_parameter(ClothProfile::SPRING_CONTACT_LIMIT);

	ADD_GROUP("Simulation", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "use_project_clock"), "set_use_project_clock", "get_use_project_clock");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "frequency", PROPERTY_HINT_RANGE, "30,150,1"), "set_frequency", "get_frequency");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "max_steps", PROPERTY_HINT_RANGE, "1,5,1"), "set_max_steps", "get_max_steps");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "time_scale", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_time_scale", "get_time_scale");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "stabilization_time", PROPERTY_HINT_RANGE, "0,10,0.001"), "set_stabilization_time", "get_stabilization_time");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "prediction"), "set_prediction", "get_prediction");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "blend_weight", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_blend_weight", "get_blend_weight");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "keep_on_disable"), "set_keep_on_disable", "get_keep_on_disable");

	ADD_GROUP("Forces", "");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::GRAVITY), "set_gravity", "get_gravity");
	ADD_PROPERTY(PropertyInfo(Variant::VECTOR3, "gravity_direction"), "set_gravity_direction", "get_gravity_direction");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::GRAVITY_FALLOFF), "set_gravity_falloff", "get_gravity_falloff");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::DAMPING), "set_damping", "get_damping");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::PARTICLE_SPEED_LIMIT), "set_particle_speed_limit", "get_particle_speed_limit");

	ADD_GROUP("Inertia", "");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::WORLD_INERTIA), "set_world_inertia", "get_world_inertia");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::LOCAL_INERTIA), "set_local_inertia", "get_local_inertia");
	bind_parameter(ClothProfile::DEPTH_INERTIA);
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "anchor_path", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "Node3D"), "set_anchor_path", "get_anchor_path");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "anchor_inertia", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_anchor_inertia", "get_anchor_inertia");
	bind_parameter(ClothProfile::MOVEMENT_SMOOTHING);
	bind_parameter(ClothProfile::WORLD_LINEAR_SPEED_LIMIT);
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::WORLD_ANGULAR_SPEED_LIMIT), "set_world_angular_speed_limit", "get_world_angular_speed_limit");
	bind_parameter(ClothProfile::LOCAL_LINEAR_SPEED_LIMIT);
	bind_parameter(ClothProfile::LOCAL_ANGULAR_SPEED_LIMIT);
	bind_parameter(ClothProfile::CENTRIFUGAL_ACCELERATION);

	ADD_GROUP("Teleport", "");
	bind_parameter(ClothProfile::TELEPORT_MODE);
	bind_parameter(ClothProfile::TELEPORT_DISTANCE);
	bind_parameter(ClothProfile::TELEPORT_ROTATION);

	ADD_GROUP("Constraints", "");
	bind_parameter(ClothProfile::ANIMATION_POSE_RATIO);
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::TETHER_COMPRESSION), "set_tether_compression", "get_tether_compression");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::DISTANCE_STIFFNESS), "set_distance_stiffness", "get_distance_stiffness");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::BENDING), "set_bending", "get_bending");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::ANGLE_RECOVERY_STIFFNESS), "set_angle_recovery_stiffness", "get_angle_recovery_stiffness");
	bind_parameter(ClothProfile::ANGLE_GRAVITY_FALLOFF);
	bind_parameter(ClothProfile::RESTORATION_ATTENUATION);
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::ANGLE_LIMIT), "set_angle_limit", "get_angle_limit");
	bind_parameter(ClothProfile::ANGLE_LIMIT_STIFFNESS);

	ADD_GROUP("Motion Limits", "");
	bind_parameter(ClothProfile::NORMAL_AXIS);
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::MAX_DISPLACEMENT), "set_max_displacement", "get_max_displacement");
	bind_parameter(ClothProfile::MOTION_STIFFNESS);
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::BACKSTOP_RADIUS), "set_backstop_radius", "get_backstop_radius");
	bind_parameter(ClothProfile::BACKSTOP_DISTANCE);

	ADD_GROUP("Colliders", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "collision_enabled"), "set_collision_enabled", "get_collision_enabled");
	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "collider_paths", PROPERTY_HINT_ARRAY_TYPE, "NodePath"), "set_collider_paths", "get_collider_paths");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::PARTICLE_RADIUS), "set_particle_radius", "get_particle_radius");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::FRICTION), "set_friction", "get_friction");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "edge_collision"), "set_edge_collision", "get_edge_collision");

	ADD_GROUP("Wind", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "discover_wind"), "set_discover_wind", "get_discover_wind");
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "wind_path", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "ClothWindZone3D"), "set_wind_path", "get_wind_path");
	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "additional_wind_paths", PROPERTY_HINT_ARRAY_TYPE, "NodePath"), "set_additional_wind_paths", "get_additional_wind_paths");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::WIND_INFLUENCE), "set_wind_influence", "get_wind_influence");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::WIND_DEPTH_FALLOFF), "set_wind_depth_falloff", "get_wind_depth_falloff");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::WIND_FREQUENCY), "set_wind_frequency", "get_wind_frequency");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::WIND_TURBULENCE), "set_wind_turbulence", "get_wind_turbulence");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::WIND_BLEND), "set_wind_blend", "get_wind_blend");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::WIND_SYNCHRONIZATION), "set_wind_synchronization", "get_wind_synchronization");
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::MOTION_WIND_STRENGTH), "set_motion_wind_strength", "get_motion_wind_strength");

	ADD_GROUP("Visibility", "");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "camera_culling", PROPERTY_HINT_ENUM, "Off,Reset,Keep"), "set_camera_culling", "get_camera_culling");
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "visibility_notifier", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "VisibleOnScreenNotifier3D"), "set_visibility_notifier", "get_visibility_notifier");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "cull_distance", PROPERTY_HINT_RANGE, "0,10000,0.1"), "set_cull_distance", "get_cull_distance");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "fade_ratio", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_fade_ratio", "get_fade_ratio");
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "distance_reference", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "Node3D"), "set_distance_reference", "get_distance_reference");

	ADD_GROUP("Cloth Collision", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "self_collision"), "set_self_collision", "get_self_collision");
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "collision_partner"), "set_collision_partner", "get_collision_partner");
}

bool ClothRigModifier3D::_property_can_revert(const StringName &p_name) const {
	return profile.is_valid() && ClothProfile::find_parameter(p_name) >= 0;
}

bool ClothRigModifier3D::_property_get_revert(const StringName &p_name, Variant &r_property) const {
	if (!_property_can_revert(p_name)) {
		return false;
	}
	r_property = profile->get(p_name);
	return true;
}

void ClothRigModifier3D::_validate_property(PropertyInfo &p_property) const {
	if (profile.is_valid()) {
		const int field = ClothProfile::find_parameter(p_property.name);
		if (field >= 0) {
			p_property.usage &= ~PROPERTY_USAGE_STORAGE;
		}
	}
	// Keep hidden settings in PackedScene when the mode changes.
	const StringName &name = p_property.name;
	if (mode == MESH_DRIVER) {
		if (name != "mode" &&
				ClassDB::has_property(get_class_static(), name, true)) {
			p_property.usage &= ~PROPERTY_USAGE_EDITOR;
		}
		return;
	}
	const bool spring_only = name == "spring_max_offset" || name == "spring_stiffness" || name == "spring_noise" || name == "spring_contact_limit" || name == "spring_normal_ratio";
	const bool cloth_only = name == "surface_thickness" || name == "connection_mode" || name == "connection_groups" || name == "self_collision" || name == "collision_partner" ||
			name == "surface_twist" || name == "edge_collision" || name == "friction" || name == "gravity" || name == "gravity_falloff" ||
			name == "max_displacement" || name == "motion_stiffness" || name == "backstop_radius" || name == "backstop_distance" ||
			name == "tether_compression" || name == "distance_stiffness";
	if ((mode == BONE_CLOTH && spring_only) || (mode == BONE_SPRING && cloth_only)) {
		p_property.usage &= ~PROPERTY_USAGE_EDITOR;
	}
}
