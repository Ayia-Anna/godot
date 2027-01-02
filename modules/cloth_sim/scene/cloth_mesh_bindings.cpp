/**************************************************************************/
/*  cloth_mesh_bindings.cpp                                               */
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

#include "core/object/class_db.h"

void ClothMesh3D::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_use_partial_upload"), &ClothMesh3D::get_use_partial_upload);
	ClassDB::bind_method(D_METHOD("set_use_partial_upload", "value"), &ClothMesh3D::set_use_partial_upload);
	ClassDB::bind_method(D_METHOD("get_contact_lines"), &ClothMesh3D::get_contact_lines);
	ClassDB::bind_method(D_METHOD("get_custom_skinning_bones"), &ClothMesh3D::get_custom_skinning_bones);
	ClassDB::bind_method(D_METHOD("set_custom_skinning_bones", "value"), &ClothMesh3D::set_custom_skinning_bones);
	ClassDB::bind_method(D_METHOD("get_update_clock"), &ClothMesh3D::get_update_clock);
	ClassDB::bind_method(D_METHOD("set_update_clock", "value"), &ClothMesh3D::set_update_clock);
	ClassDB::bind_method(D_METHOD("get_keep_on_disable"), &ClothMesh3D::get_keep_on_disable);
	ClassDB::bind_method(D_METHOD("set_keep_on_disable", "value"), &ClothMesh3D::set_keep_on_disable);
	ClassDB::bind_method(D_METHOD("get_use_project_clock"), &ClothMesh3D::get_use_project_clock);
	ClassDB::bind_method(D_METHOD("set_use_project_clock", "value"), &ClothMesh3D::set_use_project_clock);
	ClassDB::bind_method(D_METHOD("get_discover_wind"), &ClothMesh3D::get_discover_wind);
	ClassDB::bind_method(D_METHOD("set_discover_wind", "value"), &ClothMesh3D::set_discover_wind);
	ADD_SIGNAL(MethodInfo("mesh_changed", PropertyInfo(Variant::BOOL, "attached")));
	ADD_SIGNAL(MethodInfo("build_completed", PropertyInfo(Variant::BOOL, "success")));
	ADD_SIGNAL(MethodInfo("post_simulation"));
	ADD_SIGNAL(MethodInfo("pre_simulation"));
	ClassDB::bind_method(D_METHOD("get_normal_center"), &ClothMesh3D::get_normal_center);
	ClassDB::bind_method(D_METHOD("set_normal_center", "value"), &ClothMesh3D::set_normal_center);
	ClassDB::bind_method(D_METHOD("get_normal_alignment"), &ClothMesh3D::get_normal_alignment);
	ClassDB::bind_method(D_METHOD("set_normal_alignment", "value"), &ClothMesh3D::set_normal_alignment);
	ClassDB::bind_method(D_METHOD("get_reduction_mode"), &ClothMesh3D::get_reduction_mode);
	ClassDB::bind_method(D_METHOD("set_reduction_mode", "value"), &ClothMesh3D::set_reduction_mode);
	ClassDB::bind_method(D_METHOD("get_additional_targets"), &ClothMesh3D::get_additional_targets);
	ClassDB::bind_method(D_METHOD("set_additional_targets", "value"), &ClothMesh3D::set_additional_targets);
	ClassDB::bind_method(D_METHOD("get_gpu_skinning"), &ClothMesh3D::get_gpu_skinning);
	ClassDB::bind_method(D_METHOD("set_gpu_skinning", "value"), &ClothMesh3D::set_gpu_skinning);
	ClassDB::bind_method(D_METHOD("get_weld_map", "points", "scale"), &ClothMesh3D::get_weld_map);
	ClassDB::bind_method(D_METHOD("get_proxy_preview"), &ClothMesh3D::get_proxy_preview);
	ClassDB::bind_method(D_METHOD("get_motion_mask"), &ClothMesh3D::get_motion_mask);
	ClassDB::bind_method(D_METHOD("set_motion_mask", "value"), &ClothMesh3D::set_motion_mask);
	BIND_ENUM_CONSTANT(VELOCITY_ADD);
	BIND_ENUM_CONSTANT(VELOCITY_CHANGE);
	BIND_ENUM_CONSTANT(VELOCITY_ADD_WITHOUT_DEPTH);
	BIND_ENUM_CONSTANT(VELOCITY_CHANGE_WITHOUT_DEPTH);
	ClassDB::bind_method(D_METHOD("add_force", "direction", "velocity", "force_mode"), &ClothMesh3D::add_force, DEFVAL(VELOCITY_ADD));
	ClassDB::bind_method(D_METHOD("teleport", "delta"), &ClothMesh3D::teleport);
	ClassDB::bind_method(D_METHOD("set_anchor_inertia", "value"), &ClothMesh3D::set_anchor_inertia);
	ClassDB::bind_method(D_METHOD("get_anchor_inertia"), &ClothMesh3D::get_anchor_inertia);
	ClassDB::bind_method(D_METHOD("set_anchor_path", "value"), &ClothMesh3D::set_anchor_path);
	ClassDB::bind_method(D_METHOD("get_anchor_path"), &ClothMesh3D::get_anchor_path);
	ClassDB::bind_method(D_METHOD("set_preserve_authored_frames", "enabled"), &ClothMesh3D::set_preserve_authored_frames);
	ClassDB::bind_method(D_METHOD("get_preserve_authored_frames"), &ClothMesh3D::get_preserve_authored_frames);
	BIND_ENUM_CONSTANT(CLOCK_PROCESS);
	BIND_ENUM_CONSTANT(CLOCK_PHYSICS);
	BIND_ENUM_CONSTANT(CLOCK_UNSCALED);
	BIND_ENUM_CONSTANT(CLOCK_MANUAL);
	BIND_ENUM_CONSTANT(CLOCK_SKELETON);
	BIND_ENUM_CONSTANT(CLOCK_MANUAL_UNSCALED);
	BIND_ENUM_CONSTANT(SOLVE_SERIAL);
	BIND_ENUM_CONSTANT(SOLVE_PARALLEL);
	BIND_ENUM_CONSTANT(SOLVE_BATCH);
	BIND_ENUM_CONSTANT(SOLVE_AUTO);
	ClassDB::bind_static_method("ClothMesh3D", D_METHOD("set_profiling_enabled", "enabled"), &ClothMesh3D::set_profiling_enabled);
	ClassDB::bind_static_method("ClothMesh3D", D_METHOD("take_performance_stats"), &ClothMesh3D::take_performance_stats);
	ClassDB::bind_method(D_METHOD("set_auto_split_threshold", "count"), &ClothMesh3D::set_auto_split_threshold);
	ClassDB::bind_method(D_METHOD("get_auto_split_threshold"), &ClothMesh3D::get_auto_split_threshold);
	ClassDB::bind_static_method("ClothMesh3D", D_METHOD("flush_pending_mesh_cloths"), &ClothMesh3D::flush_pending_mesh_cloths);
	ClassDB::bind_method(D_METHOD("get_simulation_stats"), &ClothMesh3D::get_simulation_stats);
	ClassDB::bind_method(D_METHOD("get_particle_velocities"), &ClothMesh3D::get_particle_velocities);
	ClassDB::bind_method(D_METHOD("set_solve_mode", "value"), &ClothMesh3D::set_solve_mode);
	ClassDB::bind_method(D_METHOD("get_solve_mode"), &ClothMesh3D::get_solve_mode);
	ClassDB::bind_method(D_METHOD("set_self_collision", "value"), &ClothMesh3D::set_self_collision);
	ClassDB::bind_method(D_METHOD("get_self_collision"), &ClothMesh3D::get_self_collision);
	ClassDB::bind_method(D_METHOD("set_measure_residual", "value"), &ClothMesh3D::set_measure_residual);
	ClassDB::bind_method(D_METHOD("get_measure_residual"), &ClothMesh3D::get_measure_residual);
	ClassDB::bind_method(D_METHOD("set_surface_thickness", "value"), &ClothMesh3D::set_surface_thickness);
	ClassDB::bind_method(D_METHOD("get_surface_thickness"), &ClothMesh3D::get_surface_thickness);
	ClassDB::bind_method(D_METHOD("set_cloth_mass", "value"), &ClothMesh3D::set_cloth_mass);
	ClassDB::bind_method(D_METHOD("get_cloth_mass"), &ClothMesh3D::get_cloth_mass);
	ClassDB::bind_method(D_METHOD("set_sync_mode", "value"), &ClothMesh3D::set_sync_mode);
	ClassDB::bind_method(D_METHOD("get_sync_mode"), &ClothMesh3D::get_sync_mode);
	ClassDB::bind_method(D_METHOD("set_collision_partner", "value"), &ClothMesh3D::set_collision_partner);
	ClassDB::bind_method(D_METHOD("get_collision_partner"), &ClothMesh3D::get_collision_partner);
	ClassDB::bind_method(D_METHOD("set_frozen", "value"), &ClothMesh3D::set_frozen);
	ClassDB::bind_method(D_METHOD("get_frozen"), &ClothMesh3D::get_frozen);
	ClassDB::bind_method(D_METHOD("set_candidate_capacity", "value"), &ClothMesh3D::set_candidate_capacity);
	ClassDB::bind_method(D_METHOD("get_candidate_capacity"), &ClothMesh3D::get_candidate_capacity);
	ClassDB::bind_method(D_METHOD("is_group_leader"), &ClothMesh3D::is_group_leader);
	ClassDB::bind_method(D_METHOD("set_blend_weight", "value"), &ClothMesh3D::set_blend_weight);
	ClassDB::bind_method(D_METHOD("get_blend_weight"), &ClothMesh3D::get_blend_weight);
	ClassDB::bind_method(D_METHOD("get_weights"), &ClothMesh3D::get_weights);
	ClassDB::bind_method(D_METHOD("set_weights", "value"), &ClothMesh3D::set_weights);
	ClassDB::bind_method(D_METHOD("get_reduction_distance"), &ClothMesh3D::get_reduction_distance);
	ClassDB::bind_method(D_METHOD("set_reduction_distance", "value"), &ClothMesh3D::set_reduction_distance);
	ClassDB::bind_method(D_METHOD("get_bake_data"), &ClothMesh3D::get_bake_data);
	ClassDB::bind_method(D_METHOD("set_bake_data", "value"), &ClothMesh3D::set_bake_data);
	ClassDB::bind_method(D_METHOD("request_build"), &ClothMesh3D::request_build);
	ClassDB::bind_method(D_METHOD("bake"), &ClothMesh3D::bake);
	ClassDB::bind_method(D_METHOD("is_building"), &ClothMesh3D::is_building);
	ClassDB::bind_method(D_METHOD("get_discarded_builds"), &ClothMesh3D::get_discarded_builds);
	ClassDB::bind_method(D_METHOD("is_cache_hit"), &ClothMesh3D::is_cache_hit);
	ClassDB::bind_method(D_METHOD("get_diagnostic"), &ClothMesh3D::get_diagnostic);
	ClassDB::bind_method(D_METHOD("get_submission_count"), &ClothMesh3D::get_submission_count);
	ClassDB::bind_method(D_METHOD("set_visibility_notifier", "path"), &ClothMesh3D::set_visibility_notifier);
	ClassDB::bind_method(D_METHOD("get_visibility_notifier"), &ClothMesh3D::get_visibility_notifier);
	ClassDB::bind_method(D_METHOD("set_wind_frequency", "value"), &ClothMesh3D::set_wind_frequency);
	ClassDB::bind_method(D_METHOD("get_wind_frequency"), &ClothMesh3D::get_wind_frequency);
	ClassDB::bind_method(D_METHOD("set_wind_turbulence", "value"), &ClothMesh3D::set_wind_turbulence);
	ClassDB::bind_method(D_METHOD("get_wind_turbulence"), &ClothMesh3D::get_wind_turbulence);
	ClassDB::bind_method(D_METHOD("set_wind_blend", "value"), &ClothMesh3D::set_wind_blend);
	ClassDB::bind_method(D_METHOD("get_wind_blend"), &ClothMesh3D::get_wind_blend);
	ClassDB::bind_method(D_METHOD("set_wind_synchronization", "value"), &ClothMesh3D::set_wind_synchronization);
	ClassDB::bind_method(D_METHOD("get_wind_synchronization"), &ClothMesh3D::get_wind_synchronization);
	ClassDB::bind_method(D_METHOD("set_motion_wind_strength", "value"), &ClothMesh3D::set_motion_wind_strength);
	ClassDB::bind_method(D_METHOD("get_motion_wind_strength"), &ClothMesh3D::get_motion_wind_strength);
	ClassDB::bind_method(D_METHOD("set_driver_path", "path"), &ClothMesh3D::set_driver_path);
	ClassDB::bind_method(D_METHOD("get_driver_path"), &ClothMesh3D::get_driver_path);
	ClassDB::bind_method(D_METHOD("set_additional_wind_paths", "value"), &ClothMesh3D::set_additional_wind_paths);
	ClassDB::bind_method(D_METHOD("get_additional_wind_paths"), &ClothMesh3D::get_additional_wind_paths);
	ClassDB::bind_method(D_METHOD("set_target_path", "value"), &ClothMesh3D::set_target_path);
	ClassDB::bind_method(D_METHOD("get_target_path"), &ClothMesh3D::get_target_path);
	ClassDB::bind_method(D_METHOD("set_enabled", "value"), &ClothMesh3D::set_enabled);
	ClassDB::bind_method(D_METHOD("get_enabled"), &ClothMesh3D::get_enabled);
	ClassDB::bind_method(D_METHOD("set_pause_mesh_updates", "value"), &ClothMesh3D::set_pause_mesh_updates);
	ClassDB::bind_method(D_METHOD("get_pause_mesh_updates"), &ClothMesh3D::get_pause_mesh_updates);
	ClassDB::bind_method(D_METHOD("set_fixed_indices", "value"), &ClothMesh3D::set_fixed_indices);
	ClassDB::bind_method(D_METHOD("get_fixed_indices"), &ClothMesh3D::get_fixed_indices);
	ClassDB::bind_method(D_METHOD("set_weld_distance", "value"), &ClothMesh3D::set_weld_distance);
	ClassDB::bind_method(D_METHOD("get_weld_distance"), &ClothMesh3D::get_weld_distance);
	ClassDB::bind_method(D_METHOD("set_profile", "value"), &ClothMesh3D::set_profile);
	ClassDB::bind_method(D_METHOD("get_profile"), &ClothMesh3D::get_profile);
	ClassDB::bind_method(D_METHOD("set_collider_paths", "value"), &ClothMesh3D::set_collider_paths);
	ClassDB::bind_method(D_METHOD("get_collider_paths"), &ClothMesh3D::get_collider_paths);
	ClassDB::bind_method(D_METHOD("set_prediction", "value"), &ClothMesh3D::set_prediction);
	ClassDB::bind_method(D_METHOD("get_prediction"), &ClothMesh3D::get_prediction);
	ClassDB::bind_method(D_METHOD("set_wind_path", "value"), &ClothMesh3D::set_wind_path);
	ClassDB::bind_method(D_METHOD("get_wind_path"), &ClothMesh3D::get_wind_path);
	ClassDB::bind_method(D_METHOD("set_wind_influence", "value"), &ClothMesh3D::set_wind_influence);
	ClassDB::bind_method(D_METHOD("get_wind_influence"), &ClothMesh3D::get_wind_influence);
	ClassDB::bind_method(D_METHOD("set_wind_depth_falloff", "value"), &ClothMesh3D::set_wind_depth_falloff);
	ClassDB::bind_method(D_METHOD("get_wind_depth_falloff"), &ClothMesh3D::get_wind_depth_falloff);
	ClassDB::bind_method(D_METHOD("set_bending", "value"), &ClothMesh3D::set_bending);
	ClassDB::bind_method(D_METHOD("get_bending"), &ClothMesh3D::get_bending);
	ClassDB::bind_method(D_METHOD("set_collision_enabled", "value"), &ClothMesh3D::set_collision_enabled);
	ClassDB::bind_method(D_METHOD("get_collision_enabled"), &ClothMesh3D::get_collision_enabled);
	ClassDB::bind_method(D_METHOD("set_edge_collision", "value"), &ClothMesh3D::set_edge_collision);
	ClassDB::bind_method(D_METHOD("get_edge_collision"), &ClothMesh3D::get_edge_collision);
	ClassDB::bind_method(D_METHOD("set_camera_culling", "value"), &ClothMesh3D::set_camera_culling);
	ClassDB::bind_method(D_METHOD("get_camera_culling"), &ClothMesh3D::get_camera_culling);
	ClassDB::bind_method(D_METHOD("set_cull_distance", "value"), &ClothMesh3D::set_cull_distance);
	ClassDB::bind_method(D_METHOD("get_cull_distance"), &ClothMesh3D::get_cull_distance);
	ClassDB::bind_method(D_METHOD("set_fade_ratio", "value"), &ClothMesh3D::set_fade_ratio);
	ClassDB::bind_method(D_METHOD("get_fade_ratio"), &ClothMesh3D::get_fade_ratio);
	ClassDB::bind_method(D_METHOD("set_distance_reference", "value"), &ClothMesh3D::set_distance_reference);
	ClassDB::bind_method(D_METHOD("get_distance_reference"), &ClothMesh3D::get_distance_reference);
	ClassDB::bind_method(D_METHOD("advance", "delta"), &ClothMesh3D::advance);
	ClassDB::bind_method(D_METHOD("reset_to_pose"), &ClothMesh3D::reset_to_pose);
	ClassDB::bind_method(D_METHOD("get_positions"), &ClothMesh3D::get_positions);
	ClassDB::bind_method(D_METHOD("get_visibility_state"), &ClothMesh3D::get_visibility_state);
	ClassDB::bind_method(D_METHOD("get_effective_weight"), &ClothMesh3D::get_effective_weight);
	ClassDB::bind_method(D_METHOD("get_last_steps"), &ClothMesh3D::get_last_steps);
	ClassDB::bind_method(D_METHOD("get_particle_count"), &ClothMesh3D::get_particle_count);
	ClassDB::bind_method(D_METHOD("get_edge_count"), &ClothMesh3D::get_edge_count);
	ClassDB::bind_method(D_METHOD("set_frequency", "value"), &ClothMesh3D::set_frequency);
	ClassDB::bind_method(D_METHOD("get_frequency"), &ClothMesh3D::get_frequency);
	ClassDB::bind_method(D_METHOD("clear_profile_overrides"), &ClothMesh3D::clear_profile_overrides);
	ClassDB::bind_method(D_METHOD("_set_instance_values", "values"), &ClothMesh3D::set_instance_values);
	ClassDB::bind_method(D_METHOD("_profile_overrides"), &ClothMesh3D::profile_overrides);
	ClassDB::bind_method(D_METHOD("_get_instance_values"), &ClothMesh3D::get_instance_values);
	ClassDB::bind_method(D_METHOD("set_gravity_direction", "direction"), &ClothMesh3D::set_gravity_direction);
	ClassDB::bind_method(D_METHOD("get_gravity_direction"), &ClothMesh3D::get_gravity_direction);
	ClassDB::bind_method(D_METHOD("_set_option", "index", "value"), &ClothMesh3D::set_option);
	ClassDB::bind_method(D_METHOD("_get_option", "index"), &ClothMesh3D::get_option);
	ClassDB::bind_method(D_METHOD("_set_scalar", "index", "value"), &ClothMesh3D::set_scalar);
	ClassDB::bind_method(D_METHOD("_get_scalar", "index"), &ClothMesh3D::get_scalar);
	ClassDB::bind_method(D_METHOD("set_max_steps", "value"), &ClothMesh3D::set_max_steps);
	ClassDB::bind_method(D_METHOD("get_max_steps"), &ClothMesh3D::get_max_steps);
	ClassDB::bind_method(D_METHOD("set_time_scale", "value"), &ClothMesh3D::set_time_scale);
	ClassDB::bind_method(D_METHOD("get_time_scale"), &ClothMesh3D::get_time_scale);
	ClassDB::bind_method(D_METHOD("set_stabilization_time", "value"), &ClothMesh3D::set_stabilization_time);
	ClassDB::bind_method(D_METHOD("get_stabilization_time"), &ClothMesh3D::get_stabilization_time);
	ClassDB::bind_method(D_METHOD("get_max_speed"), &ClothMesh3D::get_max_speed);
	ClassDB::bind_method(D_METHOD("get_discarded_time"), &ClothMesh3D::get_discarded_time);

	const auto bind_parameter = [](ClothProfile::Parameter p_parameter) {
		const PropertyInfo info = ClothProfile::scalar_property(p_parameter);
		if (info.hint == PROPERTY_HINT_ENUM) {
			ADD_PROPERTYI(info, "_set_option", "_get_option", p_parameter);
		} else {
			ADD_PROPERTYI(info, "_set_scalar", "_get_scalar", p_parameter);
		}
	};

	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "target_path", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "MeshInstance3D"), "set_target_path", "get_target_path");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "enabled"), "set_enabled", "get_enabled");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "profile", PROPERTY_HINT_RESOURCE_TYPE, "ClothProfile"), "set_profile", "get_profile");
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "_instance_values", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_STORAGE | PROPERTY_USAGE_INTERNAL), "_set_instance_values", "_get_instance_values");

	ADD_GROUP("Mesh", "");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_STRING_ARRAY, "additional_targets"), "set_additional_targets", "get_additional_targets");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_FLOAT32_ARRAY, "weights"), "set_weights", "get_weights");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_INT32_ARRAY, "fixed_indices"), "set_fixed_indices", "get_fixed_indices");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_BYTE_ARRAY, "motion_mask"), "set_motion_mask", "get_motion_mask");
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_STRING_ARRAY, "custom_skinning_bones"), "set_custom_skinning_bones", "get_custom_skinning_bones");

	ADD_GROUP("Proxy", "");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "weld_distance", PROPERTY_HINT_RANGE, "0,0.1,0.00001"), "set_weld_distance", "get_weld_distance");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "reduction_mode", PROPERTY_HINT_ENUM, "Lateral,Staged"), "set_reduction_mode", "get_reduction_mode");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "reduction_distance", PROPERTY_HINT_RANGE, "0,1,0.001,or_greater,suffix:m"), "set_reduction_distance", "get_reduction_distance");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "bake_data", PROPERTY_HINT_RESOURCE_TYPE, "ClothBakeData"), "set_bake_data", "get_bake_data");

	ADD_GROUP("Rendering", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "gpu_skinning"), "set_gpu_skinning", "get_gpu_skinning");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "use_partial_upload"), "set_use_partial_upload", "get_use_partial_upload");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "preserve_authored_frames"), "set_preserve_authored_frames", "get_preserve_authored_frames");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "normal_alignment", PROPERTY_HINT_ENUM, "Original,Bounds Center,Transform"), "set_normal_alignment", "get_normal_alignment");
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "normal_center"), "set_normal_center", "get_normal_center");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "pause_mesh_updates"), "set_pause_mesh_updates", "get_pause_mesh_updates");

	ADD_GROUP("Scheduling", "");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "update_clock", PROPERTY_HINT_ENUM, "Process,Physics,Unscaled,Manual,Skeleton,Manual Unscaled"), "set_update_clock", "get_update_clock");
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "driver_path", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "ClothRigModifier3D"), "set_driver_path", "get_driver_path");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "frozen"), "set_frozen", "get_frozen");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "solve_mode", PROPERTY_HINT_ENUM, "Auto:3,Serial:0,Parallel:1,Pre-draw Batch:2"), "set_solve_mode", "get_solve_mode");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "auto_split_threshold", PROPERTY_HINT_RANGE, "257,1048576,1"), "set_auto_split_threshold", "get_auto_split_threshold");

	ADD_GROUP("Simulation", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "use_project_clock"), "set_use_project_clock", "get_use_project_clock");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "frequency", PROPERTY_HINT_RANGE, "30,150,1"), "set_frequency", "get_frequency");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "max_steps", PROPERTY_HINT_RANGE, "1,5,1"), "set_max_steps", "get_max_steps");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "time_scale", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_time_scale", "get_time_scale");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "stabilization_time", PROPERTY_HINT_RANGE, "0,10,0.001"), "set_stabilization_time", "get_stabilization_time");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "prediction"), "set_prediction", "get_prediction");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "blend_weight", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_blend_weight", "get_blend_weight");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "keep_on_disable"), "set_keep_on_disable", "get_keep_on_disable");

	ADD_GROUP("Forces", "");
	bind_parameter(ClothProfile::GRAVITY);
	ADD_PROPERTY(PropertyInfo(Variant::VECTOR3, "gravity_direction"), "set_gravity_direction", "get_gravity_direction");
	bind_parameter(ClothProfile::GRAVITY_FALLOFF);
	bind_parameter(ClothProfile::DAMPING);
	bind_parameter(ClothProfile::PARTICLE_SPEED_LIMIT);

	ADD_GROUP("Inertia", "");
	bind_parameter(ClothProfile::WORLD_INERTIA);
	bind_parameter(ClothProfile::LOCAL_INERTIA);
	bind_parameter(ClothProfile::DEPTH_INERTIA);
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "anchor_path", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "Node3D"), "set_anchor_path", "get_anchor_path");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "anchor_inertia", PROPERTY_HINT_RANGE, "0,1,0.001"), "set_anchor_inertia", "get_anchor_inertia");
	bind_parameter(ClothProfile::MOVEMENT_SMOOTHING);
	bind_parameter(ClothProfile::WORLD_LINEAR_SPEED_LIMIT);
	bind_parameter(ClothProfile::WORLD_ANGULAR_SPEED_LIMIT);
	bind_parameter(ClothProfile::LOCAL_LINEAR_SPEED_LIMIT);
	bind_parameter(ClothProfile::LOCAL_ANGULAR_SPEED_LIMIT);
	bind_parameter(ClothProfile::CENTRIFUGAL_ACCELERATION);

	ADD_GROUP("Teleport", "");
	bind_parameter(ClothProfile::TELEPORT_MODE);
	bind_parameter(ClothProfile::TELEPORT_DISTANCE);
	bind_parameter(ClothProfile::TELEPORT_ROTATION);

	ADD_GROUP("Constraints", "");
	bind_parameter(ClothProfile::ANIMATION_POSE_RATIO);
	bind_parameter(ClothProfile::TETHER_COMPRESSION);
	bind_parameter(ClothProfile::DISTANCE_STIFFNESS);
	ADD_PROPERTY(ClothProfile::scalar_property(ClothProfile::BENDING), "set_bending", "get_bending");
	bind_parameter(ClothProfile::ANGLE_RECOVERY_STIFFNESS);
	bind_parameter(ClothProfile::ANGLE_GRAVITY_FALLOFF);
	bind_parameter(ClothProfile::RESTORATION_ATTENUATION);
	bind_parameter(ClothProfile::ANGLE_LIMIT);
	bind_parameter(ClothProfile::ANGLE_LIMIT_STIFFNESS);

	ADD_GROUP("Motion Limits", "");
	bind_parameter(ClothProfile::NORMAL_AXIS);
	bind_parameter(ClothProfile::MAX_DISPLACEMENT);
	bind_parameter(ClothProfile::MOTION_STIFFNESS);
	bind_parameter(ClothProfile::BACKSTOP_RADIUS);
	bind_parameter(ClothProfile::BACKSTOP_DISTANCE);

	ADD_GROUP("Colliders", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "collision_enabled"), "set_collision_enabled", "get_collision_enabled");
	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "collider_paths", PROPERTY_HINT_ARRAY_TYPE, "NodePath"), "set_collider_paths", "get_collider_paths");
	bind_parameter(ClothProfile::PARTICLE_RADIUS);
	bind_parameter(ClothProfile::FRICTION);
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
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "collision_partner", PROPERTY_HINT_NODE_PATH_VALID_TYPES, "ClothMesh3D"), "set_collision_partner", "get_collision_partner");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "sync_mode", PROPERTY_HINT_ENUM, "Off,One Way,Two Way"), "set_sync_mode", "get_sync_mode");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "surface_thickness", PROPERTY_HINT_RANGE, "0.001,0.05,0.001,suffix:m"), "set_surface_thickness", "get_surface_thickness");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "cloth_mass", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_cloth_mass", "get_cloth_mass");

	ADD_GROUP("Diagnostics", "");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "measure_residual"), "set_measure_residual", "get_measure_residual");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "candidate_capacity", PROPERTY_HINT_RANGE, "1,1048576,1"), "set_candidate_capacity", "get_candidate_capacity");
}

bool ClothMesh3D::_property_can_revert(const StringName &p_name) const {
	return profile.is_valid() && ClothProfile::find_parameter(p_name) >= 0;
}

bool ClothMesh3D::_property_get_revert(const StringName &p_name, Variant &r_property) const {
	if (!_property_can_revert(p_name)) {
		return false;
	}
	r_property = profile->get(p_name);
	return true;
}

void ClothMesh3D::_validate_property(PropertyInfo &p_property) const {
	if (p_property.name == "driver_path" && update_clock != CLOCK_SKELETON) {
		p_property.usage &= ~PROPERTY_USAGE_EDITOR;
	}
	if (profile.is_valid()) {
		const int field = ClothProfile::find_parameter(p_property.name);
		if (field >= 0) {
			p_property.usage &= ~PROPERTY_USAGE_STORAGE;
		}
	}
}
