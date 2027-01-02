/**************************************************************************/
/*  fabric.cpp                                                            */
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

bool ClothBuildData::hinge_angle(Vec a, Vec b, Vec c, Vec d, float &angle, Vec *gradient) {
	const Vec edge = d - c;
	const float length = edge.length();
	const Vec n = (c - a).cross(d - a), m = (d - b).cross(c - b);
	const float nn = n.dot(n), mm = m.dot(m);
	if (length < 1e-7f || nn < 1e-18f || mm < 1e-18f) {
		return false;
	}
	angle = std::atan2(n.cross(m).dot(edge) / length, n.dot(m));
	if (gradient) {
		gradient[0] = n * (length / nn);
		gradient[1] = m * (length / mm);
		gradient[2] = n * ((a - d).dot(edge) / (length * nn)) + m * ((b - d).dot(edge) / (length * mm));
		gradient[3] = n * ((c - a).dot(edge) / (length * nn)) + m * ((c - b).dot(edge) / (length * mm));
	}
	return true;
}

float ClothBuildData::volume(Vec a, Vec b, Vec c, Vec d, Vec *gradient) {
	if (gradient) {
		// Gradients are for the scalar triple product.
		gradient[0] = (b - c).cross(d - c);
		gradient[1] = (c - a).cross(d - a);
		gradient[2] = (a - b).cross(d - b);
		gradient[3] = (b - a).cross(c - a);
	}
	return (b - a).cross(c - a).dot(d - a) / 6.0f;
}

void Chain::bend() {
	const float stiffness = settings.bending_power();
	if (stiffness <= 0 || (topology->hinges.empty() && topology->volumes.empty())) {
		return;
	}
	bend_delta.assign(particles.size(), Vec{});
	bend_count.assign(particles.size(), 0);
	auto accumulate = [&](int a, int b, int c, int d, float rest, bool volume) {
		const int ids[] = { a, b, c, d };
		Vec g[4];
		const Vec pa = particles[a].pos, pb = particles[b].pos, pc = particles[c].pos, pd = particles[d].pos;
		float error;
		if (volume) {
			error = rest - ClothBuildData::volume(pa, pb, pc, pd, g);
		} else {
			float angle;
			if (!ClothBuildData::hinge_angle(pa, pb, pc, pd, angle, g)) {
				return;
			}
			// Both angles are in [-pi, pi], so a single wrap is sufficient.
			error = angle - rest;
			if (error > 3.141592654f) {
				error -= 6.283185307f;
			} else if (error < -3.141592654f) {
				error += 6.283185307f;
			}
		}
		float denom = 0, weights[4];
		for (int j = 0; j < 4; ++j) {
			int i = ids[j];
			weights[j] = (particles[i].pinned || topology->parent[i] < 0) ? 0.01f : inverse_mass[i];
			denom += weights[j] * g[j].dot(g[j]);
		}
		if (denom < (volume ? 1e-9f : 1e-10f)) {
			return;
		}
		const float scale = error * stiffness / denom;
		for (int j = 0; j < 4; ++j) {
			int i = ids[j];
			bend_delta[i] = bend_delta[i] + g[j] * (scale * weights[j]);
			++bend_count[i];
		}
	};
	for (const auto &h : topology->hinges) {
		accumulate(h.a, h.b, h.c, h.d, base.reflected_surface ? -h.angle : h.angle, false);
	}
	for (const auto &v : topology->volumes) {
		accumulate(v.a, v.b, v.c, v.d, (base.reflected_surface ? -v.rest : v.rest) * scale_ratio * scale_ratio * scale_ratio, true);
	}
	for (int i = 0; i < int(particles.size()); ++i) {
		if (bend_count[i] && !particles[i].pinned && topology->parent[i] >= 0) {
			correct(i, bend_delta[i] * (1.0f / bend_count[i]), 0);
		}
	}
}

static float segment_fraction(Vec a, Vec edge, const ContactShape &shape) {
	const Vec q = shape.a - a;
	const float l = edge.dot(edge);
	if (shape.kind == ContactShape::SPHERE) {
		return std::clamp(edge.dot(q) / l, 0.0f, 1.0f);
	}
	// Project the capsule axis onto the edge. The signed gap to the
	// linearly tapered envelope is convex, including at either end cap.
	const Vec axis = shape.b - shape.a;
	const float slope = shape.end_radius - shape.radius;
	auto fraction = [&](float u) { return std::clamp((q + axis * u).dot(edge) / l, 0.0f, 1.0f); };
	float lo = 0, hi = 1;
	for (int i = 0; i < 15; ++i) {
		float u = (lo + hi) * 0.5f;
		Vec gap = q + axis * u - edge * fraction(u);
		if (gap.dot(axis) < slope * gap.length()) {
			lo = u;
		} else {
			hi = u;
		}
	}
	return fraction((lo + hi) * 0.5f);
}

void Chain::edge_contacts() {
	if (settings.spring || !settings.edge_collision || base.colliders.empty()) {
		return;
	}
	adjustments.assign(particles.size(), EdgeAdjustment{});
	for (const auto &link : topology->edges) {
		Particle &a = particles[link[0]], &b = particles[link[1]];
		if (a.no_contact || b.no_contact) {
			continue;
		}
		const bool free_a = !a.pinned && topology->parent[link[0]] >= 0, free_b = !b.pinned && topology->parent[link[1]] >= 0;
		if (!free_a && !free_b) {
			continue;
		}
		// Average simultaneous collider projections on each edge first.
		const float ra = scale_ratio * settings.particle_radius * settings.particle_radius_curve(a.depth);
		const float rb = scale_ratio * settings.particle_radius * settings.particle_radius_curve(b.depth);
		Vec displacements[2], normal, velocity;
		int hits = 0;
		for (size_t k = 0; k < base.colliders.size(); ++k) {
			const auto &shape = base.colliders[k];
			const Vec edge = b.pos - a.pos;
			if (shape.kind == ContactShape::PLANE || edge.dot(edge) < 1e-12f || contact_boxes[k].outside(a.pos, b.pos, 2 * std::max(ra, rb))) {
				continue; // Point projection already handles the linear half-space.
			}
			const auto radius_at = [&](float u) {
				return (1 - u) * ra + u * rb;
			};
			float t = segment_fraction(a.pos, edge, contact_before[k]);
			Vec point = a.pos + edge * t;
			float margin = radius_at(t);
			Vec delta = moving_contact(shape, contact_before[k], point, margin);
			if (delta.dot(delta) <= 0) {
				// Only the sweep uses the old support. Sliding along the edge can
				// change both the closest point and its interpolated radius.
				t = segment_fraction(a.pos, edge, shape);
				point = a.pos + edge * t;
				margin = radius_at(t);
				delta = shape.correction(point, margin);
			}
			const bool penetrating = delta.dot(delta) > 0;
			if (!penetrating) {
				const float shell = (ra + rb) * .5f;
				Vec near_push = shape.correction(point, margin + shell);
				if (near_push.dot(near_push) <= 0) {
					continue;
				}
				for (int j = 0; j < 2; ++j) {
					if (particles[link[j]].pinned || topology->parent[link[j]] < 0) {
						continue;
					}
					auto &p = particles[link[j]];
					p.normal = p.normal + near_push.unit({});
					p.surface_velocity = p.surface_velocity + shape.displacement_from(contact_before[k], point) * float(settings.frequency);
					++p.contact_count;
					p.contact = std::max(p.contact, std::min(1.f, near_push.length() / std::max(shell, 1e-7f)));
				}
				continue;
			}
			// At exact coincidence use a direction perpendicular to the edge.
			Vec dir = edge.unit({});
			if (std::abs(delta.unit({}).dot(dir)) > 0.9999f && t > 0 && t < 1) {
				Vec perpendicular = dir.cross(std::abs(dir.x) < 0.9f ? Vec{ 1, 0, 0 } : Vec{ 0, 1, 0 }).unit({});
				delta = perpendicular * delta.length();
			}
			float w[2] = { free_a ? 1 - t : 0, free_b ? t : 0 };
			// Include the fixed endpoint in the denominator to avoid unbounded leverage.
			const float denom = (1 - t) * (1 - t) + t * t;
			for (int j = 0; j < 2; ++j) {
				displacements[j] = displacements[j] + delta * (w[j] / denom);
			}
			normal = normal + delta.unit({});
			velocity = velocity + shape.displacement_from(contact_before[k], point) * float(settings.frequency);
			++hits;
		}
		if (!hits) {
			continue;
		}
		const float inv = 1.0f / hits;
		const float agreement = std::min(1.0f, normal.length() * inv);
		if (agreement <= 1e-6f) {
			continue;
		}
		for (int j = 0; j < 2; ++j) {
			if (particles[link[j]].pinned || topology->parent[link[j]] < 0 || displacements[j].dot(displacements[j]) == 0) {
				continue;
			}
			auto &sum = adjustments[link[j]];
			sum.delta = sum.delta + displacements[j] * (inv * agreement);
			sum.normal = sum.normal + normal.unit({});
			sum.velocity = sum.velocity + velocity * inv;
			++sum.count;
		}
	}
	// All edge tests read the same positions, then commit one mean per vertex.
	for (int i = 0; i < int(adjustments.size()); ++i) {
		const auto &sum = adjustments[i];
		if (!sum.count) {
			continue;
		}
		const float factor = 1.0f / sum.count;
		const Vec shift = sum.delta * factor;
		auto &deepest = particles[i].deepest_contact;
		if (shift.dot(shift) > deepest.dot(deepest)) {
			deepest = shift;
		}
		correct(i, shift, settings.spring ? 1.f : 0.f);
		{
			auto &p = particles[i];
			p.normal = p.normal + sum.normal;
			p.surface_velocity = p.surface_velocity + sum.velocity;
			p.contact_count += sum.count;
			p.contact = 1.f;
		}
	}
}
} // namespace cloth_sim
