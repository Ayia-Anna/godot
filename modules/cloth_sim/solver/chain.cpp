/**************************************************************************/
/*  chain.cpp                                                             */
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

#include "chain.h"

#include <algorithm>

namespace cloth_sim {

static float saturate(float x) {
	return std::clamp(x, 0.0f, 1.0f);
}

static Vec mix(Vec a, Vec b, float t) {
	return a + (b - a) * t;
}

Vec Vec::unit(Vec fallback) const {
	float len = length();
	return len > 1e-7f ? *this * (1 / len) : fallback;
}

Vec Vec::limited(float limit) const {
	float len = length();
	return len > limit && len > 0 ? *this * (limit / len) : *this;
}

Vec ContactShape::displacement_from(const ContactShape &old, Vec point) const {
	if (kind == CAPSULE) {
		// Track the same axial location on both substep segments, including
		// either cap. Project onto the previous segment.
		const Vec axis = old.b - old.a;
		const float length_sq = axis.dot(axis);
		const float t = length_sq > 1e-12f ? saturate((point - old.a).dot(axis) / length_sq) : (end_radius > radius ? 1.0f : 0.0f);
		return mix(a - old.a, b - old.b, t);
	}
	if (kind == PLANE) {
		const Vec relative = point - a;
		return a - old.a + relative - Rotation::between(b, old.b).apply(relative);
	}
	return a - old.a;
}

Vec ContactShape::correction(Vec point, float margin) const {
	if (kind == PLANE) {
		return b * std::max(0.0f, margin - (point - a).dot(b));
	}
	Vec v = point - a;
	float r = radius;
	Vec fallback{ 1, 0, 0 };
	if (kind == CAPSULE) {
		const Vec axis = b - a;
		const float length = axis.length();
		const float dr = end_radius - radius;
		if (length <= std::abs(dr) + 1e-7f) {
			if (dr > 0) {
				v = point - b;
				r = end_radius;
			}
		} else {
			// Closest sphere on the envelope of the linearly varying radii.
			const Vec dir = axis * (1 / length);
			const float axial = v.dot(dir);
			const float radial = (v - dir * axial).length();
			const float t = saturate((axial + radial * dr / std::sqrt(length * length - dr * dr)) / length);
			v = v - axis * t;
			r += t * dr;
			const Vec side = std::abs(dir.x) < 0.9f ? Vec{ 1, 0, 0 } : Vec{ 0, 1, 0 };
			fallback = (side - dir * dir.dot(side)).unit(side);
		}
	}
	return v.unit(fallback) * std::max(0.0f, r + margin - v.length());
}

void Chain::reset(const Input &input, std::shared_ptr<const ClothBuildData> build) {
	spin_speed = elapsed = 0;
	scale_ratio = 1;
	retained_time = 1;
	wind_clocks = {};
	topology = build && build->parent.size() == input.pose.size() ? build : ClothBuildData::line(input.pose, input.bone_flags);
	previous = base = input;
	sampled_origin = input.origin;
	sampled_rotation = input.world_rotation;
	filtered_speed = smooth_span = smooth_remaining = {};
	output = reference_pose = input.pose;
	bind_offset.resize(output.size());
	if (topology) {
		const bool frames = input.rotations.size() == output.size();
		for (size_t i = 0; i < output.size(); ++i) {
			const int root = topology->root[i];
			const Rotation initial = frames ? input.world_rotation * input.rotations[root] : input.world_rotation;
			bind_offset[i] = initial.inverse().apply(input.pose[i] - input.pose[root]);
		}
	}
	particles.assign(output.size(), Particle{});
	for (size_t i = 0; i < output.size(); ++i) {
		Particle &p = particles[i];
		p.display = p.pos = output[i];
		const uint8_t flags = input.bone_flags.size() == input.pose.size() ? input.bone_flags[i] : 0;
		p.pinned = flags & Input::PIN;
		p.no_contact = flags & Input::NO_CONTACT;
		p.depth = topology ? topology->depth[i] : 0;
	}
	impulse = {};
	replace_velocity = false;
	remainder = input_span = discarded_time = 0;
	last_steps = 0;
	max_speed = 0;
	stability = settings.stabilization_time > 0 ? 0.0f : 1.0f;
	effective_weight = stability * settings.blend_weight * settings.distance_weight;
}

void Chain::resume(const Input &input, const std::vector<RigidDelta> &carriers) {
	if (!topology || carriers.size() != particles.size() || input.pose.size() != particles.size()) {
		reset(input);
		return;
	}
	previous = base = input;
	sampled_origin = input.origin;
	sampled_rotation = input.world_rotation;
	filtered_speed = smooth_span = smooth_remaining = {};
	remainder = input_span = 0;
	impulse = {};
	replace_velocity = false;
	for (size_t i = 0; i < particles.size(); ++i) {
		Particle &p = particles[i];
		const RigidDelta &delta = carriers[topology->root[i]];
		p.pos = delta.rotation.apply(p.pos) + delta.offset;
		p.display = delta.rotation.apply(p.display) + delta.offset;
		p.velocity = delta.rotation.apply(p.velocity);
		p.bend = delta.rotation * p.bend * delta.rotation.inverse();
		p.sticking = p.contact = 0;
		p.measured = {};
	}
}

void Chain::rescale(float factor) {
	if (!topology || !std::isfinite(factor) || factor <= 0 || factor == 1) {
		return;
	}
	scale_ratio *= factor;
	const Vec pivot = previous.origin;
	auto resize = [&](Vec v) { return pivot + (v - pivot) * factor; };
	base.origin = resize(base.origin);
	sampled_origin = resize(sampled_origin);
	filtered_speed = filtered_speed * factor;
	smooth_span = smooth_span * factor;
	smooth_remaining = smooth_remaining * factor;
	for (auto &p : particles) {
		p.pos = resize(p.pos);
		p.display = resize(p.display);
		p.velocity = p.velocity * factor;
		p.measured = p.measured * factor;
	}
	for (auto &v : bind_offset) {
		v = v * factor;
	}
	for (auto &v : previous.pose) {
		v = resize(v);
	}
	for (auto &v : base.pose) {
		v = resize(v);
	}
	for (auto &v : output) {
		v = resize(v);
	}
}

void Chain::teleport(Rotation rotation, Vec offset, bool rotate_impulse) {
	auto rotate = [&](Vec v) { return rotation.apply(v); };
	sampled_origin = rotate(sampled_origin) + offset;
	sampled_rotation = rotation * sampled_rotation;
	filtered_speed = rotate(filtered_speed);
	smooth_span = rotate(smooth_span);
	smooth_remaining = rotate(smooth_remaining);
	for (Particle &p : particles) {
		p.pos = rotate(p.pos) + offset;
		p.display = rotate(p.display) + offset;
		p.measured = rotate(p.measured);
		p.velocity = rotate(p.velocity);
		p.bend = rotation * p.bend * rotation.inverse();
		p.normal = rotate(p.normal);
		p.surface_velocity = rotate(p.surface_velocity);
	}
	for (Vec &v : output) {
		v = rotate(v) + offset;
	}
	for (Input *frame : { &previous, &base }) {
		frame->origin = rotate(frame->origin) + offset;
		frame->world_rotation = rotation * frame->world_rotation;
		for (Vec &v : frame->pose) {
			v = rotate(v) + offset;
		}
		for (Vec &v : frame->normals) {
			v = rotate(v);
		}
		// Shift only history into the new simulation frame. Fresh samples
		// stay in world space, so stationary scenery retains relative motion.
		for (ContactShape &c : frame->colliders) {
			c.orientation = rotation * c.orientation;
			c.a = rotate(c.a) + offset;
			c.b = rotate(c.b) + (c.kind == ContactShape::PLANE ? Vec{} : offset);
		}
	}
	if (rotate_impulse) {
		impulse = rotate(impulse);
	}
}

void Chain::add_force(Vec force, bool replace, bool uniform) {
	impulse = force;
	replace_velocity = replace;
	ignore_depth = uniform;
}

void Chain::correct(int i, Vec delta, float attenuation) {
	particles[i].pos = particles[i].pos + delta;
	particles[i].start = particles[i].start + delta * attenuation;
}

float Chain::mass(float depth) {
	return 1 + 5 * (1 - depth) * (1 - depth);
}

void Chain::distances() {
	const float scale = settings.constraint_power();
	// Contact weights are constant through each distance pass and the
	// following angle/bending projections. Resample after contacts change.
	inverse_mass.resize(particles.size());
	// A separate worker barrier for one division per particle costs
	// more than this contiguous pass on typical garments.
	for (size_t i = 0; i < particles.size(); ++i) {
		const auto &p = particles[i];
		inverse_mass[i] = (p.pinned || topology->parent[i] < 0) ? (settings.spring ? 0.1f : 0.02f) : 1.0f / (mass(p.depth) + 3 * p.contact);
	}
	for (int i = 0; i < int(particles.size()); ++i) {
		if (particles[i].pinned || (topology->parent[i] < 0 && !settings.spring)) {
			continue;
		}
		const float scaled = (settings.spring ? 0.5f : settings.distance_stiffness * settings.distance_stiffness_curve(particles[i].depth)) * scale;
		Vec delta;
		int edges = 0;
		for (size_t slot = topology->neighbor_offsets[i]; slot < topology->neighbor_offsets[i + 1]; ++slot) {
			const auto &link = topology->neighbor_links[slot];
			const int j = link.other;
			const Vec edge = particles[j].pos - particles[i].pos;
			const float length = edge.length();
			float rest = link.length * scale_ratio;
			if (settings.animation_pose_ratio > 0) {
				// Interpolate the lengths directly. Taking the length
				// after blending coordinates shortens a rotating link at 0.5.
				rest += ((base.pose[j] - base.pose[i]).length() - rest) * settings.animation_pose_ratio;
			}
			if (rest < 1e-8f) {
				// Coincident bind points use a midpoint correction.
				delta = delta + edge * 0.5f;
				edges++;
			} else if (length > 1e-7f) {
				delta = delta + edge * (link.stiffness(scaled) * (length - rest) / length * inverse_mass[i] / (inverse_mass[i] + inverse_mass[j]));
				edges++;
			}
		}
		if (edges) {
			correct(i, delta * (1.0f / edges), 0.3f);
		}
	}
}

void Chain::match_contacts(const Input &input) {
	contact_from.clear();
	has_contact_history.clear();
	contact_before.resize(input.colliders.size());
	contact_boxes.resize(input.colliders.size());
	for (const ContactShape &shape : input.colliders) {
		const auto &old = previous.colliders;
		auto found = std::find_if(old.begin(), old.end(), [&](const ContactShape &candidate) {
			return candidate.id == shape.id && candidate.kind == shape.kind;
		});
		has_contact_history.push_back(found != old.end());
		contact_from.push_back(found == old.end() ? shape : *found);
	}
	base.colliders = contact_from;
}

// Project on the plane carried by a moving sphere (or the sphere at
// the corresponding capsule station). Require a swept overlap first:
// an infinite plane alone would push points outside the collider path.
Vec Chain::moving_contact(const ContactShape &shape, const ContactShape &before, Vec point, float margin) {
	if (shape.kind == ContactShape::PLANE) {
		return {};
	}
	const Vec motion = shape.displacement_from(before, point);
	const float len2 = motion.dot(motion);
	const Rotation turn = shape.kind == ContactShape::CAPSULE ? shape.orientation * before.orientation.inverse() : Rotation{};
	const bool rotating = turn.v.dot(turn.v) > 1e-12f;
	if (!rotating && len2 < 1e-14f) {
		return {};
	}
	Vec center = before.a;
	float radius = shape.radius + margin;
	if (shape.kind == ContactShape::CAPSULE) {
		const Vec axis = before.b - before.a;
		const float t = axis.dot(axis) > 1e-12f ? saturate((point - before.a).dot(axis) / axis.dot(axis)) : float(shape.end_radius > shape.radius);
		center = center + axis * t;
		radius += (shape.end_radius - shape.radius) * t;
	}
	const Vec from = point - center;
	const Vec nearest = len2 > 1e-14f ? from - motion * saturate(from.dot(motion) / len2) : from;
	if (nearest.dot(nearest) > radius * radius) {
		if (!rotating) {
			return {};
		}
		// A stationary axial station can still be swept by a rotating shaft.
		// Check the interval swept by the entire segment before applying the
		// moving plane. Limit angular subdivisions to avoid unbounded work.
		const float angle = 2 * std::acos(std::clamp(std::abs(turn.w), 0.f, 1.f));
		const int steps = std::clamp(int(std::ceil(angle / 0.174533f)), 1, 18);
		const Vec old_mid = (before.a + before.b) * 0.5f;
		const Vec new_mid = (shape.a + shape.b) * 0.5f;
		const float reach = std::max((before.b - before.a).length(), (shape.b - shape.a).length()) * 0.5f;
		const float bound = reach + margin + std::max(shape.radius, shape.end_radius);
		if ((point - old_mid).length() > bound + (new_mid - old_mid).length()) {
			return {};
		}
		bool swept = false;
		for (int k = 1; k <= steps; ++k) {
			const float f = float(k) / steps;
			const Vec axis = turn.fraction(f).apply(before.b - before.a);
			const Vec rel = point - mix(old_mid, new_mid, f) + axis * 0.5f;
			const float t = axis.dot(axis) > 1e-12f ? saturate(rel.dot(axis) / axis.dot(axis)) : 0;
			const float allowed = margin + shape.radius + (shape.end_radius - shape.radius) * t;
			if ((rel - axis * t).length() <= allowed) {
				swept = true;
				break;
			}
		}
		if (!swept) {
			return {};
		}
	}
	// Rotate the previous local normal with the capsule.
	const Vec normal = turn.apply(from.unit(motion.unit({})));
	return normal * std::max(0.f, radius - (from - motion).dot(normal));
}

void Chain::contacts(bool sweep) {
	if (base.colliders.empty()) {
		return;
	}
	for (int i = 0; i < int(particles.size()); ++i) {
		if (particles[i].no_contact || particles[i].pinned || (topology->parent[i] < 0 && !settings.spring)) {
			continue;
		}
		Particle &p = particles[i];
		const float margin = settings.particle_radius * scale_ratio * settings.particle_radius_curve(p.depth);
		Vec correction, normals, friction_normal, velocity;
		int hits = 0, nearby = 0;
		for (size_t k = 0; k < base.colliders.size(); ++k) {
			const auto &shape = base.colliders[k];
			if (shape.kind != ContactShape::PLANE && contact_boxes[k].outside(p.pos, p.pos, 2 * margin)) {
				continue;
			}
			const auto &before = contact_before[k];
			Vec delta = sweep ? moving_contact(shape, before, p.pos, margin) : Vec{};
			if (delta.dot(delta) == 0) {
				delta = shape.correction(p.pos, margin);
			}
			// An almost tangent projection may be shorter than Vec::unit's
			// epsilon. Use the expanded shell for a stable normal in that case.
			const bool inside = delta.dot(delta) > 1e-14f;
			if (inside) {
				if (delta.dot(delta) > p.deepest_contact.dot(p.deepest_contact)) {
					p.deepest_contact = delta;
				}
				Vec push = delta;
				if (settings.spring && settings.spring_contact_limit > 0 && shape.kind == ContactShape::SPHERE) {
					const Vec offset = (p.pos + delta - base.pose[i]).limited(std::max(.0001f, settings.spring_contact_limit * settings.spring_contact_limit_curve(p.depth)) * scale_ratio);
					push = (base.pose[i] + offset - p.pos) * (1 - .85f * saturate(offset.length() / std::max(margin, 1e-6f)));
				}
				correction = correction + push;
				normals = normals + delta.unit({});
				++hits;
			}
			// Reduce the spring friction shell without changing physical separation.
			const float shell = settings.spring && shape.kind == ContactShape::SPHERE ? margin / 3.f : margin;
			const Vec near_delta = inside ? delta : shape.correction(p.pos, margin + shell);
			if (near_delta.dot(near_delta) > 0) {
				p.contact = std::max(p.contact, inside ? 1.f : saturate(near_delta.length() / std::max(1e-8f, shell)));
				friction_normal = friction_normal + near_delta.unit({});
				velocity = velocity + shape.displacement_from(before, p.pos) * float(settings.frequency);
				++nearby;
			}
		}
		if (hits) {
			const float inv = 1.0f / hits;
			correct(i, correction * (inv * saturate(normals.length() * inv)), settings.spring ? 1.f : 0.f);
		}
		if (nearby && friction_normal.dot(friction_normal) > 1e-10f) {
			p.normal = p.normal + friction_normal;
			p.surface_velocity = p.surface_velocity + velocity;
			p.contact_count += nearby;
		}
	}
}

static Vec turn(Vec edge, Vec goal, float stiffness, float limit) {
	float len = edge.length();
	if (len < 1e-7f || goal.length() < 1e-7f) {
		return edge;
	}
	Vec a = edge * (1 / len);
	Vec b = goal.unit(a);
	float cosine = std::clamp(a.dot(b), -1.0f, 1.0f);
	float angle = std::acos(cosine);
	float move = std::max(0.f, angle - limit) * stiffness;
	Vec side = std::abs(a.x) < 0.9f ? Vec{ 1, 0, 0 } : Vec{ 0, 1, 0 };
	Vec axis = (b - a * cosine).unit((side - a * side.dot(a)).unit(side));
	return (a * std::cos(move) + axis * std::sin(move)) * len;
}

void Chain::angles(float power, float alignment) {
	const float stiffness = settings.angle_recovery_stiffness * 0.2f * std::pow(power, 1.8f);
	const float falloff = 1 - settings.angle_gravity_falloff * (1 - saturate(alignment));
	// Sample before any parent can move. Skip the snapshot when the limit
	// is disabled across the whole depth curve.
	const auto &limits = settings.angle_limit_curve.samples;
	const float min_multiplier = *std::min_element(limits.begin(), limits.end());
	if (settings.angle_limit * min_multiplier < 180) {
		for (size_t i = 0; i < particles.size(); ++i) {
			const int parent = topology->parent[i];
			if (parent >= 0) {
				particles[i].angle_length = (particles[i].pos - particles[parent].pos).length();
			}
		}
	}
	for (int pass = 0; pass < 3; ++pass) {
		float pivot = 0.1f + pass * 0.2f;
		for (const auto &line : topology->baselines) {
			for (size_t j = 1; j < line.size(); ++j) {
				int i = line[j], parent = line[j - 1];
				Particle &p = particles[i];
				if (p.pinned) {
					p.bend = {};
					continue;
				}
				const bool movable = topology->parent[parent] >= 0 && !particles[parent].pinned;
				auto project = [&](Vec delta, float ratio, float attenuation) {
					correct(i, delta * ((1 - ratio) / (1 + 3 * p.contact)), attenuation);
					if (movable) {
						correct(parent, delta * (-ratio / (1 + 3 * particles[parent].contact)), attenuation);
					}
				};
				const Vec goal = reference_pose[i] - reference_pose[parent];
				const Vec reference = particles[parent].bend.apply(goal);
				Vec edge = p.pos - particles[parent].pos;
				const float limit = settings.angle_limit * settings.angle_limit_curve(p.depth);
				if (limit < 180) {
					const Vec v = (edge + edge.unit({}) * p.angle_length) * .5f;
					const Vec rotated = turn(v, reference, settings.angle_limit_stiffness, limit * 0.01745329252f);
					project(rotated - v, 0.4f, 0.9f);
					correct(i, (v - edge) * (1 / (1 + 3 * p.contact)), .9f);
					edge = p.pos - particles[parent].pos;
				}
				// Propagate deviation from the animated frame before restoration.
				p.bend = Rotation::between(reference, edge, p.bend.v) * particles[parent].bend;
				const float recovery = saturate(stiffness * settings.angle_recovery_curve(p.depth)) * falloff;
				if (recovery > 0) {
					project(turn(edge, goal, recovery, 0) - edge, pivot, settings.restoration_attenuation);
				}
			}
		}
	}
}

void Chain::step(const Input &input, float alpha, float h, Dispatch dispatch) {
	const Settings &s = settings;
	const int count = int(particles.size());
	const float power = 90 * h;
	const Vec origin = mix(previous.origin, input.origin, alpha);
	const Vec shift = origin - base.origin;
	elapsed += h;
	const float compensation = stability * retained_time * s.time_scale;
	Vec inertial = shift;
	if (s.movement_smoothing >= 1e-6f) {
		const Vec remaining = smooth_span * (1 - alpha);
		inertial = smooth_remaining - remaining;
		smooth_remaining = remaining;
	}
	inertial = inertial * s.world_inertia;
	if (s.world_linear_speed_limit >= 0) {
		inertial = inertial.limited(s.world_linear_speed_limit * scale_ratio * h);
	}
	const Vec inherited_shift = shift - inertial * compensation;
	prepare_wind(input, inertial * (compensation / (h * scale_ratio)), h);
	const Rotation world = (input.world_rotation * previous.world_rotation.inverse()).fraction(alpha) * previous.world_rotation;
	const Rotation world_delta = world * base.world_rotation.inverse();
	const float angle = 2 * std::atan2(world_delta.v.length(), std::abs(world_delta.w));
	float inherit = 1 - s.world_inertia;
	if (s.world_angular_speed_limit >= 0 && angle > 1e-7f) {
		inherit = std::max(inherit, 1 - s.world_angular_speed_limit * 0.01745329252f * h / angle);
	}
	const Rotation follow = world_delta.fraction(1 - compensation * (1 - inherit));
	const Rotation fixed_rotation = (input.fixed_rotation * previous.fixed_rotation.inverse()).fraction(alpha) * previous.fixed_rotation;
	const Rotation local_delta = base.world_rotation * (fixed_rotation * base.fixed_rotation.inverse()) * base.world_rotation.inverse();
	// The previous fixed frame has already been carried by follow. Only
	// the residual turn contributes to the team's angular velocity.
	const Rotation spin = world_delta * local_delta * follow.inverse();
	spin_speed = 2 * std::atan2(spin.v.length(), std::abs(spin.w)) / h;
	spin_axis = spin.v.unit({}) * (spin.w < 0 ? -1.f : 1.f);
	base.fixed_rotation = fixed_rotation;
	stability = s.stabilization_time > 0 ? saturate(stability + h / s.stabilization_time) : 1;
	const float alignment = previous.gravity_alignment + alpha * (input.gravity_alignment - previous.gravity_alignment);
	const float gravity = s.spring ? 0 : s.gravity * (1 - s.gravity_falloff * saturate(alignment));
	const bool has_frames = input.rotations.size() == input.pose.size();
	auto predict = [&](int i) {
		Particle &p = particles[i];
		const int root = topology->root[i];
		Particle &anchor = particles[root];
		const Vec rest_from = previous.world_rotation.inverse().apply(previous.pose[i] - previous.origin);
		const Vec rest_to = input.world_rotation.inverse().apply(input.pose[i] - input.origin);
		const Vec target = origin + world.apply(mix(rest_from, rest_to, alpha));
		Rotation joint;
		if (has_frames) {
			joint = (input.rotations[i] * previous.rotations[i].inverse()).fraction(alpha) * previous.rotations[i];
		}
		if (i == root) {
			// Separate animated root movement from rigid skeleton motion.
			anchor.pivot = base.pose[i];
			const Vec root_offset = anchor.pivot - base.origin;
			anchor.local_shift = world_delta.inverse().apply(target - origin) - root_offset;
			if (has_frames) {
				const Rotation change = joint * base.rotations[root].inverse();
				anchor.local_turn = base.world_rotation * change * base.world_rotation.inverse();
			}
		}
		if (has_frames) {
			base.rotations[i] = joint;
		}
		const Vec old_pose = base.pose[i];
		base.pose[i] = target;
		p.before = p.pos;
		if (p.pinned || (i == root && !s.spring)) {
			p.start = p.pos = target;
			return;
		}
		// Local inertia also carries residual animated deformation after removing root motion.
		const Vec relative = old_pose - anchor.pivot;
		const Vec deformation = world_delta.inverse().apply(target - base.pose[root]) - anchor.local_turn.apply(relative);
		const float local = 1 - s.local_inertia * (1 - s.depth_inertia * (1 - p.depth * p.depth));
		float rotation_follow = local;
		if (s.local_angular_speed_limit >= 0) {
			const float radians = 2 * std::atan2(anchor.local_turn.v.length(), std::abs(anchor.local_turn.w));
			if (radians > 1e-7f) {
				rotation_follow = std::max(local, 1 - s.local_angular_speed_limit * 0.01745329252f * h / radians);
			}
		}
		const Rotation local_follow = anchor.local_turn.fraction(rotation_follow);
		const Vec travel = anchor.local_shift + deformation;
		Vec move_follow = travel * local;
		if (s.local_linear_speed_limit >= 0) {
			// The local speed limit is in world units and independent of bind scale.
			move_follow = travel - (travel * (1 - local)).limited(h * s.local_linear_speed_limit);
		}
		const Vec moved = rotation_follow == 0 ? p.pos + move_follow : anchor.pivot + local_follow.apply(p.pos - anchor.pivot) + move_follow;
		p.start = base.origin + inherited_shift + follow.apply(moved - base.origin);
		p.carried = p.start;
		Vec acceleration = impulse * (ignore_depth ? 1 : 1 / mass(p.depth));
		float influence = s.wind_influence * (1 - p.contact) * (1 - s.wind_depth_falloff * (1 - p.depth * p.depth));
		acceleration = acceleration + s.gravity_direction * gravity + (root_wind.empty() ? Vec{} : root_wind[root] * influence);
		const float drag = saturate(1 - s.damping * s.damping_curve(p.depth) * 0.2f * (power > 1 ? std::pow(power, 0.3f) : power));
		Vec speed = replace_velocity ? Vec{} : follow.apply(local_follow.apply(p.velocity)) * (stability * drag);
		p.pos = p.start + (speed + acceleration * (h * scale_ratio)) * h;
		if (i == root) {
			Vec v = (p.pos - target).limited(s.spring_max_offset * scale_ratio);
			if (s.spring_normal_ratio < 1 && input.normals.size() == input.pose.size()) {
				Vec n = mix(previous.normals[i], input.normals[i], alpha).unit(input.normals[i]);
				const float along = n.dot(v);
				Vec tangent = v - n * along;
				float bound = std::sqrt(std::max(0.0f, s.spring_max_offset * s.spring_max_offset * scale_ratio * scale_ratio - tangent.dot(tangent))) * s.spring_normal_ratio;
				v = tangent + n * std::clamp(along, -bound, bound);
			}
			const float noise = s.spring_noise > 0 ? std::sin((elapsed + i * 49.6198f) * 2.4512f + p.pos.x + p.pos.y + p.pos.z) * s.spring_noise * 0.6f : 0;
			p.pos = target + v * (1 - saturate(s.spring_stiffness * (1 + noise)));
		}
	};
	// Only predictions are independent once their anchors have been sampled.
	// Keep Gauss-Seidel links and bends in the original order.
	if (dispatch && count > 256) {
		for (int i = 0; i < count; ++i) {
			if (topology->root[i] == i) {
				predict(i);
			}
		}
		parallel_for(dispatch, uint32_t((count + 255) / 256), [&](uint32_t chunk) {
			for (int i = int(chunk) * 256; i < std::min(count, int(chunk + 1) * 256); ++i) {
				if (topology->root[i] != i) {
					predict(i);
				}
			}
		});
	} else {
		for (int i = 0; i < count; ++i) {
			predict(i);
		}
	}
	// Reconstruct each baseline in its animated fixed-root frame before
	// blending. One shared pose feeds all structural constraints.
	spin_center = {};
	Vec old_center, local_travel;
	int fixed = 0;
	for (int i = 0; i < count; ++i) {
		const int root = topology->root[i];
		const Rotation frame = has_frames ? world * base.rotations[root] : world;
		reference_pose[i] = !has_frames ? base.pose[i] : mix(base.pose[root] + frame.apply(bind_offset[i]), base.pose[i], s.animation_pose_ratio);
		if (root == i) {
			old_center = old_center + particles[i].pivot;
			local_travel = local_travel + particles[i].local_shift;
			spin_center = spin_center + base.pose[i];
			++fixed;
		}
	}
	spin_center = fixed ? spin_center * (1.f / fixed) : origin;
	// Sweep relative to the same carried frame as the particles. Freshly
	// registered colliders have no previous transform to carry.
	const Vec old_origin = base.origin;
	old_center = fixed ? old_center * (1.f / fixed) : old_origin;
	local_travel = fixed ? local_travel * (1.f / fixed) : Vec{};
	Vec carry = local_travel * s.local_inertia;
	if (s.local_linear_speed_limit >= 0) {
		carry = carry.limited(s.local_linear_speed_limit * h);
	}
	float local_follow = 1 - s.local_inertia;
	if (s.local_angular_speed_limit >= 0) {
		const float radians = 2 * std::atan2(local_delta.v.length(), std::abs(local_delta.w));
		if (radians > 1e-7f) {
			local_follow = std::max(local_follow, 1 - s.local_angular_speed_limit * 0.01745329252f * h / radians);
		}
	}
	const Rotation carried_turn = follow * local_delta.fraction(local_follow);
	const Vec new_center = old_origin + inherited_shift + follow.apply(old_center - old_origin + local_travel - carry);
	base.origin = origin;
	base.world_rotation = world;
	for (size_t i = 0; i < input.colliders.size(); ++i) {
		const auto &from = contact_from[i];
		const auto &to = input.colliders[i];
		auto &c = base.colliders[i];
		auto &before = contact_before[i];
		before = c;
		if (has_contact_history[i]) {
			before.a = new_center + carried_turn.apply(c.a - old_center);
			before.b = c.kind == ContactShape::PLANE ? carried_turn.apply(c.b) : new_center + carried_turn.apply(c.b - old_center);
			before.orientation = carried_turn * c.orientation;
		}
		c = to;
		has_contact_history[i] = true;
		c.a = mix(from.a, to.a, alpha);
		c.b = mix(from.b, to.b, alpha);
		if (c.kind == ContactShape::PLANE) {
			c.b = c.b.unit(to.b);
		} else if (c.kind == ContactShape::CAPSULE) {
			const Rotation turn = to.orientation * from.orientation.inverse();
			const Rotation partial = turn.fraction(alpha);
			c.orientation = partial * from.orientation;
			// Interpolating the end points alone shortens a rotating capsule.
			const Vec mid = (c.a + c.b) * 0.5f;
			const Vec half = partial.apply(mix(from.b - from.a, turn.inverse().apply(to.b - to.a), alpha)) * 0.5f;
			c.a = mid - half;
			c.b = mid + half;
		}
		if (c.kind != ContactShape::PLANE) {
			Vec a = before.a, b = c.a;
			float radius = std::max(c.radius, before.radius);
			if (c.kind == ContactShape::CAPSULE) {
				// Enclose rotations between samples, not just the two axes.
				a = (before.a + before.b) * .5f;
				b = (c.a + c.b) * .5f;
				radius = std::max({ radius, c.end_radius, before.end_radius }) + .5f * std::max((before.b - before.a).length(), (c.b - c.a).length());
			}
			const Vec extent{ radius, radius, radius };
			contact_boxes[i] = { Vec{ std::min(a.x, b.x), std::min(a.y, b.y), std::min(a.z, b.z) } - extent,
				Vec{ std::max(a.x, b.x), std::max(a.y, b.y), std::max(a.z, b.z) } + extent };
		}
	}

	for (int i = 0; i < count; ++i) {
		const int root = topology->root[i];
		if (root == i || particles[i].pinned) {
			continue;
		}
		Vec v = particles[i].pos - particles[root].pos;
		float rest = topology->root_distance[i] * scale_ratio;
		if (s.animation_pose_ratio > 0) {
			rest = (reference_pose[i] - reference_pose[root]).length();
		}
		if (rest > 1e-7f) {
			float ratio = v.length() / rest;
			float target = std::clamp(ratio, s.spring ? 0.2f : 1 - s.tether_compression, 1.03f);
			correct(i, v.unit({}) * ((target - ratio) * rest * saturate(std::abs(target - ratio) / 0.3f)), 0.7f);
		}
	}
	distances();
	angles(power, alignment);
	bend();
	for (Particle &p : particles) {
		p.deepest_contact = p.normal = p.surface_velocity = {};
		p.contact_count = 0;
	}
	contacts(true);
	distances();
	for (int i = 0; i < count; ++i) {
		const int parent = topology->parent[i];
		if (parent < 0 || particles[i].pinned) {
			continue;
		}
		// Distance projection can reopen a limited joint. Finish from root to
		// tip without moving parents that already satisfied their limits.
		Particle &p = particles[i];
		const Vec reference = particles[parent].bend.apply(reference_pose[i] - reference_pose[parent]);
		const float limit = s.angle_limit * s.angle_limit_curve(p.depth);
		const Vec edge = p.pos - particles[parent].pos;
		if (limit < 180 && edge.dot(reference) < std::cos(limit * 0.01745329252f) * edge.length() * reference.length()) {
			const Vec bounded = turn(edge, reference, s.angle_limit_stiffness, limit * 0.01745329252f);
			correct(i, bounded - edge, 0.9f);
		}
		p.bend = Rotation::between(reference, p.pos - particles[parent].pos, p.bend.v) * particles[parent].bend;
	}
	// Recheck residual penetration after the distance pass. Never apply
	// the swept displacement twice. Motion bounds take final priority.
	contacts(false);
	edge_contacts();
	if (!s.spring && (s.max_displacement > 0 || s.backstop_radius > 0)) {
		for (int i = 0; i < count; ++i) {
			if (particles[i].pinned || topology->parent[i] < 0 || (input.motion_mask.size() == particles.size() && !input.motion_mask[i])) {
				continue;
			}
			const auto &p = particles[i];
			const Vec delta = p.pos - base.pose[i];
			Vec bounded = s.max_displacement > 0 ? delta.limited(scale_ratio * s.max_displacement * s.max_displacement_curve(p.depth * p.depth)) : delta;
			if (s.backstop_radius > 0 && input.normals.size() == input.pose.size()) {
				const Vec normal = mix(previous.normals[i], input.normals[i], alpha).unit(input.normals[i]);
				const Vec v = bounded + normal * scale_ratio * (s.backstop_distance * s.backstop_curve(p.depth * p.depth) + s.backstop_radius);
				bounded = bounded + v.unit(normal) * std::max(0.0f, s.backstop_radius * scale_ratio - v.length());
			}
			correct(i, (bounded - delta) * s.motion_stiffness, 0.95f);
		}
	}
}

void Chain::finish_step(float h) {
	const Settings &s = settings;
	const float friction = s.spring ? .5f : s.friction;
	for (Particle &p : particles) {
		if (p.contact_count > 0) {
			p.normal = p.normal.unit({});
			p.surface_velocity = p.surface_velocity * (1.0f / p.contact_count);
		}
		Vec velocity = (p.pos - p.start) * (1 / h);
		if (p.contact > 0 && p.normal.dot(p.normal) > 0 && friction > 0) {
			Vec relative = velocity - p.surface_velocity;
			const float normal_speed = relative.dot(p.normal);
			const Vec slip = relative - p.normal * normal_speed;
			// Constraint attenuation modifies start, but static friction must
			// measure actual displacement relative to the moving surface.
			const Vec travel = p.pos - p.carried - p.surface_velocity * h;
			const Vec tangent = travel - p.normal * travel.dot(p.normal);
			const float excess = tangent.length() / h - friction * scale_ratio;
			p.sticking = saturate(p.sticking + (excess < 0 ? 0.04f : -std::max(0.05f, excess / 0.2f)));
			const Vec rollback = tangent * p.sticking;
			p.pos = p.pos - rollback;
			p.start = p.start - rollback;
			const float incidence = saturate(0.5f + 0.5f * relative.unit({}).dot(p.normal));
			velocity = velocity - slip * ((1 - incidence * incidence) * saturate(p.contact * friction)) - p.normal * std::min(0.0f, normal_speed);
		} else {
			p.sticking = saturate(p.sticking - 0.05f);
		}
		p.contact *= 0.6f;
		if (s.particle_speed_limit >= 0) {
			velocity = velocity.limited(s.particle_speed_limit * scale_ratio);
		}
		if (s.centrifugal_acceleration > 0 && spin_speed > 1e-6f) {
			const Vec offset = p.pos - spin_center;
			const Vec radial = offset - spin_axis * offset.dot(spin_axis);
			const Vec tangent = spin_axis.cross(radial).unit({});
			const float gain = saturate(velocity.unit({}).dot(tangent));
			velocity = velocity + radial * ((2 - p.depth) * spin_speed * spin_speed * gain * 0.02f * s.centrifugal_acceleration);
		}
		p.velocity = velocity * stability;
		p.measured = (p.pos - p.before) * (1 / h);
		max_speed = std::max(max_speed, p.velocity.length());
	}
}

void Chain::advance(const Input &input, double delta) {
	const double dt = begin_frame(input, delta);
	if (dt < 0) {
		return;
	}
	for (int i = 0; i < last_steps; ++i) {
		solve_step(input, i);
		finish_step(float(1.0 / settings.frequency));
	}
	finish_frame(input, dt);
}

double Chain::begin_frame(const Input &input, double delta) {
	if (!std::isfinite(delta) || delta < 0) {
		last_steps = 0;
		return -1;
	}
	if (particles.size() != input.pose.size() || previous.rotations.size() != input.rotations.size() || previous.normals.size() != input.normals.size()) {
		reset(input, topology);
	}
	if (input.pose.empty() || !topology) {
		last_steps = 0;
		return -1;
	}
	bool teleported = false;
	if (settings.teleport_mode >= 1) {
		const Rotation turn = input.world_rotation * sampled_rotation.inverse();
		const float degrees = 114.591559f * std::atan2(turn.v.length(), std::abs(turn.w));
		if ((input.origin - sampled_origin).length() >= settings.teleport_distance * scale_ratio || degrees >= settings.teleport_rotation) {
			teleported = true;
			if (settings.teleport_mode < 2) {
				const float ratio = scale_ratio;
				reset(input, topology);
				scale_ratio = ratio;
			} else {
				teleport(turn, input.origin - turn.apply(sampled_origin), false);
			}
		}
	}
	const double h = 1.0 / settings.frequency;
	double dt = std::max(0.0, delta * settings.time_scale);
	const double due = std::floor((remainder + dt) / h + 1e-7);
	last_steps = int(std::min(due, double(settings.max_steps)));
	// Filter component velocity once per running frame, using the
	// unscaled frame interval. Keep the unconsumed displacement across
	// fractional steps, independently of the last simulated pose.
	if (!teleported && settings.movement_smoothing >= 1e-6f && delta > 0 && dt > 0) {
		if (last_steps > 0) {
			Vec velocity = (input.origin - sampled_origin) * float(1 / delta);
			if (settings.world_linear_speed_limit >= 0) {
				velocity = velocity.limited(settings.world_linear_speed_limit * scale_ratio);
			}
			const float t = 1 - settings.movement_smoothing;
			filtered_speed = mix(filtered_speed, velocity, 0.01f + 0.99f * t * t * t);
		}
		const Vec movement = filtered_speed * float(delta);
		smooth_span = smooth_span + movement;
		smooth_remaining = smooth_remaining + movement;
	} else if (settings.movement_smoothing < 1e-6f) {
		filtered_speed = smooth_span = smooth_remaining = {};
	}
	sampled_origin = input.origin;
	sampled_rotation = input.world_rotation;
	const double discarded = (due - last_steps) * h;
	retained_time = dt > 0 ? saturate(float((dt - discarded) / dt)) : 1;
	discarded_time += discarded;
	dt -= discarded;
	input_span += dt;
	remainder = std::max(0.0, remainder + dt - last_steps * h);
	max_speed = 0;
	if (last_steps > 0) {
		match_contacts(input);
	} else {
		// A shape can leave and re-enter between substeps. Forget its old
		// transform immediately so it is treated as a new shape on return.
		auto &old = previous.colliders;
		old.erase(std::remove_if(old.begin(), old.end(), [&](const ContactShape &shape) {
			return std::none_of(input.colliders.begin(), input.colliders.end(), [&](const ContactShape &candidate) {
				return shape.id == candidate.id && shape.kind == candidate.kind;
			});
		}),
				old.end());
	}
	return dt;
}
void Chain::solve_step(const Input &input, int index, Dispatch dispatch) {
	const double h = 1.0 / settings.frequency;
	const double age = remainder + (last_steps - index - 1) * h;
	step(input, input_span > 0 ? saturate(float(1 - age / input_span)) : 1, float(h), dispatch);
}
void Chain::finish_frame(const Input &input, double dt) {
	const double h = 1.0 / settings.frequency;
	if (last_steps > 0) {
		previous = input;
		smooth_span = {};
		input_span = 0;
		impulse = {};
		replace_velocity = false;
	}
	const float t = dt > 0 ? saturate(float(dt / (dt + h - remainder))) : 0;
	effective_weight = saturate(stability * settings.blend_weight * settings.distance_weight);
	for (size_t i = 0; i < particles.size(); ++i) {
		Particle &p = particles[i];
		const int root = topology->root[i];
		if (p.pinned || (int(i) == root && !settings.spring)) {
			p.display = input.pose[i];
		} else if (settings.prediction) {
			p.display = mix(p.display, p.pos + p.measured * float(h), t);
			if (int(i) != root) {
				const float limit = (input.pose[i] - input.pose[root]).length() * 1.3f;
				p.display = input.pose[root] + (p.display - input.pose[root]).limited(limit);
			}
		} else {
			p.display = p.pos;
		}
		output[i] = mix(input.pose[i], p.display, effective_weight);
	}
}
} // namespace cloth_sim
