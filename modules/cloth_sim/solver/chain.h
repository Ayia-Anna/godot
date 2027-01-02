/**************************************************************************/
/*  chain.h                                                               */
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

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <memory>
#include <vector>

// Deliberately independent of Godot. Coordinates are metres relative to the rig's
// floating origin, with world-aligned axes. Only the scene bridge touches nodes.
namespace cloth_sim {

struct Vec {
	float x = 0, y = 0, z = 0;
	Vec operator+(Vec b) const { return { x + b.x, y + b.y, z + b.z }; }
	Vec operator-(Vec b) const { return { x - b.x, y - b.y, z - b.z }; }
	Vec operator*(float s) const { return { x * s, y * s, z * s }; }
	float dot(Vec b) const { return x * b.x + y * b.y + z * b.z; }
	float length() const { return std::sqrt(dot(*this)); }
	Vec cross(Vec b) const { return { y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x }; }
	Vec unit(Vec fallback) const;
	Vec limited(float limit) const;
};

struct Rotation {
	Vec v;
	float w = 1;
	Rotation inverse() const { return { v * -1, w }; }
	Rotation unit() const;
	Rotation operator*(Rotation b) const;
	Vec apply(Vec p) const;
	Rotation fraction(float t) const;
	static Rotation between(Vec a, Vec b, Vec axis_hint = {});
};

struct ContactShape {
	enum Kind { SPHERE,
		CAPSULE,
		PLANE };
	Kind kind = SPHERE;
	Vec a, b; // Capsule endpoints, or plane origin and unit normal.
	float radius = 0;
	float end_radius = 0;
	uint64_t id = 0;
	Rotation orientation{};
	Vec correction(Vec point, float margin) const;
	Vec displacement_from(const ContactShape &old, Vec point) const;
};

// A null curve has a constant multiplier of one.
struct DepthCurve {
	std::array<float, 16> samples;
	DepthCurve() { samples.fill(1); }
	float operator()(float depth) const;
};

struct Settings {
	float bending = 1;
	float constraint_power() const {
		const float ratio = 90.0f / frequency;
		return ratio > 1 ? std::sqrt(ratio) : ratio;
	}
	float bending_power() const { return std::min(1.0f, bending * constraint_power()); }
	float wind_influence = 1;
	float wind_depth_falloff = 0;
	float wind_frequency = 1;
	float wind_turbulence = 1;
	float wind_blend = 0.7f;
	float wind_synchronization = 0.7f;
	float motion_wind_strength = 0;
	bool collision_enabled = true;
	bool edge_collision = false;
	DepthCurve damping_curve, distance_stiffness_curve, angle_recovery_curve, angle_limit_curve, particle_radius_curve, max_displacement_curve, backstop_curve, spring_contact_limit_curve, surface_thickness_curve;
	bool variable_thickness = false;
	Vec gravity_direction{ 0, -1, 0 };
	float friction = 0;
	float spring_normal_ratio = 1;
	float world_angular_speed_limit = -1; // degrees/second, negative disables the limit
	bool spring = false;
	bool prediction = true;
	int frequency = 90;
	int max_steps = 3;
	float gravity = 5;
	float gravity_falloff = 0;
	float damping = 0.05f;
	float world_inertia = 1;
	float local_inertia = 1;
	float stabilization_time = 0.1f;
	float blend_weight = 1;
	float distance_weight = 1;
	float distance_stiffness = 1;
	float tether_compression = 0.4f;
	float angle_recovery_stiffness = 0.2f;
	float angle_limit = 180;
	float animation_pose_ratio = 0, depth_inertia = 0;
	float movement_smoothing = 0;
	float world_linear_speed_limit = -1;
	float local_linear_speed_limit = -1;
	float local_angular_speed_limit = -1;
	float centrifugal_acceleration = 0;
	float teleport_mode = 0;
	float teleport_distance = 0.5;
	float teleport_rotation = 90;
	float spring_noise = 0;
	float normal_axis = 1;
	float spring_contact_limit = 0;
	float motion_stiffness = 1, backstop_distance = 0;
	float angle_limit_stiffness = 1, angle_gravity_falloff = 0, restoration_attenuation = 0.8f;
	float max_displacement = 0; // Zero disables the motion sphere.
	float backstop_radius = 0;
	float spring_stiffness = 0.04f;
	float spring_max_offset = 0.1f;
	float particle_radius = 0.02f;
	float particle_speed_limit = 10;
	float time_scale = 1;
};

struct Wind {
	uint64_t id = 0;
	Vec force;
	float turbulence = 0;
	int seed = 0;
};
using WindZones = std::array<Wind, 4>;
struct Input {
	bool reflected_surface = false;
	WindZones wind{};
	std::vector<Vec> pose;
	std::vector<Vec> normals;
	std::vector<uint8_t> motion_mask;
	enum BoneFlag { PIN = 1,
		NO_CONTACT = 2 };
	std::vector<uint8_t> bone_flags;
	bool is_pin(size_t i) const { return i < bone_flags.size() && (bone_flags[i] & PIN); }
	std::vector<ContactShape> colliders;
	Vec origin;
	Rotation world_rotation, fixed_rotation;
	// Per-particle animated frames, relative to the skeleton.
	std::vector<Rotation> rotations;
	float gravity_alignment = 1;
};

// Fixed roots need not share the same bind orientation. Calibrate each
// first, then average their transformed up/forward axes in skeleton space.
struct FixedFrame {
	std::vector<int> roots;
	std::vector<Rotation> inverse_bind;
	Vec local_gravity;
	void sample(Input &input, const std::vector<int> &parents, Vec gravity, bool reset);
};

struct ClothBuildData {
	struct Link {
		enum Kind { BASELINE,
			HORIZONTAL,
			DIAGONAL };
		int other;
		float length;
		Kind kind;
		float stiffness(float scaled) const {
			// Scale the non-parent connections before saturation.
			return std::clamp(scaled * (kind == BASELINE ? 1.0f : 0.5f), 0.0f, 1.0f);
		}
	};
	using Edge = std::array<int, 2>;
	using Triangle = std::array<int, 3>;
	std::vector<int> parent, root;
	std::vector<float> depth, root_distance;
	std::vector<size_t> neighbor_offsets;
	std::vector<Link> neighbor_links;
	std::vector<std::vector<int>> baselines;
	std::vector<Triangle> triangles;
	struct Hinge {
		int a, b, c, d;
		float angle;
	};
	std::vector<Hinge> hinges;
	std::vector<Edge> edges;
	std::vector<int> surface_island; // Connected by triangle edges, not by constraints.
	std::vector<Edge> surface_edges; // Excludes shear links added by distance constraints.
	struct Volume {
		int a, b, c, d;
		float rest;
	};
	std::vector<Volume> volumes;
	static float volume(Vec a, Vec b, Vec c, Vec d, Vec *gradient = nullptr);

	enum DepthMode { TEAM_DEPTH,
		ROOT_DEPTH };
	enum Connection { LINE,
		AUTOMATIC,
		LOOP,
		OPEN };
	static std::shared_ptr<const ClothBuildData> network(const std::vector<Vec> &rest, const std::vector<int> &parents, Connection mode, const std::vector<int> &groups = {}, const std::vector<uint8_t> &flags = {});
	static std::vector<int> weld_vertices(const std::vector<Vec> &vertices, float weld_distance, int &particle_count);
	static std::shared_ptr<const ClothBuildData> surface(const std::vector<Vec> &vertices, const std::vector<Triangle> &faces, const std::vector<int> &pins, std::vector<int> &order, float weld_distance, std::vector<int> *source_to_particle = nullptr, DepthMode depth_mode = TEAM_DEPTH);
	static bool hinge_angle(Vec a, Vec b, Vec c, Vec d, float &angle, Vec *gradient = nullptr);

	// Parents precede children. Reject invalid or duplicate edges at build time.
	static std::shared_ptr<const ClothBuildData> build(const std::vector<Vec> &rest, const std::vector<int> &parents,
			const std::vector<Edge> &cross_edges = {}, const std::vector<Triangle> &faces = {}, const std::vector<Edge> &diagonals = {}, DepthMode depth_mode = TEAM_DEPTH, const std::vector<uint8_t> &flags = {});
	static std::shared_ptr<const ClothBuildData> line(const std::vector<Vec> &rest, const std::vector<uint8_t> &flags = {});
};

struct RigidDelta {
	Rotation rotation;
	Vec offset;
};

struct ClothState {
	struct WindClock {
		uint64_t id = 0;
		float time = 0;
	};
	std::array<WindClock, 5> wind_clocks{};
	std::vector<Vec> root_wind;

	struct Particle {
		Vec pos, velocity, measured, display, start, before, carried;
		bool pinned = false, no_contact = false;
		float depth = 0, angle_length = 0;
		Rotation bend, local_turn;
		Vec pivot, local_shift;
		Vec normal, surface_velocity, deepest_contact;
		float contact = 0, sticking = 0;
		int contact_count = 0;
	};
	std::vector<Particle> particles;
	std::vector<ContactShape> contact_from;
	std::vector<ContactShape> contact_before;
	std::vector<uint8_t> has_contact_history;
	struct SweepBox {
		Vec low, high;
		bool outside(Vec a, Vec b, float pad) const {
			return (a.x < low.x - pad && b.x < low.x - pad) || (a.x > high.x + pad && b.x > high.x + pad) ||
					(a.y < low.y - pad && b.y < low.y - pad) || (a.y > high.y + pad && b.y > high.y + pad) ||
					(a.z < low.z - pad && b.z < low.z - pad) || (a.z > high.z + pad && b.z > high.z + pad);
		}
	};
	std::vector<SweepBox> contact_boxes;
	std::vector<Vec> bind_offset, reference_pose;
	Vec sampled_origin, filtered_speed, smooth_span, smooth_remaining;
	Rotation sampled_rotation;
	Vec spin_axis, spin_center;
	float scale_ratio = 1;
	float spin_speed = 0, elapsed = 0, retained_time = 1;
	Input previous;
	Input base;
	Vec impulse;
	bool replace_velocity = false;
	bool ignore_depth = false;
	float stability = 1;
	double remainder = 0;
	double input_span = 0;
};

using Dispatch = void (*)(uint32_t, void (*)(void *, uint32_t), void *);
template <class Function>
void parallel_for(Dispatch dispatch, uint32_t count, Function fn) {
	if (dispatch && count > 1) {
		dispatch(count, [](void *context, uint32_t i) { (*static_cast<Function *>(context))(i); }, &fn);
	} else {
		for (uint32_t i = 0; i < count; ++i) {
			fn(i);
		}
	}
}

class Chain : private ClothState {
	friend struct SimulationGroup;
	double begin_frame(const Input &input, double delta);
	void solve_step(const Input &input, int index, Dispatch dispatch = nullptr);
	void finish_step(float h);
	void finish_frame(const Input &input, double dt);
	std::shared_ptr<const ClothBuildData> topology;
	void step(const Input &input, float alpha, float h, Dispatch dispatch);
	void prepare_wind(const Input &input, Vec velocity, float h);
	void distances();
	void correct(int i, Vec delta, float attenuation);
	static Vec moving_contact(const ContactShape &shape, const ContactShape &before, Vec point, float margin);
	void contacts(bool sweep);
	void edge_contacts();
	static float mass(float depth);
	void bend();
	struct EdgeAdjustment {
		Vec delta, normal, velocity;
		int count = 0;
	};
	std::vector<EdgeAdjustment> adjustments;
	std::vector<float> inverse_mass;
	std::vector<Vec> bend_delta;
	std::vector<int> bend_count;
	void angles(float power, float alignment);
	void match_contacts(const Input &input);

public:
	float get_scale_ratio() const { return scale_ratio; }
	const std::vector<ClothState::Particle> &get_particles() const { return particles; }
	const ClothBuildData &get_topology() const { return *topology; }
	Settings settings;
	std::vector<Vec> output;
	int last_steps = 0;
	double discarded_time = 0;
	float max_speed = 0;
	float effective_weight = 0;

	void reset(const Input &input, std::shared_ptr<const ClothBuildData> build = {});
	void resume(const Input &input, const std::vector<RigidDelta> &carriers);
	void rescale(float factor);
	void teleport(Rotation rotation, Vec offset, bool rotate_impulse = true);
	void add_force(Vec force, bool replace, bool uniform);
	void advance(const Input &input, double delta);
};
} // namespace cloth_sim
