/**************************************************************************/
/*  rotation.cpp                                                          */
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
void FixedFrame::sample(Input &input, const std::vector<int> &parents, Vec gravity, bool reset) {
	if (reset) {
		local_gravity = input.world_rotation.inverse().apply(gravity);
		roots.clear();
		inverse_bind.clear();
		if (input.rotations.size() == parents.size()) {
			std::vector<bool> seen(parents.size());
			for (size_t i = 0; i < parents.size(); ++i) {
				const int parent = parents[i];
				if (parent >= 0 && !input.is_pin(i) && (parents[parent] < 0 || input.is_pin(parent)) && !seen[parent]) {
					seen[parent] = true;
					roots.push_back(parent);
					inverse_bind.push_back(input.rotations[parent].inverse());
				}
			}
		}
	}
	Vec up, forward;
	for (size_t k = 0; k < roots.size(); ++k) {
		Rotation relative = input.rotations[roots[k]] * inverse_bind[k];
		up = up + relative.apply({ 0, 1, 0 });
		forward = forward + relative.apply({ 0, 0, 1 });
	}
	up = up.unit({ 0, 1, 0 });
	Vec right = up.cross(forward).unit({});
	Rotation center = Rotation::between({ 0, 1, 0 }, up);
	if (right.dot(right) > 0) {
		const Vec x = center.apply({ 1, 0, 0 });
		const float half = 0.5f * std::atan2(up.dot(x.cross(right)), x.dot(right));
		center = Rotation{ up * std::sin(half), std::cos(half) } * center;
	}
	input.fixed_rotation = center;
	const Vec direction = input.world_rotation.apply(center.apply(local_gravity));
	input.gravity_alignment = std::clamp(0.5f + 0.5f * direction.dot(gravity), 0.f, 1.f);
}

float DepthCurve::operator()(float depth) const {
	const float t = std::clamp(depth, 0.0f, 1.0f) * 15;
	const int i = std::min(14, int(t));
	return samples[i] + (samples[i + 1] - samples[i]) * (t - i);
}

Rotation Rotation::unit() const {
	float length = std::sqrt(v.dot(v) + w * w);
	return length > 1e-7f ? Rotation{ v * (1 / length), w / length } : Rotation{};
}

Rotation Rotation::operator*(Rotation b) const {
	return Rotation{ v * b.w + b.v * w + v.cross(b.v), w * b.w - v.dot(b.v) }.unit();
}

Vec Rotation::apply(Vec p) const {
	Vec t = v.cross(p) * 2;
	return p + t * w + v.cross(t);
}

Rotation Rotation::fraction(float t) const {
	if (t <= 0) {
		return {};
	}
	if (t >= 1) {
		return *this;
	}
	float len = v.length();
	if (len < 1e-7f) {
		return {};
	}
	float angle = std::atan2(len, std::abs(w)) * t;
	return { v * ((w < 0 ? -1 : 1) * std::sin(angle) / len), std::cos(angle) };
}

Rotation Rotation::between(Vec a, Vec b, Vec axis_hint) {
	a = a.unit({});
	b = b.unit({});
	float dot = std::clamp(a.dot(b), -1.0f, 1.0f);
	if (dot < -0.999999f) {
		Vec side = std::abs(a.x) < 0.9f ? Vec{ 1, 0, 0 } : Vec{ 0, 1, 0 };
		Vec axis = (axis_hint - a * axis_hint.dot(a)).unit(a.cross(side).unit({}));
		// Follow the previous transverse axis, then correct the small residual arc.
		return Rotation{ (a * -1).cross(b), 1 - dot }.unit() * Rotation{ axis, 0 };
	}
	return Rotation{ a.cross(b), 1 + dot }.unit();
}
} // namespace cloth_sim
