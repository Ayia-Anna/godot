/**************************************************************************/
/*  chain_test.cpp                                                        */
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

#include "../solver/chain.h"
#include "../solver/proxy.h"
#include "../solver/simulation_group.h"

#include <algorithm>
#include <cassert>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>

using namespace cloth_sim;

static Input fixture(float x = 0, float roll = 0) {
	Input input;
	input.origin = { x, 0, 0 };
	for (int i = 0; i < 4; ++i) {
		input.pose.push_back({ x + 0.2f * i * std::sin(roll), -0.2f * i * std::cos(roll), 0 });
	}
	return input;
}

static void replay(const char *path) {
	std::ifstream csv(path);
	std::string row;
	std::getline(csv, row);
	Chain chains[2];
	chains[1].settings.spring = true;
	float peak[3] = {};
	double squared[3] = {};
	int count = 0;
	while (std::getline(csv, row)) {
		std::replace(row.begin(), row.end(), ',', ' ');
		std::istringstream values(row);
		int frame;
		double dt;
		float x, angle;
		values >> frame >> dt >> x >> angle;
		assert(frame == count);
		count++;
		Input input = fixture(x, angle * 0.01745329252f);
		for (Chain &chain : chains) {
			chain.settings.damping = 0.1f;
			if (frame == 0 || frame == 160) {
				chain.reset(input);
			}
			chain.advance(input, dt);
		}
		Vec actual[] = { chains[0].output.back(), chains[1].output.back(), chains[1].output[0] };
		for (int i = 0; i < 3; i++) {
			Vec expected;
			values >> expected.x >> expected.y;
			assert(values);
			float err = (expected - actual[i]).length();
			peak[i] = std::max(peak[i], err);
			squared[i] += err * err;
		}
	}
	assert(count == 240);
	for (int i = 0; i < 3; i++) {
		std::printf("trace %d RMS %.7f peak %.7f\n", i, std::sqrt(squared[i] / count), peak[i]);
		assert(std::sqrt(squared[i] / count) <= 0.025);
		assert(peak[i] <= (i == 2 ? 0.025 : 0.06));
	}
}

static void replay_spatial(const char *path) {
	std::ifstream csv(path);
	std::string row;
	std::getline(csv, row);
	Chain pair[2];
	double squares[2] = {};
	float peak[2] = {};
	int index = 0;
	while (std::getline(csv, row)) {
		std::replace(row.begin(), row.end(), ',', ' ');
		std::istringstream values(row);
		int frame;
		double dt;
		Input input;
		Vec &origin = input.origin;
		Rotation &q = input.world_rotation;
		values >> frame >> dt >> origin.x >> origin.y >> origin.z >> q.v.x >> q.v.y >> q.v.z >> q.w;
		assert(values && frame == index);
		q = q.unit();
		for (int j = 0; j < 4; ++j) {
			input.pose.push_back(origin + q.apply({ 0, -0.2f * j, 0 }));
		}
		input.gravity_alignment = (1 + q.apply({ 0, 1, 0 }).y) * 0.5f;
		input.colliders.push_back({ ContactShape::SPHERE, { 0.087f, -0.59f, 0 }, {}, 0.075f, 0, 1 });
		for (int i = 0; i < 2; ++i) {
			Chain &chain = pair[i];
			chain.settings.damping = 0.1f;
			chain.settings.world_inertia = 0.65f;
			chain.settings.world_angular_speed_limit = 720;
			chain.settings.friction = 0.25f;
			chain.settings.angle_limit = 30;
			chain.advance(input, dt);
			Vec reference;
			values >> reference.x >> reference.y >> reference.z;
			assert(values);
			float error = (chain.output.back() - reference).length();
			squares[i] += error * error;
			peak[i] = std::max(error, peak[i]);
			input.colliders.clear();
		}
		++index;
	}
	assert(index == 240);
	for (int i = 0; i < 2; ++i) {
		double rms = std::sqrt(squares[i] / index);
		std::printf("spatial %d RMS %.7f peak %.7f\n", i, rms, peak[i]);
		assert(rms <= 0.025 && peak[i] <= 0.06f);
	}
}

static void test_forces() {
	Input input = fixture();
	Chain weighted;
	weighted.settings.gravity = 0;
	weighted.settings.stabilization_time = 0;
	weighted.settings.distance_stiffness = 0;
	weighted.settings.angle_recovery_stiffness = 0;
	weighted.settings.prediction = false;
	weighted.reset(input);
	Chain uniform = weighted;
	weighted.add_force({ 20, 0, 0 }, false, false);
	uniform.add_force({ 20, 0, 0 }, false, true);
	for (Chain *chain : { &weighted, &uniform }) {
		chain->advance(input, 1.0 / 120);
		assert(chain->last_steps == 0 && chain->output[1].x == 0);
		chain->advance(input, 1.0 / 120);
		assert(chain->last_steps == 1 && chain->output[1].x > 0);
	}
	assert(uniform.output[1].x > weighted.output[1].x * 2);
	Chain replaced = uniform;
	replaced.add_force({ 0, 0, 10 }, true, true);
	replaced.advance(input, 1.0 / 90);
	assert(std::abs(replaced.output[1].x - uniform.output[1].x) < 1e-6f);
	assert(replaced.output[1].z > 0);
	uniform.settings.max_displacement = 0.005f;
	uniform.add_force({ 1000, 0, 0 }, false, true);
	uniform.advance(input, 1.0 / 90);
	assert((uniform.output[1] - input.pose[1]).length() <= 0.00501f);
}

static void test_constraints() {
	Input input = fixture();
	input.normals.assign(4, Vec{ 0, 0, 1 });
	Chain chain;
	chain.settings.stabilization_time = 0;
	chain.settings.prediction = false;
	chain.settings.gravity_falloff = 1;
	chain.reset(input);
	chain.advance(input, 1.0 / 90);
	assert((chain.output.back() - input.pose.back()).length() < 1e-6f);
	chain.settings.backstop_radius = 0.05f;
	chain.add_force({ 0, 0, -50 }, false, true);
	chain.advance(input, 1.0 / 90);
	assert(chain.output.back().z > -0.0001f);
	chain.settings.world_inertia = 0;
	chain.settings.angle_limit = 0;
	chain.reset(input);
	Input translated = fixture(2);
	translated.normals = input.normals;
	chain.advance(translated, 1.0 / 90);
	assert((chain.output.back() - translated.pose.back()).length() < 1e-6f);
}

static Chain isolated() {
	Chain chain;
	chain.settings.prediction = false;
	chain.settings.gravity = 0;
	chain.settings.stabilization_time = 0;
	chain.settings.angle_recovery_stiffness = 0;
	chain.settings.damping = 0;
	return chain;
}

static void test_distance_types() {
	const std::vector<Vec> rest{ {}, { 0, -1, 0 }, { 1, 0, 0 }, { 1, -1, 0 } };
	const auto data = ClothBuildData::build(rest, { -1, 0, -1, 2 }, { { 1, 3 } }, {}, { { 0, 3 } });
	using Link = ClothBuildData::Link;
	assert(data && data->neighbor_offsets[4] - data->neighbor_offsets[3] == 3);
	const auto *links = data->neighbor_links.data() + data->neighbor_offsets[3];
	assert(links[0].kind == Link::BASELINE && links[1].kind == Link::HORIZONTAL && links[2].kind == Link::DIAGONAL);
	assert(data->neighbor_links[data->neighbor_offsets[1] - 1].kind == Link::DIAGONAL && data->neighbor_links[data->neighbor_offsets[2] - 1].kind == Link::HORIZONTAL);
	for (int fps : { 30, 90, 120 }) {
		float t = 90.0f / fps;
		float scaled = t > 1 ? std::sqrt(t) : t;
		assert(links[0].stiffness(scaled) == std::min(1.0f, scaled));
		assert(links[1].stiffness(scaled) == scaled * 0.5f);
		assert(links[2].stiffness(scaled) == scaled * 0.5f);
	}
	assert(!ClothBuildData::build(rest, { -1, 0, -1, 2 }, { { 1, 3 } }, {}, { { 3, 1 } }));
	Input coincident;
	coincident.pose.resize(2);
	Chain zero_rest = isolated();
	zero_rest.reset(coincident);
	zero_rest.add_force({ 81, 0, 0 }, true, true);
	zero_rest.advance(coincident, 1.0 / 90);
	// One centimetre, halved twice by the distance passes.
	assert(std::abs(zero_rest.output[1].x - 0.0025f) < 1e-6f);
	// One free particle between two fixed roots. Stretch only the cross edge.
	// Check both distance passes through the solver, independent of the accessor.
	Input start;
	start.pose = { { 0, 1, 0 }, {}, { 1, 0, 0 } };
	auto mesh = ClothBuildData::build(start.pose, { -1, 0, -1 }, { { 1, 2 } });
	for (int fps : { 30, 90, 120 }) {
		Chain chain = isolated();
		chain.settings.frequency = fps;
		chain.reset(start, mesh);
		Input moved = start;
		moved.pose[2].x += 0.001f;
		chain.advance(moved, 1.0 / fps);
		float t = 90.0f / fps;
		float response = (t > 1 ? std::sqrt(t) : t) * 0.5f / 1.02f / 2;
		float expected = 0.001f * (2 * response - response * response);
		assert(std::abs(chain.output[1].x - expected) < 1e-6f);
	}
}

static void test_audit_contacts() {
	const double h = 1.0 / 90;
	Input input;
	input.pose = { { 0, 1, 0 }, {} };
	auto solve = [&](std::vector<ContactShape> shapes, float motion = 0.0f) {
		Chain c = isolated();
		c.settings.distance_stiffness = 0;
		c.settings.max_displacement = motion;
		c.settings.friction = 0.5f;
		input.colliders = shapes;
		c.reset(input);
		c.advance(input, h);
		return c;
	};
	ContactShape a{ ContactShape::SPHERE, { -0.1f, 0, 0 }, {}, 0.1f, 0, 1 };
	ContactShape b{ ContactShape::SPHERE, { 0.1f, 0, 0 }, {}, 0.1f, 0, 2 };
	auto pinched = solve({ a, b });
	assert(pinched.output[1].length() < 1e-6f);
	assert((pinched.output[1] - solve({ b, a }).output[1]).length() < 1e-6f);
	assert(solve({ a }).get_particles()[1].velocity.x > 0.1f);
	assert(solve({ a }, 0.005f).output[1].length() <= 0.00501f);
	a.a.x = -0.13f;
	auto near = solve({ a });
	const float remembered = near.get_particles()[1].contact;
	assert(remembered > 0 && remembered < 1 && near.output[1].length() < 1e-6f);
	input.colliders.clear();
	near.advance(input, h);
	assert(std::abs(near.get_particles()[1].contact - remembered * 0.6f) < 1e-6f);
	for (auto kind : { ContactShape::SPHERE, ContactShape::CAPSULE }) {
		a = { kind, { -0.2f, 0, 0 }, { -0.2f, 0.5f, 0 }, 0.025f, 0.025f, 1 };
		auto swept = solve({ a });
		input.colliders[0].a.x = input.colliders[0].b.x = 0.2f;
		swept.advance(input, h);
		assert(swept.output[1].x > 0.24f);
	}
	// Rotate around a fixed midpoint. The old normal points up and the
	// transported normal points left, even though the closest station is still.
	a = { ContactShape::CAPSULE, { -0.5f, -0.25f, 0 }, { 0.5f, -0.25f, 0 }, 0.05f, 0.05f, 3 };
	auto pivot = solve({ a });
	input.colliders[0].a = { 0, -0.75f, 0 };
	input.colliders[0].b = { 0, 0.25f, 0 };
	input.colliders[0].orientation = Rotation::between({ 1, 0, 0 }, { 0, 1, 0 });
	pivot.advance(input, h);
	assert(pivot.output[1].x < -0.069f);
	input.colliders.clear();
	Chain spring = isolated();
	spring.settings.spring = true;
	spring.settings.max_displacement = 1e-5f;
	spring.reset(input);
	spring.add_force({ 90, 0, 0 }, true, true);
	spring.advance(input, h);
	assert(spring.output[1].x > 1e-3f);
}

static void test_surface_depth() {
	// Two islands, one short and one long. Welding alone is not reduction.
	SurfaceInput panel;
	panel.vertices = { {}, { 1, 0, 0 }, { 0, -1, 0 }, { 2, 0, 0 }, { 3, 0, 0 }, { 2, -2, 0 }, {} };
	panel.faces = { { 6, 1, 2 }, { 3, 4, 5 } };
	panel.pins = { 0, 1, 3, 4 };
	panel.weld = 0.0001f;
	panel.reduction = 0.01f;
	Proxy mesh;
	assert(mesh.build(panel) && !mesh.is_reduced && mesh.order.size() == 6);
	assert(mesh.topology->depth[mesh.mapping[2].representative] == 0.5f);
	assert(mesh.topology->depth[mesh.mapping[5].representative] == 1);
}

static void test_inertia_controls() {
	const double h = 1.0 / 90;
	Input idle = fixture(), moved = fixture(0.12f);
	for (int mode = 0; mode <= 3; ++mode) {
		Chain chain = isolated();
		chain.settings.teleport_distance = 0.05f;
		chain.settings.teleport_mode = float(mode % 3);
		if (mode == 3) {
			chain.settings.world_linear_speed_limit = 0;
		}
		chain.reset(idle);
		chain.advance(moved, h);
		if (mode) {
			assert(std::abs(chain.output.back().x - .12f) < 1e-5f);
		} else {
			assert(chain.output.back().x < .06f);
		}
	}
	idle.rotations.resize(4);
	Input bent = fixture(0, 1.5707963f);
	bent.rotations.resize(4);
	float last = -1;
	for (float ratio : { 0.f, .5f, 1.f }) {
		Chain chain = isolated();
		chain.settings.animation_pose_ratio = ratio;
		chain.settings.angle_limit = 0;
		chain.reset(idle);
		chain.advance(bent, h);
		float x = (chain.output[1] - chain.output[0]).unit({}).x;
		assert(x > last + .15f);
		last = x;
	}
	Chain noisy = isolated();
	noisy.settings.spring = true;
	noisy.settings.spring_noise = 1;
	noisy.reset(idle);
	noisy.advance(moved, h);
	Vec first = noisy.output[0];
	noisy.advance(idle, h);
	noisy.reset(idle);
	noisy.advance(moved, h);
	assert((noisy.output[0] - first).length() < 1e-7f);
}

static void test_motion_and_edge_history() {
	const double h = 1.0 / 90;
	Input input;
	input.pose = { { -1, 0, 0 }, { 1, 0, 0 } };
	input.colliders = { { ContactShape::SPHERE, { 0, 0, -0.13f }, {}, 0.1f, 0, 7 } };
	Chain edge = isolated();
	edge.settings.edge_collision = true;
	edge.settings.friction = 0.5f;
	edge.reset(input);
	edge.advance(input, h);
	assert(edge.get_particles()[1].contact > 0 && edge.output[1].z == 0);
	input.colliders[0].a.z = 0.3f;
	edge.advance(input, h);
	assert(edge.output[1].z > 0.1f);
	Chain no_edge = isolated();
	no_edge.reset(input);
	no_edge.advance(input, h);
	assert(no_edge.output[1].z == 0);

	Input base = fixture();
	Chain scaled = isolated();
	scaled.reset(base);
	scaled.rescale(2);
	for (auto &v : base.pose) {
		v = v * 2;
	}
	scaled.advance(base, h);
	assert((scaled.output.back() - base.pose.back()).length() < 1e-5f);
	auto acceleration = [&](float angle, float speed, bool axis) {
		Input idle = fixture();
		if (axis) {
			for (Vec &v : idle.pose) {
				v = { 0, 0, v.y };
			}
		}
		Input turn = idle;
		turn.world_rotation = { { 0, 0, std::sin(angle / 2) }, std::cos(angle / 2) };
		for (auto &v : turn.pose) {
			v = turn.world_rotation.apply(v);
		}
		Chain rotor = isolated();
		rotor.settings.centrifugal_acceleration = 1;
		rotor.reset(idle);
		rotor.add_force({ speed * 90, 0, 0 }, true, true);
		rotor.advance(turn, h);
		return -rotor.get_particles().back().velocity.y;
	};
	assert(acceleration(.1f, 1, false) > acceleration(-.1f, 1, false) + .1f);
	assert(std::abs(acceleration(0, 0, false)) < 1e-6f);
	assert(std::abs(acceleration(.1f, 0, true)) < 1e-6f);
}

static void test_spring_contact_shell() {
	// The stored contact has already decayed by 0.6 at the end of one step.
	auto contact = [](ContactShape::Kind kind, float gap, bool spring, float limit) {
		Chain c = isolated();
		c.settings.particle_radius = .03f;
		c.settings.spring = spring;
		c.settings.spring_contact_limit = limit;
		Input input = fixture();
		const Vec tip = input.pose.back();
		const Vec center = tip - Vec{ .13f + gap, 0, 0 };
		ContactShape shape{ kind, center, center + Vec{ 0, 0, .1f }, .1f, .1f, 1 };
		if (kind == ContactShape::PLANE) {
			shape.a.x += .1f;
			shape.b = { 1, 0, 0 };
		}
		input.colliders.push_back(shape);
		c.reset(input);
		c.advance(input, 1.0 / 90);
		return c.get_particles().back().contact;
	};
	for (float limit : { 0.f, .05f }) {
		assert(std::abs(contact(ContactShape::SPHERE, .005f, true, limit) - .3f) < 1e-5f);
		assert(contact(ContactShape::SPHERE, .015f, true, limit) == 0);
		assert(std::abs(contact(ContactShape::SPHERE, -.002f, true, limit) - .6f) < 1e-5f);
	}
	assert(std::abs(contact(ContactShape::SPHERE, .015f, false, 0) - .3f) < 1e-5f);
	for (auto kind : { ContactShape::CAPSULE, ContactShape::PLANE }) {
		assert(std::abs(contact(kind, .015f, true, .05f) - .3f) < 1e-5f);
	}
}

static void test_angle_snapshot() {
	// Translate all movable points by 4 cm. Projecting the first link
	// moves the parent of the second, whose input length is still 20 cm.
	const Input idle = fixture();
	Chain c = isolated();
	c.settings.distance_stiffness = 0;
	c.settings.angle_limit = 0;
	c.reset(idle);
	c.add_force({ 324, 0, 0 }, true, true);
	c.advance(idle, 1.0 / 90);
	const auto &points = c.get_particles();
	assert(std::abs(points[1].angle_length - std::sqrt(.0416f)) < 1e-6f);
	assert(std::abs(points[2].angle_length - .2f) < 1e-6f);
	assert(std::abs(points[3].angle_length - .2f) < 1e-6f);

	// A depth curve can enable limits even with the default 180 degrees.
	Chain curved = isolated();
	curved.settings.angle_limit_curve.samples.back() = .5f;
	curved.reset(idle);
	curved.advance(idle, 1.0 / 90);
	assert(std::abs(curved.get_particles().back().angle_length - .2f) < 1e-6f);
}

static void test_carried_spin() {
	// Subtract a control step so the measured response contains only
	// centrifugal velocity, independent of constraint projection.
	auto response = [](float inertia, float limit, bool bone) {
		Input idle = fixture(), turn = idle;
		turn.world_rotation = { { 0, 0, std::sin(.05f) }, std::cos(.05f) };
		for (auto &v : turn.pose) {
			v = turn.world_rotation.apply(v);
		}
		if (bone) {
			turn.fixed_rotation = { { std::sin(.05f), 0, 0 }, std::cos(.05f) };
		}
		auto velocity = [&](float gain) {
			Chain c = isolated();
			c.settings.world_inertia = inertia;
			c.settings.world_angular_speed_limit = limit;
			c.settings.centrifugal_acceleration = gain;
			c.reset(idle);
			c.add_force(bone ? Vec{ 0, 0, -90 } : Vec{ 90, 0, 0 }, true, true);
			c.advance(turn, 1.0 / 90);
			return c.get_particles().back().velocity;
		};
		return velocity(1) - velocity(0);
	};
	assert(response(0, -1, false).length() < 1e-5f);
	assert(response(1, 0, false).length() < 1e-5f);
	assert(response(1, -1, false).length() > .8f);
	const float half_speed_deg = .05f * 90 * 180 / std::acos(-1.f);
	assert((response(.5f, -1, false) - response(1, half_speed_deg, false)).length() < 1e-4f);
	// A local X turn survives a fully carried Z turn, in the new world frame.
	const Vec local = response(0, -1, true);
	assert(local.length() > .8f && std::abs(local.x * std::cos(.1f) + local.y * std::sin(.1f)) < 1e-5f);
}

static void test_contact_and_fixed_frame() {
	const double h = 1.0 / 90;
	Input input = fixture();
	input.colliders = { { ContactShape::SPHERE, { 0, -.6f, -.13f }, {}, .1f, 0, 42 } };
	for (bool local : { false, true }) {
		Chain c = isolated();
		c.settings.local_inertia = c.settings.world_inertia = 0;
		c.settings.friction = 0;
		c.reset(input);
		Input moved = input;
		for (auto &v : moved.pose) {
			v.x += .4f;
		}
		moved.origin.x = local ? 0 : .4f;
		moved.colliders[0].a.x += .4f;
		c.advance(moved, h);
		const auto &tip = c.get_particles().back();
		assert(tip.contact > .1f && tip.surface_velocity.length() < 1e-4f);
		assert((c.output.back() - moved.pose.back()).length() < 1e-5f);
	}
	Input idle = fixture();
	idle.rotations.resize(4);
	FixedFrame fixed;
	const std::vector<int> parents{ -1, 0, 1, 2 };
	fixed.sample(idle, parents, { 0, -1, 0 }, true);
	Chain c = isolated();
	c.settings.particle_speed_limit = .2f;
	c.settings.centrifugal_acceleration = 1;
	c.reset(idle);
	idle.rotations[0] = { { 0, 0, std::sin(.05f) }, std::cos(.05f) };
	fixed.sample(idle, parents, { 0, -1, 0 }, false);
	c.add_force({ 90, 0, 0 }, true, true);
	c.advance(idle, h);
	assert(c.get_particles().back().velocity.y < -.5f);
	assert(c.max_speed > .2f);
	Chain spring = isolated();
	spring.settings.spring = true;
	spring.settings.spring_stiffness = spring.settings.spring_noise = 1;
	Input single;
	single.pose = { { 1.5f, 0, 0 } };
	spring.reset(single);
	spring.add_force({ 300, 0, 0 }, true, true);
	spring.advance(single, h);
	assert(spring.output.front().x >= single.pose.front().x);
}

static void test_sliding_edge() {
	for (auto kind : { ContactShape::SPHERE, ContactShape::CAPSULE }) {
		for (float z : { -.05f, -.13f, -.2f }) {
			Input input;
			input.pose = { { -1, 0, 0 }, { 1, 0, 0 } };
			input.colliders = { { kind, { -.6f, 0, -.6f }, { -.6f, .2f, -.6f }, .1f, .1f, 9 } };
			Chain chain = isolated();
			chain.settings.edge_collision = true;
			chain.settings.friction = kind == ContactShape::SPHERE ? 0 : .5f;
			chain.reset(input);
			input.colliders[0].a = { .6f, 0, z };
			input.colliders[0].b = { .6f, .2f, z };
			chain.advance(input, 1.0 / 90);
			assert((chain.output[1].z > .01f) == (z > -.12f));
			assert((chain.get_particles()[1].contact > 0) == (z > -.14f));
		}
	}
}

static void test_frame_motion() {
	const double h = 1.0 / 90;
	for (float scale : { .1f, 1.f, 2.f }) {
		auto pose = [scale](float x) {
			Input input;
			input.origin = { x * scale, 0, 0 };
			input.pose = { input.origin, input.origin + Vec{ 0, -10 * scale, 0 } };
			return input;
		};
		auto setup = [&]() {
			Chain chain = isolated();
			chain.settings.distance_stiffness = 0;
			Input rest;
			rest.pose = { {}, { 0, -10, 0 } };
			chain.reset(rest);
			chain.rescale(scale);
			return chain;
		};
		Chain forces = setup();
		forces.settings.gravity_direction = { 1, 0, 0 };
		forces.settings.gravity = 18;
		forces.settings.particle_speed_limit = .2f;
		forces.add_force({ 9, 0, 0 }, false, true);
		forces.advance(pose(0), h);
		assert(std::abs(forces.output[1].x / scale - 27 * h * h) < 1e-5);
		assert(std::abs(forces.max_speed / scale - .2f) < 1e-5f);

		for (float distance : { .04f, .06f }) {
			Chain jump = setup();
			jump.settings.teleport_mode = 1;
			jump.settings.teleport_distance = .05f;
			jump.advance(pose(distance), h);
			assert(std::abs(jump.output[1].x / scale - (distance > .05f ? distance : 0.f)) < 1e-5f);
		}
		for (int steps : { 1, 3 }) {
			Chain c = setup();
			c.settings.movement_smoothing = .5f;
			c.settings.world_linear_speed_limit = 1;
			const float mix_rate = .01f + .99f * .125f;
			const double dt = steps * h;
			c.advance(pose(.3f), dt);
			assert(std::abs(c.output[1].x / scale - (.3 - dt * mix_rate)) < 1e-5);
			c.advance(pose(.3f), dt);
			assert(std::abs(c.output[1].x / scale - (.3 - dt * mix_rate * (2 - mix_rate))) < 1e-5);
		}
		Chain fractional = setup();
		fractional.settings.movement_smoothing = .5f;
		fractional.settings.world_linear_speed_limit = 1;
		fractional.advance(pose(.2f), h * .5);
		assert(fractional.last_steps == 0);
		fractional.advance(pose(.2f), h * .5);
		// The running frame was stationary, even though the last solver
		// pose was .2 away. Do not turn the previous sample into velocity.
		assert(std::abs(fractional.output[1].x / scale - .2f) < 1e-5f);
		fractional.advance(pose(.3f), h * 1.5);
		const double filtered = .01 + .99 * .125;
		assert(std::abs(fractional.output[1].x / scale - (.2 + .1 / 1.5 - filtered * h)) < 1e-5);
		fractional.advance(pose(.3f), h * .5);
		assert(std::abs(fractional.output[1].x / scale - (.3 - filtered * h * (2 - filtered * .5))) < 1e-5);

		Chain local = setup();
		local.settings.local_linear_speed_limit = .1f;
		Input moved = pose(.2f);
		moved.origin = {};
		local.advance(moved, h);
		assert(std::abs(moved.pose[1].x - local.output[1].x - .1 * h) < 1e-5);
	}
}

static void test_contact_feedback() {
	Input input;
	input.pose = { { -1, 0.02f, 0 }, { 1, 0.02f, 0 } };
	ContactShape floor{ ContactShape::PLANE, {}, { 0, 1, 0 }, 0, 0, 1 };
	input.colliders = { floor };
	for (int hz : { 30, 90, 120 }) {
		Chain slide = isolated();
		slide.settings.frequency = hz;
		slide.settings.distance_stiffness = 0;
		slide.settings.friction = 0.4f;
		slide.reset(input);
		slide.add_force({ float(hz), 0, 0 }, true, true);
		slide.advance(input, 1.0 / hz);
		// A tangential impact loses 75% of the dynamic friction factor per step.
		assert(std::abs(slide.get_particles()[1].velocity.x - 0.7f) < 1e-4f);
	}
	Chain carry = isolated();
	carry.settings.friction = 0.4f;
	carry.settings.world_inertia = 0;
	carry.reset(input);
	Input moved = input;
	moved.origin.x = 0.01f;
	for (Vec &v : moved.pose) {
		v.x += 0.01f;
	}
	carry.advance(moved, 1.0 / 90);
	assert(carry.get_particles()[1].sticking == 0);
	Chain edge = isolated();
	edge.settings.edge_collision = true;
	edge.settings.friction = 0.4f;
	input.colliders.push_back({ ContactShape::SPHERE, { 0, 0.02f, -0.05f }, {}, 0.07f, 0, 2 });
	edge.reset(input);
	edge.advance(input, 1.0 / 90);
	Vec normal = edge.get_particles()[1].normal;
	assert(normal.y > 0.3f && normal.z > 0.3f && std::abs(normal.length() - 1) < 1e-5f);
}

static void test_contact_motion() {
	ContactShape old{ ContactShape::CAPSULE, {}, { 0, 1, 0 }, 0.1f, 0.1f, 1 };
	ContactShape current = old;
	current.a.x = 0.1f;
	current.b.x = 0.5f;
	for (float y : { -1.0f, 0.25f, 0.5f, 1.5f }) {
		Vec actual = current.displacement_from(old, { 0.1f, y, 0 });
		assert(std::abs(actual.x - (0.1f + 0.4f * std::clamp(y, 0.0f, 1.0f))) < 1e-6f);
	}
	old.b = old.a;
	assert(current.displacement_from(old, {}).x == 0.1f);
}

static void test_topology() {
	Input input;
	input.pose = { {}, { 0, -1, 0 }, { 1, 0, 0 }, { 1, -1, 0 }, { 0, -2, 0 }, { -1, -1, 0 } };
	const std::vector<int> parents{ -1, 0, -1, 2, 1, 1 };
	const auto build = ClothBuildData::build(input.pose, parents, { { 1, 3 } }, { { 0, 1, 3 }, { 0, 3, 2 } });
	assert(ClothBuildData::build(input.pose, parents, {}, {}, {}, ClothBuildData::ROOT_DEPTH)->depth[3] == 1);
	assert(build && build->baselines.size() == 3 && build->triangles.size() == 2);
	assert(build->depth[1] == 0.5f && build->depth[3] == 0.5f && build->depth[4] == 1 && build->root[3] == 2);
	assert(!ClothBuildData::build(input.pose, parents, { { 1, 0 } }));
	assert(!ClothBuildData::build(input.pose, parents, {}, { { 1, 2, 6 } }));
	assert(!ClothBuildData::build(input.pose, { -1, 1, 0, 0, 1, 1 }));
	assert(!ClothBuildData::build(input.pose, {}));
	Chain net = isolated(), separate = isolated(), control = isolated();
	net.reset(input, build);
	control.reset(input, build);
	separate.reset(input, ClothBuildData::build(input.pose, parents));
	Input moved = input;
	moved.pose[2].x += 0.4f;
	net.advance(moved, 1.0 / 30);
	separate.advance(moved, 1.0 / 30);
	control.advance(input, 1.0 / 30);
	assert(net.output[1].x > 0.001f && std::abs(separate.output[1].x) < 1e-6f);
	assert(control.output[1].x == 0 && net.output[2].x == moved.pose[2].x);
	DepthCurve table;
	for (int i = 0; i < 16; ++i) {
		table.samples[i] = float(i) / 15;
	}
	assert(std::abs(table(0.43f) - 0.43f) < 1e-6f && table(1) == 1 && table(-1) == 0);
}

static void test_rotation() {
	const double h = 1.0 / 90;
	Input initial = fixture(), rotated = fixture(0, 1.57079633f);
	initial.rotations.resize(4);
	const Rotation quarter = Rotation::between({ 0, -1, 0 }, { 1, 0, 0 });
	FixedFrame fixed;
	Input roots;
	roots.rotations = { quarter, {}, quarter.inverse(), {} };
	const std::vector<int> parents{ -1, 0, -1, 2 };
	fixed.sample(roots, parents, { 0, -1, 0 }, true);
	assert(roots.gravity_alignment > 0.99999f);
	const Rotation half_turn = quarter * quarter;
	roots.rotations[0] = half_turn * roots.rotations[0];
	roots.rotations[2] = half_turn * roots.rotations[2];
	fixed.sample(roots, parents, { 0, -1, 0 }, false);
	assert(roots.gravity_alignment < 1e-5f);
	rotated.rotations.assign(4, quarter);
	Chain local = isolated();
	local.settings.local_inertia = 0;
	local.reset(initial);
	local.advance(rotated, h);
	assert((local.output.back() - rotated.pose.back()).length() < 1e-5f);
	rotated.rotations = initial.rotations;
	rotated.world_rotation = quarter;
	Chain limit = isolated();
	limit.settings.world_angular_speed_limit = 90;
	limit.reset(initial);
	limit.advance(rotated, h);
	assert(limit.output.back().x > 0.59f && limit.output.back().y < -0.005f);
	Chain loose = isolated();
	loose.reset(initial);
	loose.advance(rotated, h);
	assert(loose.output.back().x < 0.01f);
	Chain angle = isolated();
	angle.settings.angle_limit = 30;
	angle.reset(initial);
	angle.advance(rotated, h);

	assert(angle.output[1].x > 0.12f);
	Vec parent{ 1, 0, 0 };
	for (int i = 1; i < 4; ++i) {
		Vec edge = (angle.output[i] - angle.output[i - 1]).unit({});
		assert(parent.dot(edge) >= 0.8660f);
		parent = edge;
	}
	Vec y{ 0, 1, 0 }, z{ 0, 0, 1 };
	Rotation flip = Rotation::between(y, y * -1, z);
	assert((flip.apply(y) + y).length() < 1e-5f && flip.v.dot(z) > 0.999f);
	for (float dx : { -0.0003f, 0.0003f }) {
		Vec v{ dx, -1, 0 };
		flip = Rotation::between(y, v, flip.v);
		assert((flip.apply(y) - v).length() < 1e-5f && flip.v.dot(z) > 0.999f);
	}
}

static void test_material_response() {
	Input input = fixture();
	input.normals.assign(4, Vec{ 0, 0, 1 });
	const double h = 1.0 / 90;
	Chain gravity = isolated();
	gravity.settings.gravity = 9;
	gravity.settings.gravity_direction = { 1, 0, 0 };
	gravity.reset(input);
	gravity.advance(input, h);
	assert(gravity.output.back().x > 0.001f);
	Chain spring = isolated();
	spring.settings.spring = true;
	spring.settings.spring_normal_ratio = 0.1f;
	spring.settings.distance_stiffness = 0;
	spring.reset(input);
	spring.add_force({ 0, 0, 400 }, true, true);
	spring.advance(input, h);
	assert(spring.output[0].z > 0 && spring.output[0].z < 0.011f);
	input.colliders.push_back({ ContactShape::PLANE, { 0, -0.62f, 0 }, { 0, 1, 0 }, 0, 0, 123 });
	Chain glide = isolated(), stick = isolated();
	stick.settings.friction = 0.8f;
	for (Chain *item : { &glide, &stick }) {
		item->settings.gravity = 9;
		item->settings.distance_stiffness = 0;
		item->reset(input);
		item->add_force({ 30, 0, 0 }, true, true);
		item->advance(input, h);
		item->advance(input, h);
	}
	assert(stick.output.back().x < glide.output.back().x * 0.8f);
}

static void test_wind_phase() {
	Input pose;
	pose.pose = { { 0, 0, 0 }, { 0, -1, 0 }, { 1, 0, 0 }, { 1, -1, 0 } };
	auto build = ClothBuildData::build(pose.pose, { -1, 0, -1, 2 });
	auto solve = [&](float sync, float blend, float frequency, float movement, float inertia = 0.f) {
		Chain chain;
		auto &settings = chain.settings;
		settings.wind_synchronization = sync;
		settings.wind_blend = blend;
		settings.wind_frequency = frequency;
		settings.motion_wind_strength = movement;
		settings.gravity = 0;
		settings.prediction = false;
		settings.stabilization_time = 0;
		settings.distance_stiffness = 0;
		settings.angle_recovery_stiffness = 0;
		settings.world_inertia = inertia;
		Input input = pose;
		if (!movement) {
			input.wind[0] = { 1, { 0, 0, -7 }, 0.9f, 15 };
		}
		chain.reset(input, build);
		for (int i = 0; i < 14; ++i) {
			if (movement) {
				input.origin.x += 0.01f;
				for (Vec &v : input.pose) {
					v.x += 0.01f;
				}
			}
			chain.advance(input, 1.0 / 90);
		}
		return chain.output;
	};
	auto same = solve(1, 0.7f, 1, 0);
	auto varied = solve(0, 0.7f, 1, 0);
	auto sine = solve(0, 0, 1, 0);
	assert(((same[3] - same[1]) - Vec{ 1, 0, 0 }).length() < 1e-5f);
	assert(((varied[3] - varied[1]) - Vec{ 1, 0, 0 }).length() > 1e-4f);
	assert((sine[1] - varied[1]).length() > 1e-4f);
	assert((sine[1] - solve(0, 0, 0, 0)[1]).length() > 1e-4f);
	assert(std::abs(solve(1, .7f, 1, 3)[1].x - .14f) < 1e-5f);
	// Same carried motion with and without moving wind.
	assert(solve(1, .7f, 1, 3, .5f)[1].x < solve(1, .7f, 1, .001f, .5f)[1].x - 1e-4f);
}
static void test_fold_and_edges() {
	using Data = ClothBuildData;
	Settings settings;
	settings.bending = 0.35f;
	for (int hz : { 30, 60, 90, 120, 150 }) {
		settings.frequency = hz;
		const float expected = 0.35f * (hz < 90 ? std::sqrt(90.f / hz) : 90.f / hz);
		assert(std::abs(settings.bending_power() - expected) < 1e-6f);
	}
	settings.bending = 1;
	settings.frequency = 30;
	assert(settings.bending_power() == 1);
	for (int degrees : { 60, 95, 130, 180 }) {
		float angle = degrees * 0.01745329252f;
		std::vector<Vec> points = { { 0, 1, 0 }, { 0, -std::cos(angle), std::sin(angle) }, { 0, 0, 0 }, { 1, 0, 0 } };
		auto data = Data::build(points, { -1, 0, 0, 2 }, {}, { { 0, 2, 3 }, { 1, 3, 2 } });
		assert(data && data->hinges.size() == size_t(degrees < 120));
		assert(data->volumes.size() == size_t(degrees >= 90 && degrees <= 179));
		if (degrees == 130) {
			Input pose;
			pose.pose = points;
			auto fold = [&](float strength) {
				Chain c;
				c.settings.bending = strength;
				c.settings.prediction = false;
				c.settings.gravity = 0;
				c.settings.stabilization_time = 0;
				c.settings.angle_recovery_stiffness = 0;
				c.settings.distance_stiffness = 0;
				c.reset(pose, data);
				c.add_force({ 0, 0, 50 }, true, true);
				c.advance(pose, 1.0 / 90);
				return std::abs(Data::volume(c.output[0], c.output[1], c.output[2], c.output[3]) - Data::volume(points[0], points[1], points[2], points[3]));
			};
			assert(fold(0) > 1e-6f && fold(1) < fold(0));
		}
	}
	Input pose;
	pose.pose = { { 0, 1, 0 }, { -0.4f, 0, 0 }, { 0, 0, 0 }, { 0.4f, 0, 0 } };
	pose.colliders = { { ContactShape::SPHERE, { -0.2f, 0, 0.04f }, {}, 0.08f, 0, 1 }, { ContactShape::SPHERE, { 0.2f, 0.04f, 0 }, {}, 0.08f, 0, 2 } };
	std::vector<Data::Edge> edges = { { 1, 2 }, { 2, 3 } };
	auto solve = [&]() {
		Chain c;
		c.settings.edge_collision = true;
		c.settings.gravity = 0;
		c.settings.stabilization_time = 0;
		c.settings.prediction = false;
		c.reset(pose, Data::build(pose.pose, { -1, 0, 0, 0 }, edges));
		c.advance(pose, 1.0 / 90);
		return c.output;
	};
	auto first = solve();
	std::reverse(edges.begin(), edges.end());
	auto second = solve();
	assert(first[2].length() > 0.01f && first[0].y == 1);
	for (int i = 0; i < 4; ++i) {
		assert((first[i] - second[i]).length() < 1e-6f);
	}
}

static void test_pin_weights() {
	// Compare a pinned end on a supplied tree against a structural root.
	// Both constrain the same mobile neighbors. Exercise each pass alone.
	using Data = ClothBuildData;
	Input rest;
	rest.pose = { {}, { 0, 1, 0 }, { 1, 1, 0 }, { 1, 0, 0 } };
	for (bool bending : { false, true }) {
		auto solve = [&](bool explicit_pin) {
			Input pose = rest;
			if (explicit_pin) {
				pose.bone_flags = { 0, 0, 0, Input::PIN };
			}
			auto data = Data::build(pose.pose, { -1, 0, 0, explicit_pin ? 0 : -1 }, { { 2, 3 } }, { { 0, 1, 2 }, { 0, 2, 3 } });
			assert(data && data->hinges.size() == 1);
			Chain chain = isolated();
			chain.settings.distance_stiffness = bending ? 0.f : 1.f;
			chain.settings.bending = bending ? 1.f : 0.f;
			chain.reset(pose, data);
			pose.pose[3] = { 1, -.01f, .04f };
			chain.advance(pose, 1.0 / 90);
			return chain.output;
		};
		const auto root = solve(false), pinned = solve(true);
		assert((root[1] - rest.pose[1]).length() + (root[2] - rest.pose[2]).length() > 1e-5f);
		for (int i : { 1, 2 }) {
			assert((root[i] - pinned[i]).length() < 1e-6f);
		}
	}
}

static void test_pin_anchor() {
	Input input;
	input.pose = { { 0, 0, 0 }, { 0, -1, 0 }, { 0, -2, 0 }, { 0, -3, 0 }, { 0, -4, 0 }, { 0, -6, 0 } };
	input.bone_flags = { 0, 0, 0, Input::PIN, 0, 0 };
	Chain chain;
	chain.reset(input);
	const auto &data = chain.get_topology();
	assert(data.edges.size() == 5 && data.root[3] == 3 && data.root[5] == 3);
	assert(data.parent[3] < 0 && data.depth[3] == 0 && data.root_distance[3] == 0);
	assert(std::abs(data.depth[4] - 1.f / 3) < 1e-6f && data.depth[5] == 1);
	assert(data.root_distance[5] == 3 && data.depth[2] == 1);
	assert(data.baselines.size() == 2 && data.baselines[1].front() == 3);
	chain.settings.stabilization_time = 0;
	chain.settings.local_inertia = 1;
	chain.settings.prediction = false;
	input.pose[3].x = 4;
	chain.advance(input, 1.0 / 90);
	assert((chain.output[3] - input.pose[3]).length() < 1e-6f);
}

static void test_fabric() {
	using Data = ClothBuildData;
	std::vector<Vec> bind;
	std::vector<int> parents;
	for (int i = 0; i < 6; ++i) {
		float x = float(i % 3), z = i < 3 ? 0.0f : 0.01f;
		bind.push_back({ x, 0, z });
		bind.push_back({ x, -1, z });
		parents.push_back(-1);
		parents.push_back(i * 2);
	}
	auto grouped = Data::network(bind, parents, Data::AUTOMATIC, { 0, 0, 0, 1, 1, 1 });
	std::vector<uint8_t> flags(bind.size());
	flags[1] = Input::PIN;
	auto pinned = Data::network(bind, parents, Data::AUTOMATIC, { 0, 0, 0, 1, 1, 1 }, flags);
	assert(pinned && grouped && grouped->edges == pinned->edges && grouped->triangles == pinned->triangles);
	assert(pinned->root[1] == 1 && pinned->root[3] == 2);
	assert(grouped && grouped->edges.size() == 22 && grouped->triangles.size() == 8 && !grouped->hinges.empty());
	for (auto edge : grouped->edges) {
		assert((edge[0] < 6) == (edge[1] < 6));
	}
	assert(!Data::network(bind, parents, Data::AUTOMATIC, { 1 }));
	auto open = Data::network(bind, parents, Data::OPEN);
	auto closed = Data::network(bind, parents, Data::LOOP);
	assert(open && closed && closed->edges.size() == open->edges.size() + 4);
	for (auto edge : open->edges) {
		assert(!(edge[0] / 2 == 0 && edge[1] / 2 == 5));
	}
	std::vector<int> order;
	auto quad = Data::surface({ { 0, 0, 0 }, { 1, 0, 0 }, { 0, -1, 0 }, { 1, -1, 0 } }, { { 0, 1, 2 }, { 1, 3, 2 } }, { 0, 1 }, order, 0);
	assert(quad && quad->hinges.size() == 1 && quad->edges.size() == 6);
	for (int i = 2; i < 4; ++i) {
		assert(order[quad->parent[i]] == order[i] - 2);
	}
	assert(!Data::surface(bind, { { 0, 1, 2 }, { 3, 4, 5 } }, { 0 }, order, 0));
	std::vector<int> mapping;
	auto seam = Data::surface({ { 0, 0, 0 }, { 1, 0, 0 }, { 0, -1, 0 }, { 0, -0.99999f, 0 }, { 1, -1, 0 }, { 1, -2, 0 } }, { { 0, 1, 2 }, { 3, 4, 5 } }, { 0 }, order, 0.0001f, &mapping);
	assert(seam && mapping.size() == 6 && mapping[2] == mapping[3] && order.size() == 5);
	Vec p[] = { { 0, 1, 0 }, { 0, -1, 0.6f }, { 0, 0, 0 }, { 1, 0, 0 } };
	Vec g[4];
	float angle = 0, after = 0;
	assert(Data::hinge_angle(p[0], p[1], p[2], p[3], angle, g));
	for (int i = 0; i < 4; ++i) {
		p[i] = p[i] + g[i] * (angle * 0.1f);
	}
	assert(Data::hinge_angle(p[0], p[1], p[2], p[3], after) && std::abs(after) < std::abs(angle));
	assert(!Data::hinge_angle(p[0], p[1], p[2], p[2], after));
}

static void test_proxy_frames() {
	const std::vector<Vec> pose{ { 0, 0, 0 }, { 1, 0, 0 }, { 0, 1, 0 }, { 1, 1, 0 } };
	auto topology = ClothBuildData::build(pose, { -1, 0, 0, 1 }, { { 2, 3 }, { 1, 2 } }, { { 0, 1, 2 }, { 1, 3, 2 } });
	assert(topology);
	ProxyFrames frames;
	Proxy::Mapping m;
	m.index = { 0, 1, 2, 3 };
	m.weight = { 0.55f, 0.25f, 0.15f, 0.05f };
	const Vec point{ 0.28f, 0.35f, 0.21f }, shift{ 2, -1, 0.3f };
	for (auto r : { Rotation{}, Rotation{ { 1, 0, 0 }, 0 }, Rotation{ { 0, 0, 1 }, 0 }, Rotation{ { .35f, -.41f, .22f }, .8f }.unit() }) {
		std::vector<Vec> display;
		for (Vec v : pose) {
			display.push_back(r.apply(v) + shift);
		}
		frames.update(*topology, pose, display);
		Vec mapped = point + frames.map(m, point, pose, display);
		assert((mapped - r.apply(point) - shift).length() < 1e-5f);
	}
	std::vector<Vec> collapsed(4, shift);
	frames.update(*topology, pose, collapsed);
	assert(std::isfinite(frames.map(m, point, pose, collapsed).length()));
}

static void test_reduction_fallback() {
	// A short neck shared by two triangles. Merging vertices 3 and 4
	// disconnects the lower island from its only pin.
	SurfaceInput input;
	input.vertices = { { 0, 2, 0 }, { 0, 1, 0 }, { 1, 1, 0 }, { 0, 0, 0 }, { 0.1f, 0, 0 }, { 0.2f, 0.001f, 0 }, { 0, -1, 0 }, { 1, -1, 0 } };
	input.faces = { { 0, 1, 2 }, { 1, 3, 4 }, { 3, 4, 5 }, { 5, 6, 7 } };
	input.pins = { 0 };
	input.reduction = 0.11f;
	Proxy proxy;
	assert(proxy.build(input));
	assert(proxy.reduction_fallback);
	assert(proxy.order.size() == 8 && proxy.topology->triangles.size() == 4);
	for (int i = 0; i < 8; ++i) {
		assert(proxy.order[proxy.mapping[i].representative] == i);
	}
}

static void test_dense_patch(float degrees) {
	const float angle = degrees * 0.01745329252f;
	const float radius = angle > 0 ? 0.004f / angle : 0;
	float peak = 0;
	Input plane;
	std::vector<ClothBuildData::Triangle> faces;
	std::vector<int> order;
	for (int y = 0; y < 6; y++) {
		for (int x = 0; x < 6; x++) {
			int i = y * 6 + x;
			plane.pose.push_back({ angle > 0 ? radius * std::sin(x * angle) : x * 0.004f,
					-y * 0.004f, radius * (1 - std::cos(x * angle)) });
			if (x < 5 && y < 5) {
				faces.push_back({ i, i + 1, i + 6 });
				faces.push_back({ i + 1, i + 7, i + 6 });
			}
		}
	}
	auto topology = ClothBuildData::surface(plane.pose, faces, { 0, 1, 2, 3, 4, 5 }, order, 0);
	assert(topology);
	Input sorted;
	for (int i : order) {
		sorted.pose.push_back(plane.pose[i]);
	}
	Chain chain;
	chain.settings.stabilization_time = 0;
	chain.settings.gravity = 0;
	chain.settings.prediction = false;
	chain.reset(sorted, topology);
	std::vector<SimulationPiece> parts(1);
	auto &piece = parts.front();
	piece.chain = &chain;
	piece.input = &sorted;
	piece.self_collision = true;
	piece.delta = 1.0 / 90;
	for (int frame = 0; frame < 12; frame++) {
		SimulationGroup::advance(parts);
		assert(piece.stats.candidates > 0);
		for (size_t i = 0; i < order.size(); i++) {
			peak = std::max(peak, (chain.output[i] - sorted.pose[i]).length());
		}
	}
	printf("dense patch %g degrees peak %.9g m\n", degrees, peak);
	assert(peak < 1e-6f && piece.stats.point_face == 0);
	assert(std::abs(piece.stats.grid_cell_size - 0.03f) < 1e-5f);
	if (degrees == 0) {
		// Move the top row toward the second row. A blanket tangent
		// rejection would also discard contacts under compression.
		for (int i = 0; i < 6; ++i) {
			sorted.pose[i].y -= 0.002f;
		}
		SimulationGroup::advance(parts);
		assert(piece.stats.edge_edge > 0 && piece.stats.peak > 1e-5f);
	}
}
static void test_surface_contacts() {
	constexpr double dt = 1.0 / 90;
	Input sheet;
	sheet.pose = { { -1, -1, 0 }, { 1, -1, 0 }, { 0, 1, 0 } };
	const auto tri = ClothBuildData::build(sheet.pose, { -1, -1, -1 }, { { 0, 1 }, { 1, 2 }, { 2, 0 } }, { { 0, 1, 2 } });
	auto make = [](const Input &in, const std::shared_ptr<const ClothBuildData> &mesh) {
		Chain chain;
		chain.settings.stabilization_time = 0;
		chain.settings.gravity = 0;
		chain.settings.local_inertia = 0;
		chain.settings.prediction = false;
		chain.reset(in, mesh);
		return chain;
	};
	// M7.6: a narrow tip has to miss, a wide tip must survive broad-phase
	// culling and reach its interpolated separation. Flags survive reset.
	for (float scale : { 0.5f, 1.f, 2.f }) {
		for (int variant : { 0, 1, 2, 3 }) {
			Input moving;
			moving.pose = { { -0.3f, 0, .013f * scale }, { 0, 0, .013f * scale } };
			moving.bone_flags = { 0, uint8_t(variant == 2 ? Input::PIN : variant == 3 ? Input::NO_CONTACT
																					  : 0) };
			Chain a = make(moving, {}), b = make(sheet, tri);
			a.settings.variable_thickness = variant != 0;
			auto &samples = a.settings.surface_thickness_curve.samples;
			for (size_t k = 0; k < samples.size(); ++k) {
				samples[k] = 1 + 2.f * k / (samples.size() - 1);
			}
			std::vector<SimulationPiece> pair(2);
			pair[0].chain = &a;
			pair[0].input = &moving;
			pair[0].partner = 1;
			pair[1].chain = &b;
			pair[1].input = &sheet;
			for (auto &piece : pair) {
				piece.delta = dt;
				piece.thickness *= scale;
			}
			SimulationGroup::advance(pair);
			assert(std::abs(a.output[1].z - (variant == 1 ? .020f : .013f) * scale) < .00002f);
			assert((pair[0].stats.point_face > 0) == (variant == 1));
		}
	}
	// Disconnected, co-oriented panels can collide along their borders.
	// Vary both absolute scale and thickness, including negative cells.
	for (float radius : { 0.001f, 0.05f }) {
		Input panels;
		panels.pose = { { -6, 0, 0 }, { -0.5f, -3, 0 }, { -0.5f, 3, 0 },
			{ 6, 0, 0 }, { 0.5f, 3, 0 }, { 0.5f, -3, 0 } };
		for (Vec &v : panels.pose) {
			v = v * radius;
		}
		auto mesh = ClothBuildData::build(panels.pose, { -1, 0, 0, -1, 3, 3 }, {}, { { 0, 1, 2 }, { 3, 4, 5 } });
		Chain layers = make(panels, mesh);
		std::vector<SimulationPiece> group(1);
		auto &piece = group[0];
		piece.input = &panels;
		piece.chain = &layers;
		piece.delta = dt;
		piece.thickness = radius;
		piece.self_collision = true;
		SimulationGroup::advance(group);
		const auto &stats = piece.stats;
		printf("grid radius %g cell %g contacts %lld\n", radius, stats.grid_cell_size, static_cast<long long>(stats.edge_edge));
		assert(stats.grid_cell_size >= 6 * radius && stats.grid_cell_size <= 20 * radius);
		assert(stats.oversized == 0 && stats.edge_edge > 0);
		assert(layers.output[1].x < panels.pose[1].x && layers.output[5].x > panels.pose[5].x);
	}
	for (float z : { 0.002f, 0.04f }) {
		Input moving;
		moving.pose = { { -0.3f, 0, z }, { 0, 0, z } };
		Chain a = make(moving, {}), b = make(sheet, tri);
		if (z > 0.01f) {
			for (Vec &v : moving.pose) {
				v.z = -z;
			}
		}
		std::vector<SimulationPiece> parts(2);
		parts[0].chain = &a;
		parts[0].input = &moving;
		parts[0].partner = 1;
		parts[1].chain = &b;
		parts[1].input = &sheet;
		for (auto &part : parts) {
			part.delta = dt;
		}
		SimulationGroup::advance(parts);
		assert(parts[0].stats.point_face > 0 && a.output[1].z > 0.00999f);
		assert((b.output[2] - sheet.pose[2]).length() == 0);
	}
	// Neither endpoint is within contact distance. An edge already
	// piercing a face must be found by the distinct intersection pass.
	Input needle;
	needle.pose = { { 0, 0, -0.05f }, { 0, 0, 0.03f } };
	Chain a = make(needle, {}), b = make(sheet, tri);
	std::vector<SimulationPiece> parts(2);
	parts[0].chain = &a;
	parts[0].input = &needle;
	parts[0].partner = 1;
	parts[1].chain = &b;
	parts[1].input = &sheet;
	for (auto &part : parts) {
		part.delta = dt;
	}
	SimulationGroup::advance(parts);
	assert(parts[0].stats.intersections > 0 && a.output[1].z < 0);
	needle.pose[1].z = 0.005f;
	a = make(needle, {});
	parts[0].capacity = 1;
	SimulationGroup::advance(parts);
	assert(parts[0].stats.point_face == 0);
	assert(parts[0].stats.broadphase_builds > 1);
	assert(parts[0].stats.intersections > 0 && a.output[1].z <= -0.00999f);
	parts[0].capacity = 65536;
	// A second, fixed point rests against the moving side of the pierced
	// face. Marking all face vertices loses the only movable contact side.
	for (bool mutual : { false, true }) {
		for (int limit : { 1, 65536 }) {
			Input pins;
			pins.pose = { { 0, 0, -0.05f }, { 0, 0, 0.03f }, { 0.3f, -0.3f, -0.004f } };
			Input flap;
			flap.pose = { sheet.pose[2], sheet.pose[0], sheet.pose[1] };
			Chain face = make(flap, ClothBuildData::build(flap.pose, { -1, 0, 0 }, { { 1, 2 } }, { { 0, 1, 2 } }));
			Chain spike = make(pins, ClothBuildData::build(pins.pose, { -1, 0, -1 }));
			std::vector<SimulationPiece> pair(2);
			pair[0].chain = &face;
			pair[0].input = &flap;
			pair[0].partner = 1;
			pair[0].two_way = mutual;
			pair[0].capacity = limit;
			pair[1].chain = &spike;
			pair[1].input = &pins;
			pair[0].delta = pair[1].delta = dt;
			SimulationGroup::advance(pair);
			const float gap = 0.25f * (face.output[1].z + face.output[2].z) - spike.output[1].z;
			printf("gap %g bias %g ", gap, face.output[2].z - face.output[1].z);
			printf("pierced face mutual %d capacity %d contacts %lld\n", int(mutual), limit, static_cast<long long>(pair[0].stats.point_face));
			assert(pair[0].stats.intersections > 0 && pair[0].stats.point_face > 0);
			// The off-center third point must shift the right corner more;
			// the repaired edge retains the requested gap in both directions.
			assert(gap > 0.0099f && gap < 0.0101f);
			assert(face.output[2].z - face.output[1].z > 0.001f);
			assert((spike.output[2] - pins.pose[2]).length() == 0);
		}
	}
	// A partner with no step left still supplies its last surface. Its
	// velocity and position must not receive any of the correction.
	for (bool stopped : { false, true }) {
		Input moving;
		moving.pose = { { -0.3f, 0, 0.02f }, { 0, 0, 0.02f } };
		a = make(moving, {});
		b = make(sheet, ClothBuildData::build(sheet.pose, { -1, 0, 0 }, { { 1, 2 } }, { { 0, 1, 2 } }));
		b.settings.time_scale = stopped ? 0.f : 1.f;
		b.settings.max_steps = 1;
		Chain control = b;
		control.advance(sheet, 2 * dt);
		parts[0].input = &moving;
		parts[0].two_way = true;
		parts[0].delta = parts[1].delta = 2 * dt;
		for (auto &point : moving.pose) {
			point.z = 0.004f;
		}
		SimulationGroup::advance(parts);
		assert(a.last_steps == 2 && b.last_steps == (stopped ? 0 : 1));
		assert(parts[0].stats.point_face > 0 && a.output[1].z >= 0.00999f);
		for (int k = 0; k < 3; ++k) {
			assert((b.output[k] - control.output[k]).length() == 0);
			assert((b.get_particles()[k].velocity - control.get_particles()[k].velocity).length() == 0);
		}
	}
	parts[0].delta = parts[1].delta = dt;
	for (bool mutual : { false, true }) {
		Input first, second;
		first.pose = { { -100, 0, 0.001f }, { 100, 0, 0.001f } };
		second.pose = { { 0, -1, 0 }, { 0, 1, 0 } };
		a = make(first, {});
		b = make(second, {});
		parts[0].input = &first;
		parts[1].input = &second;
		parts[0].two_way = mutual;
		SimulationGroup::advance(parts);
		assert(parts[0].stats.oversized > 0 && parts[0].stats.edge_edge > 0);
		assert(parts[0].stats.grid_cell_size < 7.f && parts[0].stats.grid_cell_size >= 5.99f);
		assert(parts[0].stats.source_grid_cell_size > 599.f);
		assert(a.output[1].z > 0.001f);
		assert(mutual ? b.output[1].z < 0 : b.output[1].z == 0);
	}
	// From the fold replay: the supporting lines change side, but
	// these near-parallel edges remain 28 mm apart in Y throughout.
	Input hem, lining;
	hem.pose = { { 0, -0.022f, 0.014034f }, { 0.0755f, -0.022f, 0.014034f } };
	lining.pose = { { 0, 0.006f, 0 }, { 0.105f, 0.006f, 0 } };
	a = make(hem, {});
	b = make(lining, {});
	a.settings.distance_stiffness = 0;
	a.settings.angle_recovery_stiffness = 0;
	hem.pose = { { 0, -0.022f, 0.010033f }, { 0.075425f, -0.021937f, 0.010007f } };
	parts[0].input = &hem;
	parts[1].input = &lining;
	parts[0].measure_residual = true;
	SimulationGroup::advance(parts);
	assert(parts[0].stats.candidates > 0 && parts[0].stats.edge_edge == 0 && parts[0].stats.residual == 0);
	// Points that share an edge with a triangle are not self contacts.
	Chain local = make(sheet, ClothBuildData::build(sheet.pose, { -1, 0, 0 }, { { 1, 2 } }, { { 0, 1, 2 } }));
	parts.resize(1);
	parts[0].partner = -1;
	parts[0].chain = &local;
	parts[0].input = &sheet;
	parts[0].self_collision = true;
	SimulationGroup::advance(parts);
	assert(parts[0].stats.candidates == 0);
}

int main(int argc, char **argv) {
	test_proxy_frames();
	test_surface_contacts();
	for (float degrees : { 0.f, 1.f, 2.f, 5.f }) {
		test_dense_patch(degrees);
	}
	test_reduction_fallback();
	if (argc == 3) {
		replay(argv[1]);
		replay_spatial(argv[2]);
	} else if (argc != 1) {
		std::fputs("Expected either no arguments or two trajectory files.\n", stderr);
		return 1;
	}
	test_topology();
	test_pin_weights();
	test_pin_anchor();
	test_fabric();
	test_fold_and_edges();
	test_wind_phase();
	test_audit_contacts();
	test_surface_depth();
	test_inertia_controls();
	test_motion_and_edge_history();
	test_contact_and_fixed_frame();
	test_spring_contact_shell();
	test_angle_snapshot();
	test_carried_spin();
	test_sliding_edge();
	test_frame_motion();
	test_contact_feedback();
	test_contact_motion();
	test_distance_types();
	test_rotation();
	test_material_response();
	test_forces();
	test_constraints();
	for (int fps : { 30, 60, 90, 120 }) {
		Chain chain;
		int ticks = 0;
		for (int i = 0; i < fps; ++i) {
			chain.advance(fixture(), 1.0 / fps);
			const int scheduled = (i + 1) * 90 / fps - i * 90 / fps;
			assert(chain.last_steps == scheduled);
			ticks += chain.last_steps;
		}
		assert(ticks == 90);
		chain.advance(fixture(), 1.0);
		assert(chain.last_steps == 3 && chain.discarded_time > 0.96);
		chain.advance(fixture(), 0);
		assert(chain.last_steps == 0);
	}
	Chain chain;
	chain.settings.blend_weight = 0.8f;
	chain.settings.distance_weight = 0.5f;
	chain.settings.stabilization_time = 2.0f / 90;
	chain.settings.prediction = false;
	chain.settings.distance_stiffness = 0;
	chain.settings.angle_recovery_stiffness = 0;
	chain.settings.gravity = 0;
	chain.reset(fixture());
	chain.add_force({ 81, 0, 0 }, true, true);
	chain.advance(fixture(), 1.0 / 90);
	assert(std::abs(chain.effective_weight - 0.2f) < 1e-6f);
	// 81 m/s^2 for a single step produces 1 cm before blending, 2 mm after.
	assert(std::abs(chain.output.back().x - 0.002f) < 1e-6f);
	chain.reset(fixture());
	chain.teleport({}, { 12, 0, 0 });
	chain.advance(fixture(12), 1.0 / 90);
	assert(std::abs(chain.output.back().x - 12) < 1e-5f);
	ContactShape sphere{ ContactShape::SPHERE, {}, {}, 0.2f, 0 };
	ContactShape capsule{ ContactShape::CAPSULE, {}, { 0, 1, 0 }, 0.2f, 0.1f };
	ContactShape plane{ ContactShape::PLANE, {}, { 0, 1, 0 }, 0, 0 };
	assert(std::abs(sphere.correction({}, 0.02f).length() - 0.22f) < 1e-6f);
	assert(plane.correction({ 0, -1, 0 }, 0.02f).y > 1);
	assert(capsule.correction({ 0.15f, 0.1f, 0 }, 0).length() > 0);
	assert(capsule.correction({ 0.15f, 0.9f, 0 }, 0).length() == 0);
	capsule.b = {};
	assert(capsule.correction({}, 0).length() == 0.2f);
	std::puts("chain tests passed");
}
