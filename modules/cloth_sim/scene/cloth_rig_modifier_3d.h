/**************************************************************************/
/*  cloth_rig_modifier_3d.h                                               */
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

#pragma once

#include "cloth_environment.h"
#include "cloth_profile.h"

#include "scene/3d/skeleton_modifier_3d.h"

class ClothRigModifier3D : public SkeletonModifier3D {
	friend struct ClothDebugger;
	GDCLASS(ClothRigModifier3D, SkeletonModifier3D);

private:
	bool include_descendants = false;
	PackedStringArray fixed_bones;
	PackedStringArray collision_exclusions;
	PackedStringArray excluded_branches = PackedStringArray();
	bool surface_twist = false;
	bool self_collision = false;
	NodePath collision_partner = NodePath();
	Dictionary initial_pose = Dictionary();
	bool discover_wind = false;
	bool use_project_clock = false;
	bool keep_on_disable = false;

public:
	PackedVector3Array get_contact_lines() const;
	bool get_keep_on_disable() const { return keep_on_disable; }
	void set_keep_on_disable(bool v) {
		if (keep_on_disable != v) {
			keep_on_disable = v;
		}
	}

	bool get_use_project_clock() const { return use_project_clock; }
	void set_use_project_clock(bool v) {
		if (use_project_clock != v) {
			use_project_clock = v;
			reset_pending = true;
		}
	}

	bool get_discover_wind() const { return discover_wind; }
	void set_discover_wind(bool v) {
		if (discover_wind != v) {
			discover_wind = v;
		}
	}

	Dictionary get_initial_pose() const { return initial_pose; }
	void set_initial_pose(const Dictionary &v) {
		if (initial_pose != v) {
			initial_pose = v;
			invalidate();
		}
	}

	NodePath get_collision_partner() const { return collision_partner; }
	void set_collision_partner(const NodePath &v) {
		if (collision_partner != v) {
			collision_partner = v;
		}
	}

	bool get_self_collision() const { return self_collision; }
	void set_self_collision(bool v) {
		if (self_collision != v) {
			self_collision = v;
		}
	}

	bool get_surface_twist() const { return surface_twist; }
	void set_surface_twist(bool v) {
		if (surface_twist != v) {
			surface_twist = v;
		}
	}

	PackedStringArray get_fixed_bones() const { return fixed_bones; }
	void set_fixed_bones(const PackedStringArray &v) {
		if (fixed_bones != v) {
			fixed_bones = v;
			invalidate();
		}
	}

	PackedStringArray get_collision_exclusions() const { return collision_exclusions; }
	void set_collision_exclusions(const PackedStringArray &v) {
		if (collision_exclusions != v) {
			collision_exclusions = v;
			invalidate();
		}
	}

	PackedStringArray get_excluded_branches() const { return excluded_branches; }
	void set_excluded_branches(const PackedStringArray &v) {
		if (excluded_branches != v) {
			excluded_branches = v;
			invalidate();
		}
	}

	bool get_include_descendants() const { return include_descendants; }
	void set_include_descendants(bool v) {
		if (include_descendants != v) {
			include_descendants = v;
			invalidate();
		}
	}

	enum Mode { BONE_CLOTH,
		BONE_SPRING,
		MESH_DRIVER };
	enum ForceMode { VELOCITY_ADD,
		VELOCITY_CHANGE,
		VELOCITY_ADD_WITHOUT_DEPTH = 10,
		VELOCITY_CHANGE_WITHOUT_DEPTH };

private:
	float surface_thickness = 0.02f;
	int connection_mode = 0;
	PackedInt32Array connection_groups;
	TypedArray<NodePath> additional_wind_paths;
	NodePath wind_path;
	int camera_culling = 0;
	float cull_distance = 0;
	float fade_ratio = 0.2f;
	NodePath distance_reference, visibility_notifier;
	ClothEnvironment environment;
	std::shared_ptr<const cloth_sim::ClothBuildData> build_data;
	std::shared_ptr<const cloth_sim::ClothBuildData> prepared_network;
	PackedVector3Array prepared_rest;
	std::vector<int> prepared_parents;
	double modification_delta = 0;
	Mode mode = BONE_CLOTH;
	StringName bone_name;
	StringName tip_bone_name;
	PackedStringArray additional_chains;
	std::vector<int> parents;
	LocalVector<int> parent_bones;
	std::vector<std::vector<int>> children_on_path;
	LocalVector<Transform3D> last_carriers;
	std::vector<cloth_sim::RigidDelta> resume_deltas;
	float root_rotation_weight = 0.5f;
	float joint_rotation_blend = 0.5f;
	Ref<ClothProfile> profile;
	ClothProfile::Overrides overrides;
	TypedArray<NodePath> collider_paths;
	NodePath anchor_path;
	float anchor_inertia = 0;
	ObjectID last_anchor_id;
	Transform3D last_anchor;
	Vector3 gravity_direction = Vector3(0, -1, 0);
	bool resume_pending = false;
	bool frozen = false;
	bool pause_mesh_updates = false;
	bool reset_pending = true;
	uint64_t version = 0;
	ObjectID rig_id;
	Vector3 origin;
	cloth_sim::FixedFrame fixed_frame;
	bool reflected = false;
	real_t initial_scale = 1;
	cloth_sim::Chain chain;
	cloth_sim::Input input;
	LocalVector<int> bones;
	LocalVector<Transform3D> poses;
	LocalVector<Transform3D> cached_local;
	LocalVector<Quaternion> swings;
	Vector3 pending_force;
	ForceMode force_mode = VELOCITY_ADD;

	std::vector<uint8_t> collect_flags(Skeleton3D *p_rig, const LocalVector<int> &p_bones) const;
	std::shared_ptr<const cloth_sim::ClothBuildData> make_network(const std::vector<cloth_sim::Vec> &p_rest, const std::vector<int> &p_parents, const std::vector<uint8_t> &p_flags) const;
	bool collect_paths(Skeleton3D *p_rig, LocalVector<int> &r_bones, std::vector<int> &r_parents) const;
	bool bind_chain(Skeleton3D *p_rig);
	void write_chain(Skeleton3D *p_rig, const Transform3D &p_world);
	void invalidate();
	void refresh_profile();
	void set_instance_values(const Dictionary &p_values);
	Dictionary get_instance_values() const;
	Dictionary profile_overrides() const { return ClothProfile::save_overrides(this, overrides); }
	void sample_contacts(Skeleton3D *p_rig);
	void follow_anchor(Skeleton3D *p_rig);
	void transport(const Transform3D &p_delta, bool p_teleport);

protected:
	static void _bind_methods();
	void _process_modification(double p_delta) override;
	void _set_active(bool p_active) override;
	void _notification(int p_what);
	void _validate_property(PropertyInfo &p_property) const;
	bool _property_can_revert(const StringName &p_name) const;
	bool _property_get_revert(const StringName &p_name, Variant &r_property) const;

public:
	void set_additional_wind_paths(const TypedArray<NodePath> &p_value) { additional_wind_paths = p_value; }
	TypedArray<NodePath> get_additional_wind_paths() const { return additional_wind_paths; }

	void set_connection_mode(int p_value) {
		if (connection_mode != CLAMP(p_value, 0, 3)) {
			connection_mode = CLAMP(p_value, 0, 3);
			invalidate();
		}
	}
	void set_surface_thickness(float p_value) {
		if (Math::is_finite(p_value)) {
			surface_thickness = CLAMP(p_value, 0.001f, 0.05f);
		}
	}
	float get_surface_thickness() const { return surface_thickness; }
	int get_connection_mode() const { return connection_mode; }
	void set_connection_groups(const PackedInt32Array &p_value) {
		if (connection_groups != p_value) {
			connection_groups = p_value;
			invalidate();
		}
	}
	PackedInt32Array get_connection_groups() const { return connection_groups; }
	void set_wind_path(const NodePath &p_value) { wind_path = p_value; }
	NodePath get_wind_path() const { return wind_path; }
	void set_bending(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::BENDING, p_value, profile, overrides, chain.settings); }
	float get_bending() const { return chain.settings.bending; }
	void set_wind_influence(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::WIND_INFLUENCE, p_value, profile, overrides, chain.settings); }
	float get_wind_influence() const { return chain.settings.wind_influence; }
	void set_wind_depth_falloff(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::WIND_DEPTH_FALLOFF, p_value, profile, overrides, chain.settings); }
	float get_wind_depth_falloff() const { return chain.settings.wind_depth_falloff; }
	void set_wind_frequency(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::WIND_FREQUENCY, p_value, profile, overrides, chain.settings); }
	float get_wind_frequency() const { return chain.settings.wind_frequency; }
	void set_wind_turbulence(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::WIND_TURBULENCE, p_value, profile, overrides, chain.settings); }
	float get_wind_turbulence() const { return chain.settings.wind_turbulence; }
	void set_wind_blend(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::WIND_BLEND, p_value, profile, overrides, chain.settings); }
	float get_wind_blend() const { return chain.settings.wind_blend; }
	void set_wind_synchronization(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::WIND_SYNCHRONIZATION, p_value, profile, overrides, chain.settings); }
	float get_wind_synchronization() const { return chain.settings.wind_synchronization; }
	void set_motion_wind_strength(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::MOTION_WIND_STRENGTH, p_value, profile, overrides, chain.settings); }
	float get_motion_wind_strength() const { return chain.settings.motion_wind_strength; }
	void set_collision_enabled(bool p_value) {
		chain.settings.collision_enabled = p_value;
		overrides[ClothProfile::COLLISION_ENABLED] = profile.is_null() || profile->get_collision_enabled() != p_value;
	}
	bool get_collision_enabled() const { return chain.settings.collision_enabled; }
	void set_edge_collision(bool p_value) {
		chain.settings.edge_collision = p_value;
		overrides[ClothProfile::EDGE_COLLISION] = profile.is_null() || profile->get_edge_collision() != p_value;
	}
	bool get_edge_collision() const { return chain.settings.edge_collision; }
	void set_camera_culling(int p_value) { camera_culling = CLAMP(p_value, 0, 2); }
	int get_camera_culling() const { return camera_culling; }
	void set_cull_distance(float p_value) {
		if (!Math::is_finite(p_value)) {
			return;
		}
		cull_distance = CLAMP(p_value, 0.0f, 10000.0f);
	}
	float get_cull_distance() const { return cull_distance; }
	void set_fade_ratio(float p_value) {
		if (!Math::is_finite(p_value)) {
			return;
		}
		fade_ratio = CLAMP(p_value, 0.0f, 1.0f);
	}
	float get_fade_ratio() const { return fade_ratio; }
	void set_visibility_notifier(const NodePath &p_value) { visibility_notifier = p_value; }
	NodePath get_visibility_notifier() const { return visibility_notifier; }
	void set_distance_reference(const NodePath &p_value) { distance_reference = p_value; }
	NodePath get_distance_reference() const { return distance_reference; }
	int get_visibility_state() const { return environment.state; }
	PackedVector3Array get_connection_lines() const;

	PackedStringArray get_configuration_warnings() const override;
	bool has_process() const override { return true; }
	double get_modification_delta() const { return modification_delta; }
	void set_mode(Mode p_mode);
	Mode get_mode() const { return mode; }
	Dictionary get_bone_preview() const;
	PackedStringArray get_simulation_bones();
	bool replace_bones(const Dictionary &mapping);
	bool capture_initial_pose();
	bool build();
	void set_bone_name(const StringName &p_name);
	StringName get_bone_name() const { return bone_name; }
	void set_tip_bone_name(const StringName &p_name);
	StringName get_tip_bone_name() const { return tip_bone_name; }
	void set_additional_chains(const PackedStringArray &p_pairs);
	PackedStringArray get_additional_chains() const { return additional_chains; }
	void set_frequency(int p_frequency);
	int get_frequency() const { return chain.settings.frequency; }
	void set_scalar(int p_index, float p_value) { ClothProfile::set_instance_parameter(p_index, p_value, profile, overrides, chain.settings); }
	void set_option(int p_index, int p_value) { set_scalar(p_index, p_value); }
	int get_option(int p_index) const { return int(get_scalar(p_index)); }
	float get_scalar(int p_index) const { return ClothProfile::read_parameter(p_index, chain.settings); }

	void set_max_steps(int p_max) { chain.settings.max_steps = CLAMP(p_max, 1, 5); }
	int get_max_steps() const { return chain.settings.max_steps; }
	void set_prediction(bool p_enabled) { chain.settings.prediction = p_enabled; }
	bool get_prediction() const { return chain.settings.prediction; }

	void set_time_scale(float p_value) {
		if (Math::is_finite(p_value)) {
			chain.settings.time_scale = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_time_scale() const { return chain.settings.time_scale; }
	void set_blend_weight(float p_value) {
		if (Math::is_finite(p_value)) {
			chain.settings.blend_weight = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_blend_weight() const { return chain.settings.blend_weight; }
	void set_distance_weight(float p_value) {
		if (Math::is_finite(p_value)) {
			chain.settings.distance_weight = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_distance_weight() const { return chain.settings.distance_weight; }
	void set_stabilization_time(float p_value) {
		if (Math::is_finite(p_value)) {
			chain.settings.stabilization_time = CLAMP(p_value, 0.0f, 10.0f);
		}
	}
	float get_stabilization_time() const { return chain.settings.stabilization_time; }
	void set_gravity(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::GRAVITY, p_value, profile, overrides, chain.settings); }
	float get_gravity() const { return chain.settings.gravity; }
	void set_gravity_falloff(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::GRAVITY_FALLOFF, p_value, profile, overrides, chain.settings); }
	float get_gravity_falloff() const { return chain.settings.gravity_falloff; }
	void set_damping(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::DAMPING, p_value, profile, overrides, chain.settings); }
	float get_damping() const { return chain.settings.damping; }
	void set_world_inertia(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::WORLD_INERTIA, p_value, profile, overrides, chain.settings); }
	float get_world_inertia() const { return chain.settings.world_inertia; }
	void set_local_inertia(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::LOCAL_INERTIA, p_value, profile, overrides, chain.settings); }
	float get_local_inertia() const { return chain.settings.local_inertia; }
	void set_particle_speed_limit(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::PARTICLE_SPEED_LIMIT, p_value, profile, overrides, chain.settings); }
	float get_particle_speed_limit() const { return chain.settings.particle_speed_limit; }
	void set_tether_compression(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::TETHER_COMPRESSION, p_value, profile, overrides, chain.settings); }
	float get_tether_compression() const { return chain.settings.tether_compression; }
	void set_distance_stiffness(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::DISTANCE_STIFFNESS, p_value, profile, overrides, chain.settings); }
	float get_distance_stiffness() const { return chain.settings.distance_stiffness; }
	void set_angle_recovery_stiffness(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::ANGLE_RECOVERY_STIFFNESS, p_value, profile, overrides, chain.settings); }
	float get_angle_recovery_stiffness() const { return chain.settings.angle_recovery_stiffness; }
	void set_angle_limit(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::ANGLE_LIMIT, p_value, profile, overrides, chain.settings); }
	float get_angle_limit() const { return chain.settings.angle_limit; }
	void set_max_displacement(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::MAX_DISPLACEMENT, p_value, profile, overrides, chain.settings); }
	float get_max_displacement() const { return chain.settings.max_displacement; }
	void set_backstop_radius(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::BACKSTOP_RADIUS, p_value, profile, overrides, chain.settings); }
	float get_backstop_radius() const { return chain.settings.backstop_radius; }
	void set_spring_stiffness(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::SPRING_STIFFNESS, p_value, profile, overrides, chain.settings); }
	float get_spring_stiffness() const { return chain.settings.spring_stiffness; }
	void set_spring_max_offset(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::SPRING_MAX_OFFSET, p_value, profile, overrides, chain.settings); }
	float get_spring_max_offset() const { return chain.settings.spring_max_offset; }
	void set_particle_radius(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::PARTICLE_RADIUS, p_value, profile, overrides, chain.settings); }
	float get_particle_radius() const { return chain.settings.particle_radius; }
	void set_root_rotation_weight(float p_value) {
		if (Math::is_finite(p_value)) {
			root_rotation_weight = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_root_rotation_weight() const { return root_rotation_weight; }
	void set_joint_rotation_blend(float p_value) {
		if (Math::is_finite(p_value)) {
			joint_rotation_blend = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_joint_rotation_blend() const { return joint_rotation_blend; }

	void set_friction(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::FRICTION, p_value, profile, overrides, chain.settings); }
	float get_friction() const { return chain.settings.friction; }
	void set_spring_normal_ratio(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::SPRING_NORMAL_RATIO, p_value, profile, overrides, chain.settings); }
	float get_spring_normal_ratio() const { return chain.settings.spring_normal_ratio; }
	void set_world_angular_speed_limit(float p_value) { ClothProfile::set_instance_parameter(ClothProfile::WORLD_ANGULAR_SPEED_LIMIT, p_value, profile, overrides, chain.settings); }
	float get_world_angular_speed_limit() const { return chain.settings.world_angular_speed_limit; }
	void set_profile(const Ref<ClothProfile> &p_profile);
	Ref<ClothProfile> get_profile() const { return profile; }
	void clear_profile_overrides();
	void set_collider_paths(const TypedArray<NodePath> &p_paths) { collider_paths = p_paths; }
	TypedArray<NodePath> get_collider_paths() const { return collider_paths; }
	int get_collider_count() const { return int(input.colliders.size()); }
	void set_anchor_inertia(float p_value) {
		if (Math::is_finite(p_value)) {
			anchor_inertia = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_anchor_inertia() const { return anchor_inertia; }
	void set_anchor_path(const NodePath &p_path) {
		anchor_path = p_path;
		last_anchor_id = ObjectID();
	}
	NodePath get_anchor_path() const { return anchor_path; }
	void set_gravity_direction(const Vector3 &p_direction);
	Vector3 get_gravity_direction() const { return gravity_direction; }
	void set_frozen(bool p_frozen);
	void set_pause_mesh_updates(bool p_skip) { pause_mesh_updates = p_skip; }
	void reset_to_pose();
	void teleport(const Transform3D &p_delta);
	void add_force(const Vector3 &p_direction, float p_velocity, ForceMode p_mode = VELOCITY_ADD);
	int get_last_steps() const { return chain.last_steps; }
	float get_max_speed() const { return chain.max_speed; }
	double get_discarded_time() const { return chain.discarded_time; }
	float get_effective_weight() const { return chain.effective_weight; }
};

VARIANT_ENUM_CAST(ClothRigModifier3D::Mode);
VARIANT_ENUM_CAST(ClothRigModifier3D::ForceMode);
