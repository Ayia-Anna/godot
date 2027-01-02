/**************************************************************************/
/*  cloth_mesh_3d.h                                                       */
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
#include "../render/cloth_target.h"
#include "../solver/simulation_group.h"
#include "cloth_bake_data.h"
#include "cloth_environment.h"
#include "cloth_profile.h"

#include "core/config/engine.h"
#include "core/object/worker_thread_pool.h"

class MeshInstance3D;
class Skeleton3D;

class ClothMesh3D : public Node3D {
	friend struct ClothDebugger;
	GDCLASS(ClothMesh3D, Node3D);
	friend struct ClothScheduler;

public:
	enum UpdateClock { CLOCK_PROCESS,
		CLOCK_PHYSICS,
		CLOCK_UNSCALED,
		CLOCK_MANUAL,
		CLOCK_SKELETON,
		CLOCK_MANUAL_UNSCALED };

private:
	bool gpu_skinning = false;
	PackedStringArray additional_targets = PackedStringArray();
	int reduction_mode = 0;
	int normal_alignment = 0;
	NodePath normal_center = NodePath();
	bool discover_wind = false;
	bool use_project_clock = false;
	bool keep_on_disable = false;
	UpdateClock update_clock = CLOCK_PROCESS;
	bool is_manual_clock() const { return update_clock == CLOCK_MANUAL || update_clock == CLOCK_MANUAL_UNSCALED; }
	bool ignores_global_scale() const { return update_clock == CLOCK_UNSCALED || update_clock == CLOCK_MANUAL_UNSCALED; }
	PackedStringArray custom_skinning_bones = PackedStringArray();
	bool use_partial_upload = false;

public:
	bool get_use_partial_upload() const { return use_partial_upload; }
	void set_use_partial_upload(bool v) {
		if (use_partial_upload != v) {
			use_partial_upload = v;
			release();
		}
	}

	PackedVector3Array get_contact_lines() const;
	PackedStringArray get_custom_skinning_bones() const { return custom_skinning_bones; }
	void set_custom_skinning_bones(const PackedStringArray &v) {
		if (custom_skinning_bones != v) {
			custom_skinning_bones = v;
			release();
		}
	}

	UpdateClock get_update_clock() const { return update_clock; }
	void set_update_clock(UpdateClock p_clock);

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

	NodePath get_normal_center() const { return normal_center; }
	void set_normal_center(const NodePath &v) {
		if (normal_center != v) {
			normal_center = v;
		}
	}

	int get_normal_alignment() const { return normal_alignment; }
	void set_normal_alignment(int v) {
		if (normal_alignment != v) {
			normal_alignment = CLAMP(v, 0, 2);
		}
	}

	int get_reduction_mode() const { return reduction_mode; }
	void set_reduction_mode(int v) {
		if (reduction_mode != v) {
			reduction_mode = CLAMP(v, 0, 1);
			release();
		}
	}

	PackedStringArray get_additional_targets() const { return additional_targets; }
	void set_additional_targets(const PackedStringArray &v) {
		if (additional_targets != v) {
			additional_targets = v;
			release();
		}
	}

	bool get_gpu_skinning() const { return gpu_skinning; }
	void set_gpu_skinning(bool v) {
		if (gpu_skinning != v) {
			gpu_skinning = v;
			release();
		}
	}

	enum ForceMode { VELOCITY_ADD,
		VELOCITY_CHANGE,
		VELOCITY_ADD_WITHOUT_DEPTH = 10,
		VELOCITY_CHANGE_WITHOUT_DEPTH };
	enum SolveMode { SOLVE_SERIAL,
		SOLVE_PARALLEL,
		SOLVE_BATCH,
		SOLVE_AUTO };
	static void set_profiling_enabled(bool p_enabled);
	static Dictionary take_performance_stats();

private:
	bool preserve_authored_frames = true;
	bool frames_dirty = false;
	NodePath anchor_path;
	float anchor_inertia = 0;
	ObjectID last_anchor_id;
	Transform3D last_anchor;
	Vector3 pending_force;
	ForceMode force_mode = VELOCITY_ADD;
	void follow_anchor(bool p_resume);
	int solve_mode = SOLVE_AUTO;
	int last_mode = SOLVE_SERIAL;
	int auto_split_threshold = 4096;
	int sync_mode = 0;
	bool self_collision = false, frozen = false, measure_residual = false;
	NodePath collision_partner;
	float surface_thickness = 0.005f, cloth_mass = 0;
	int candidate_capacity = 65536;
	cloth_sim::CollisionStats collision_stats;
	uint64_t input_sequence = 0, solved_sequence = 0, total_steps = 0;
	int pending_count = 0, batch_width = 0;
	void bind_sync(bool remove = false);
	// Borrowed only until the synchronous display barrier. No scene objects.
	struct Display {
		const cloth_sim::Proxy &proxy;
		const std::vector<int> &sources;
		const float *weights;
		const cloth_sim::Input &input;
		const cloth_sim::Chain &chain;
		const std::vector<cloth_sim::Vec> &native_pose;
		cloth_sim::ProxyFrames &frames;
		std::vector<Vector3> &displacement;
		std::vector<Quaternion> &rotations;
		Transform3D world;
		Vector3 origin;
		bool reduced, preserve;
		void map(const DynamicSurfaceWriter &writer, bool rotation_only = false) const;
		void compose(Vector3 *positions, float *mask, std::vector<Quaternion> &deltas) const;
	};
	Display display_view();
	Error publish_target(MeshInstance3D *p_target, bool p_sample, uint64_t *r_commit_us = nullptr);
	NodePath target_path = NodePath("..");
	bool enabled = true;
	bool pause_mesh_updates = false;
	PackedInt32Array fixed_indices;
	PackedByteArray motion_mask;
	float weld_distance = 0.00001f;
	Ref<ClothProfile> profile;
	ClothProfile::Overrides overrides;
	void refresh_profile();
	void set_instance_values(const Dictionary &p_values);
	Dictionary get_instance_values() const;
	Dictionary profile_overrides() const { return ClothProfile::save_overrides(this, overrides); }
	void _validate_property(PropertyInfo &p_property) const;
	bool _property_can_revert(const StringName &p_name) const;
	bool _property_get_revert(const StringName &p_name, Variant &r_property) const;
	void set_scalar(int p_index, float p_value) { ClothProfile::set_instance_parameter(p_index, p_value, profile, overrides, chain.settings); }
	void set_option(int p_index, int p_value) { set_scalar(p_index, p_value); }
	int get_option(int p_index) const { return int(get_scalar(p_index)); }
	float get_scalar(int p_index) const { return ClothProfile::read_parameter(p_index, chain.settings); }

	TypedArray<NodePath> collider_paths;
	bool prediction = true;
	TypedArray<NodePath> additional_wind_paths;
	NodePath wind_path;
	int camera_culling = 0;
	float cull_distance = 0;
	float fade_ratio = 0.2f;
	NodePath distance_reference, visibility_notifier;

	static HashMap<ObjectID, std::shared_ptr<ClothTarget>> owners;
	std::shared_ptr<ClothTarget> group;
	// A reset must relinquish ownership even if the writer can be reused.
	struct ResetCache {
		std::shared_ptr<ClothTarget> target;
		std::shared_ptr<const cloth_sim::Proxy> proxy;
		ObjectID id;
		real_t scale = 0;
		Array rig;
	};
	ResetCache reset_cache;
	std::weak_ptr<ClothTarget> parked_group;
	static HashMap<ObjectID, std::weak_ptr<ClothTarget>> pending_targets;
	std::shared_ptr<ClothTarget> pending;
	ObjectID pending_id;
	Array pending_rig;
	real_t pending_scale = 1;
	bool dirty = false;
	void mark_dirty();
	void clear_pending();
	bool pending_matches(MeshInstance3D *p_target) const;
	Array rig_signature(const ClothTarget &p_target) const;
	struct Job {
		uint64_t ticket = 0;

		PackedByteArray key;
		ClothSource::Key variant;
		std::shared_ptr<const cloth_sim::Proxy> reused;
		bool from_bake = false;
		WorkerThreadPool::TaskID task = -1;
		std::vector<int> selected;
		cloth_sim::SurfaceInput input;
		cloth_sim::Proxy result;
	};
	std::unique_ptr<Job> ready;
	std::vector<std::unique_ptr<Job>> jobs;
	uint64_t generation = 0;
	int discarded = 0;
	bool loading = false;
	bool cache_hit = false;
	String diagnostic;
	Ref<ClothBakeData> bake_data;
	PackedFloat32Array weights;
	float reduction_distance = 0;
	std::vector<int> sources;
	std::shared_ptr<const cloth_sim::Proxy> proxy;
	bool shared_proxy_hit = false;
	cloth_sim::ProxyFrames frames;
	std::vector<Vector3> displacement;
	std::vector<Quaternion> frame_rotations;
	std::vector<Vector3> normal_sums;
	inline static HashMap<ObjectID, ObjectID> secondary_owners;
	Error prepare_targets(MeshInstance3D *target, ClothTarget &result, bool snapshot) const;
	Error capture(MeshInstance3D *p_target, const ClothTarget &p_group, cloth_sim::SurfaceInput &r_input, std::vector<int> &r_sources, PackedByteArray *r_key) const;
	Error snapshot(Job &r_job) const;
	ClothSource::Key build_variant(const ClothTarget &p_target, real_t p_scale) const;
	Error prepare_job(MeshInstance3D *p_target, ClothTarget &p_group, real_t p_scale, Job &r_job) const;
	void retire_jobs(bool p_wait);
	Error submit_group(MeshInstance3D *p_target, double p_delta, bool p_step, bool p_automatic = false);
	struct JointWeight {
		int slot = 0;
		float weight = 0;
		Vector3 point, normal;
	};
	std::vector<std::array<JointWeight, 4>> custom_weights;
	std::vector<cloth_sim::Vec> native_pose;
	uint64_t custom_version = 0;
	ObjectID custom_rig;
	void sample_custom_skin(Skeleton3D *rig, const Transform3D &world);
	void sample_pose(MeshInstance3D *p_target, const Transform3D &p_world, ClothEnvironment::Visibility p_prior);
	Error tick(double p_delta, bool p_automatic);

	ObjectID target_id, driver_id;
	NodePath driver_path;
	bool saving = false;
	bool restore_preview = false;
	void bind_driver();
	void disconnect_driver();
	void on_driver();
	Skeleton3D *resolve_rig(MeshInstance3D *p_target) const;

	cloth_sim::Chain chain;
	cloth_sim::Input input;
	ClothEnvironment environment;
	Vector3 origin;
	cloth_sim::FixedFrame fixed_frame;
	Transform3D previous;
	bool reset_pending = true;
	bool replaced = false;

	real_t current_scale = 1, bind_scale = 1;
	Error attach(MeshInstance3D *p_target, const Transform3D &p_world);
	void release();
	void change_enabled();
	static void detach_replaced(ClothTarget &p_group);
	void sample_contacts(Skeleton3D *p_rig);

protected:
	static void _bind_methods();
	void _notification(int p_what);

public:
	~ClothMesh3D() override;
	PackedStringArray get_configuration_warnings() const override;
	PackedFloat32Array get_weights() const { return weights; }
	void set_weights(const PackedFloat32Array &p_weights) {
		if (weights != p_weights) {
			release();
			weights = p_weights;
		}
	}
	void set_reduction_distance(float p_value) {
		if (Math::is_finite(p_value) && reduction_distance != MAX(p_value, 0.0f)) {
			release();
			reduction_distance = MAX(p_value, 0.0f);
		}
	}
	float get_reduction_distance() const { return reduction_distance; }
	Ref<ClothBakeData> get_bake_data() const { return bake_data; }
	void set_bake_data(const Ref<ClothBakeData> &p_data) {
		if (bake_data != p_data) {
			release();
			bake_data = p_data;
		}
	}
	Error bake();
	PackedInt32Array get_weld_map(const PackedVector3Array &p_points, real_t p_scale) const;
	Dictionary get_proxy_preview() const;
	PackedByteArray get_motion_mask() const { return motion_mask; }
	void set_motion_mask(const PackedByteArray &p_mask) {
		if (motion_mask != p_mask) {
			release();
			motion_mask = p_mask;
		}
	}
	Error request_build();
	bool is_group_leader() const;
	void set_auto_split_threshold(int p_count) { auto_split_threshold = CLAMP(p_count, 257, 1048576); }
	int get_auto_split_threshold() const { return auto_split_threshold; }
	void set_solve_mode(int value);
	int get_solve_mode() const { return solve_mode; }
	void set_sync_mode(int value);
	int get_sync_mode() const { return sync_mode; }
	void set_collision_partner(const NodePath &path);
	NodePath get_collision_partner() const { return collision_partner; }
	void set_frozen(bool value);
	bool get_frozen() const { return frozen; }
	void set_self_collision(bool value) { self_collision = value; }
	bool get_self_collision() const { return self_collision; }
	void set_surface_thickness(float value) {
		if (Math::is_finite(value)) {
			surface_thickness = CLAMP(value, 0.001f, 0.05f);
		}
	}
	float get_surface_thickness() const { return surface_thickness; }
	void set_cloth_mass(float value) {
		if (Math::is_finite(value)) {
			cloth_mass = CLAMP(value, 0.f, 1.f);
		}
	}
	float get_cloth_mass() const { return cloth_mass; }
	void set_measure_residual(bool value) { measure_residual = value; }
	bool get_measure_residual() const { return measure_residual; }
	void set_candidate_capacity(int value) { candidate_capacity = CLAMP(value, 1, 1048576); }
	int get_candidate_capacity() const { return candidate_capacity; }
	Dictionary get_simulation_stats() const;
	PackedVector3Array get_particle_velocities() const;
	static void flush_pending_mesh_cloths();
	static void shutdown_scheduler();

	bool is_building() {
		if (!jobs.empty()) {
			retire_jobs(false);
		}
		return loading;
	}
	int get_discarded_builds() const { return discarded; }
	bool is_cache_hit() const { return cache_hit; }
	String get_diagnostic() const { return diagnostic; }
	int64_t get_submission_count() const { return group ? group->submissions : 0; }
	void set_driver_path(const NodePath &p_path);
	NodePath get_driver_path() const { return driver_path; }
	void set_additional_wind_paths(const TypedArray<NodePath> &p_value) { additional_wind_paths = p_value; }
	TypedArray<NodePath> get_additional_wind_paths() const { return additional_wind_paths; }

	void set_target_path(const NodePath &p_value) {
		if (target_path != p_value) {
			target_path = p_value;
			release();
		}
	}
	NodePath get_target_path() const { return target_path; }
	void set_enabled(bool p_value) {
		if (enabled != p_value) {
			enabled = p_value;
			change_enabled();
		}
	}
	bool get_enabled() const { return enabled; }
	void set_blend_weight(float p_value) {
		if (Math::is_finite(p_value)) {
			chain.settings.blend_weight = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_blend_weight() const { return chain.settings.blend_weight; }
	void set_pause_mesh_updates(bool p_value) { pause_mesh_updates = p_value; }
	bool get_pause_mesh_updates() const { return pause_mesh_updates; }
	void set_fixed_indices(const PackedInt32Array &p_value) {
		if (fixed_indices != p_value) {
			fixed_indices = p_value;
			release();
		}
	}
	PackedInt32Array get_fixed_indices() const { return fixed_indices; }
	void set_weld_distance(float p_value) {
		if (!Math::is_finite(p_value)) {
			return;
		}
		p_value = MAX(p_value, 0.0f);
		if (weld_distance != p_value) {
			weld_distance = p_value;
			release();
		}
	}
	float get_weld_distance() const { return weld_distance; }
	void set_profile(const Ref<ClothProfile> &p_value);
	void clear_profile_overrides();
	void set_gravity_direction(const Vector3 &p_direction);
	Vector3 get_gravity_direction() const;
	void set_preserve_authored_frames(bool p_value);
	bool get_preserve_authored_frames() const { return preserve_authored_frames; }
	void set_anchor_inertia(float p_value) {
		if (Math::is_finite(p_value)) {
			anchor_inertia = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_anchor_inertia() const { return anchor_inertia; }
	void set_anchor_path(const NodePath &p_value) {
		anchor_path = p_value;
		last_anchor_id = ObjectID();
	}
	NodePath get_anchor_path() const { return anchor_path; }
	void add_force(const Vector3 &p_direction, float p_velocity, ForceMode p_mode = VELOCITY_ADD);
	void teleport(const Transform3D &p_delta);
	void set_frequency(int p_hz) {
		int hz = CLAMP(p_hz, 30, 150);
		if (chain.settings.frequency != hz) {
			chain.settings.frequency = hz;
			reset_pending = true;
		}
	}
	int get_frequency() const { return chain.settings.frequency; }
	void set_max_steps(int p_max) { chain.settings.max_steps = CLAMP(p_max, 1, 5); }
	int get_max_steps() const { return chain.settings.max_steps; }
	void set_time_scale(float p_value) {
		if (Math::is_finite(p_value)) {
			chain.settings.time_scale = CLAMP(p_value, 0.0f, 1.0f);
		}
	}
	float get_time_scale() const { return chain.settings.time_scale; }
	void set_stabilization_time(float p_value) {
		if (Math::is_finite(p_value)) {
			chain.settings.stabilization_time = CLAMP(p_value, 0.0f, 10.0f);
		}
	}
	float get_stabilization_time() const { return chain.settings.stabilization_time; }
	float get_max_speed() const { return chain.max_speed; }
	double get_discarded_time() const { return chain.discarded_time; }
	Ref<ClothProfile> get_profile() const { return profile; }
	void set_collider_paths(const TypedArray<NodePath> &p_value) {
		collider_paths = p_value;
		update_configuration_warnings();
	}
	TypedArray<NodePath> get_collider_paths() const { return collider_paths; }
	void set_prediction(bool p_value) { prediction = p_value; }
	bool get_prediction() const { return prediction; }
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

	Error advance(double p_delta);
	void reset_to_pose();
	PackedVector3Array get_positions() const { return group ? group->writer.positions : PackedVector3Array(); }
	int get_visibility_state() const { return environment.state; }
	float get_effective_weight() const { return chain.effective_weight; }
	int get_last_steps() const { return chain.last_steps; }
	int get_particle_count() const { return proxy ? int(proxy->order.size()) : 0; }
	int get_edge_count() const { return proxy ? int(proxy->topology->edges.size()) : 0; }
};

VARIANT_ENUM_CAST(ClothMesh3D::SolveMode);
VARIANT_ENUM_CAST(ClothMesh3D::ForceMode);

VARIANT_ENUM_CAST(ClothMesh3D::UpdateClock);
