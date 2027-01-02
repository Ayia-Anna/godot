/**************************************************************************/
/*  simulation_group.cpp                                                  */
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

#include "simulation_group.h"

#include <algorithm>
#include <chrono>
#include <map>

namespace cloth_sim {
namespace {
enum Kind { POINT_FACE,
	EDGE_EDGE,
	EDGE_FACE };
struct Vertex {
	Vec pos, old, correction;
	float inverse = 0;
	int count = 0;
	bool puncture = false;
	Vec surface_normal;
	float radius = 0;
	bool excluded = false;
};
struct Body {
	const ClothBuildData *mesh = nullptr;
	std::vector<Vertex> vertices;
	bool variable = false;
};
struct Pair {
	int a, b;
	bool move_a, move_b;
};
struct Candidate {
	Kind kind;
	int a, b;
	int index[5];
	bool move_a, move_b;
};
struct Contact {
	Vec normal;
	float depth = 0;
	float gradient[5] = {};
};
struct Bounds {
	Vec lo, hi;
	void add(Vec p) {
		lo = { std::min(p.x, lo.x), std::min(p.y, lo.y), std::min(p.z, lo.z) };
		hi = { std::max(p.x, hi.x), std::max(p.y, hi.y), std::max(p.z, hi.z) };
	}
	bool overlaps(const Bounds &b) const {
		return hi.x >= b.lo.x && hi.y >= b.lo.y && hi.z >= b.lo.z && lo.x <= b.hi.x && lo.y <= b.hi.y && lo.z <= b.hi.z;
	}
};
struct Primitive {
	int ids[3] = { -1, -1, -1 };
	Bounds box;
	bool movable = false, excluded = false;
};
void primitives(const Body &body, int arity, float thickness, std::vector<Primitive> &result) {
	const auto &mesh = *body.mesh;
	const auto &edges = mesh.triangles.empty() ? mesh.edges : mesh.surface_edges;
	size_t count = arity == 1 ? body.vertices.size() : (arity == 2 ? edges.size() : mesh.triangles.size());
	result.resize(count);

	for (size_t i = 0; i < count; ++i) {
		auto &p = result[i];
		p.movable = false;
		p.excluded = false;
		float extent = body.variable ? 0.f : thickness;
		for (int k = 0; k < arity; ++k) {
			int idx = arity == 1 ? int(i) : (arity == 2 ? edges[i][k] : mesh.triangles[i][k]);
			p.ids[k] = idx;
			const auto &v = body.vertices[idx];
			p.movable |= v.inverse > 0;
			p.excluded |= v.excluded;
			if (body.variable) {
				extent = std::max(extent, v.radius);
			}
			if (k == 0) {
				p.box = { v.pos, v.pos };
			}
			p.box.add(v.old);
			p.box.add(v.pos);
		}
		Vec margin{ extent, extent, extent };
		p.box.lo = p.box.lo - margin;
		p.box.hi = p.box.hi + margin;
	}
}

// The broad phase indexes swept boxes, not just primitive centers. Very
// long edges take a sorted scan instead of filling millions of cells.
struct Grid {
	using Cell = std::array<int, 3>;
	// Flat buckets and contiguous links. Full cell coordinates disambiguate
	// hash collisions. Hit order is sorted before contact generation.
	struct Entry {
		Cell cell;
		int id, next;
	};
	std::vector<int> heads;
	std::vector<Entry> entries;
	double cell_size = 0;
	size_t bucket(const Cell &cell) const {
		return ((uint32_t(cell[0]) * 73856093u) ^ (uint32_t(cell[1]) * 19349663u) ^ (uint32_t(cell[2]) * 83492791u)) & (heads.size() - 1);
	}
	void build(const std::vector<Primitive> &items, float width) {
		cell_size = width;
		size_t size = 16;
		while (size < items.size() * 4) {
			size *= 2;
		}
		heads.assign(size, -1);
		entries.clear();
		large.clear();
		for (int j = 0; j < int(items.size()); ++j) {
			if (!visit(items[j].box, [&](const Cell &c) {
					int &head = heads[bucket(c)];
					entries.push_back({ c, j, head });
					head = int(entries.size() - 1);
				})) {
				large.push_back(j);
			}
		}
	}
	template <class F>
	void query(const Cell &c, F fn) const {
		for (int i = heads[bucket(c)]; i != -1; i = entries[i].next) {
			if (entries[i].cell == c) {
				fn(entries[i].id);
			}
		}
	}
	std::vector<int> large;
	template <class F>
	bool visit(const Bounds &box, F fn) const {
		auto index = [&](float x) { return int(std::clamp(std::floor(double(x) / cell_size), -1e9, 1e9)); };
		Cell lo{ index(box.lo.x), index(box.lo.y), index(box.lo.z) };
		Cell hi{ index(box.hi.x), index(box.hi.y), index(box.hi.z) };
		// Bound skinny sweeps too. A scan never drops a contact.
		if (std::max({ hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2] }) >= 32 ||
				double(hi[0] - lo[0] + 1) * (hi[1] - lo[1] + 1) * (hi[2] - lo[2] + 1) > 512) {
			return false;
		}
		for (int x = lo[0]; x <= hi[0]; ++x) {
			for (int y = lo[1]; y <= hi[1]; ++y) {
				for (int z = lo[2]; z <= hi[2]; ++z) {
					fn(Cell{ x, y, z });
				}
			}
		}
		return true;
	}
};
bool adjacent(const ClothBuildData &mesh, const Primitive &a, const Primitive &b) {
	for (int i : a.ids) {
		if (i < 0) {
			break;
		}
		for (int j : b.ids) {
			if (j < 0) {
				break;
			}
			if (i == j) {
				return true;
			}
			for (size_t k = mesh.neighbor_offsets[i]; k < mesh.neighbor_offsets[i + 1]; ++k) {
				if (mesh.neighbor_links[k].other == j) {
					return true;
				}
			}
		}
	}
	return false;
}

// Allocate once for the group and reuse across types, pairs and substeps.
// The extra two radii bound solver movement. Refit if a correction escapes.
struct BroadPhase {
	std::vector<Primitive> items[3];
	Grid grids[2];
	bool ready[2] = {};
	float radius = 0;
	float cell_size = 0;
	std::vector<float> spans;
	void build(const Body &body, float r) {
		radius = r;
		for (int i = 0; i < 3; ++i) {
			primitives(body, i + 1, 3 * r, items[i]);
		}
		// The grid
		// indexes every overlapped cell, so a median bounds the influence
		// of long outliers without shrinking any primitive or query box.
		const float padding = 6 * r;
		spans.clear();
		spans.reserve(items[1].size());
		for (const auto &edge : items[1]) {
			const Vec size = edge.box.hi - edge.box.lo;
			spans.push_back(std::max({ size.x, size.y, size.z }) - padding);
		}
		cell_size = std::max(padding, 1e-6f);
		if (!spans.empty()) {
			auto middle = spans.begin() + (spans.size() - 1) / 2;
			std::nth_element(spans.begin(), middle, spans.end());
			cell_size = std::max(cell_size, 3 * *middle);
		}
		ready[0] = ready[1] = false;
	}
	bool covers(const Body &body) const {
		for (size_t i = 0; i < body.vertices.size(); ++i) {
			const auto &box = items[0][i].box;
			const Vec p = body.vertices[i].pos;
			if (p.x < box.lo.x + radius || p.y < box.lo.y + radius || p.z < box.lo.z + radius ||
					p.x > box.hi.x - radius || p.y > box.hi.y - radius || p.z > box.hi.z - radius) {
				return false;
			}
		}
		return true;
	}
	const Grid &get_grid(int arity) {
		int k = arity - 2;
		if (!ready[k]) {
			grids[k].build(items[arity - 1], cell_size);
			ready[k] = true;
		}
		return grids[k];
	}
};
struct ContactSet {
	Pair pair{};
	std::vector<Candidate> cache;
	size_t split = 0;
	bool streamed = false;
};

template <class Emit>
void detect(const std::vector<Body> &bodies, std::vector<BroadPhase> &broad, std::vector<int> &hits, std::vector<int> &seen, Pair pair, Kind kind, CollisionStats *stats, Emit emit) {
	const int na = kind == POINT_FACE ? 1 : 2, nb = kind == EDGE_EDGE ? 2 : 3;
	const auto &a = bodies[pair.a];
	const auto &left = broad[pair.a].items[na - 1], &right = broad[pair.b].items[nb - 1];
	if (left.empty() || right.empty()) {
		return;
	}
	const auto &grid = broad[pair.b].get_grid(nb);
	if (stats) {
		stats->oversized += grid.large.size();
	}
	// A swept primitive can span many cells. Stamp each ID before
	// testing bounds and sort only the surviving contacts.
	seen.assign(right.size(), -1);
	const bool self = pair.a == pair.b;
	for (int i = 0; i < int(left.size()); ++i) {
		const auto &first = left[i];
		const bool moving = pair.move_a && first.movable;
		if (first.excluded || (!moving && !pair.move_b)) {
			continue;
		}
		hits.clear();
		auto collect = [&](int j) {
			if (seen[j] == i) {
				return;
			}
			seen[j] = i;
			const auto &second = right[j];
			if (second.excluded || (!moving && (!pair.move_b || !second.movable))) {
				return;
			}
			if (self && kind == EDGE_EDGE && j <= i) {
				return;
			}
			if (!first.box.overlaps(second.box)) {
				return;
			}
			if (self && adjacent(*a.mesh, first, second)) {
				return;
			}
			hits.push_back(j);
		};
		if (!grid.visit(first.box, [&](const Grid::Cell &c) { grid.query(c, collect); })) {
			if (stats) {
				++stats->oversized;
			}
			for (int j = 0; j < int(right.size()); ++j) {
				collect(j);
			}
		} else {
			for (int j : grid.large) {
				collect(j);
			}
			std::sort(hits.begin(), hits.end());
		}
		for (int j : hits) {
			const auto &second = right[j];
			Candidate c{ kind, pair.a, pair.b, {}, pair.move_a, pair.move_b };
			for (int k = 0; k < na; ++k) {
				c.index[k] = first.ids[k];
			}
			for (int k = 0; k < nb; ++k) {
				c.index[na + k] = second.ids[k];
			}
			emit(c);
		}
	}
}

float clamp01(float t) {
	return std::clamp(t, 0.f, 1.f);
}
// Closest point on a triangle, including its vertex and edge regions.
Vec barycentric(Vec p, Vec a, Vec b, Vec c) {
	Vec u = b - a, v = c - a, d = p - a;
	float aa = u.dot(d), ab = v.dot(d);
	if (aa <= 0 && ab <= 0) {
		return { 1, 0, 0 };
	}
	d = p - b;
	float ba = u.dot(d), bb = v.dot(d);
	if (ba >= 0 && bb <= ba) {
		return { 0, 1, 0 };
	}
	float z = aa * bb - ba * ab;
	if (z <= 0 && aa >= 0 && ba <= 0) {
		float t = aa / (aa - ba);
		return { 1 - t, t, 0 };
	}
	d = p - c;
	float ca = u.dot(d), cb = v.dot(d);
	if (cb >= 0 && ca <= cb) {
		return { 0, 0, 1 };
	}
	float y = ca * ab - aa * cb;
	if (y <= 0 && ab >= 0 && cb <= 0) {
		float t = ab / (ab - cb);
		return { 1 - t, 0, t };
	}
	float x = ba * cb - ca * bb;
	if (x <= 0 && bb >= ba && ca >= cb) {
		float t = (bb - ba) / (bb - ba + ca - cb);
		return { 0, 1 - t, t };
	}
	float sum = x + y + z;
	return { x / sum, y / sum, z / sum };
}

// A stationary edge may be repaired entirely by moving its partner.
// Retain the side for just this endpoint/face until the substep ends.
// Mutating all three old face positions would flip unrelated contacts.
using PointFace = std::array<int, 6>;
struct Repair {
	int iteration;
	float side;
};
using Repairs = std::map<PointFace, Repair>;

Contact evaluate(const Candidate &c, const std::vector<Body> &bodies, float thickness, const Repairs &repairs, int iteration) {
	Contact hit;
	const auto &left = bodies[c.a].vertices;
	const auto &right = bodies[c.b].vertices;
	const bool variable = bodies[c.a].variable || bodies[c.b].variable;
	auto &p = left[c.index[0]];
	if (c.kind == EDGE_EDGE) {
		const auto &q = left[c.index[1]], &r = right[c.index[2]], &s = right[c.index[3]];
		Vec u = q.pos - p.pos, v = s.pos - r.pos, d = p.pos - r.pos;
		float aa = u.dot(u), bb = u.dot(v), cc = v.dot(v), dd = u.dot(d), ee = v.dot(d);
		if (aa < 1e-14f || cc < 1e-14f) {
			return hit;
		}
		// Keep the unconstrained line parameters. A clamped endpoint (or
		// the parallel fallback) can round just inside both segments even
		// when the infinite lines intersect far beyond their endpoints.
		const Vec cross = u.cross(v);
		const float determinant = cross.dot(cross);
		const bool parallel = determinant <= 1e-10f * aa * cc;
		const float line_x = parallel ? 0.f : v.cross(d).dot(cross) / determinant;
		const float line_y = parallel ? 0.f : u.cross(d).dot(cross) / determinant;
		float x = clamp01(line_x);
		float y = clamp01((bb * x + ee) / cc);
		x = clamp01((bb * y - dd) / aa);
		if (variable) {
			thickness = p.radius + (q.radius - p.radius) * x + r.radius + (s.radius - r.radius) * y;
		}
		Vec gap = d + u * x - v * y;
		Vec prior = p.old + (q.old - p.old) * x - r.old - (s.old - r.old) * y;
		Vec axis = cross.unit({});
		// Interior crossings must still separate, even on a dense sheet.
		const bool crossed = line_x > 0 && line_x < 1 && line_y > 0 && line_y < 1 && axis.dot(prior) * axis.dot(gap) < 0;
		// For nearby
		// co-oriented edges on one sheet, preserve their previous spacing
		// instead of inflating a resting curved patch to contact thickness.
		const float prior_sq = prior.dot(prior);
		if (!crossed && c.a == c.b && prior_sq > 1e-14f && prior_sq < thickness * thickness) {
			const auto &island = bodies[c.a].mesh->surface_island;
			auto tangent = [&](const Vertex &vertex) {
				const float t = vertex.surface_normal.dot(prior);
				return p.surface_normal.dot(vertex.surface_normal) > 0 && t * t < 0.25f * prior_sq;
			};
			if (!island.empty() && island[c.index[0]] == island[c.index[2]] &&
					tangent(p) && tangent(q) && tangent(r) && tangent(s)) {
				thickness = std::sqrt(prior_sq);
			}
		}
		if (crossed) {
			hit.normal = axis * (axis.dot(prior) < 0 ? -1.f : 1.f);
		} else {
			hit.normal = gap.unit(prior.unit(axis.unit({ 0, 0, 1 })));
		}
		hit.depth = thickness - gap.dot(hit.normal);
		hit.gradient[0] = 1 - x;
		hit.gradient[1] = x;
		hit.gradient[2] = y - 1;
		hit.gradient[3] = -y;
		return hit;
	}
	int k = c.kind == POINT_FACE ? 1 : 2;
	const auto &a = right[c.index[k]], &b = right[c.index[k + 1]], &d = right[c.index[k + 2]];
	Vec normal = (b.pos - a.pos).cross(d.pos - a.pos).unit({});
	if (normal.dot(normal) < 0.5f) {
		return hit;
	}
	float edge_t = 0;
	Vec point = p.pos;
	float dist = normal.dot(point - a.pos);
	if (c.kind == EDGE_FACE) {
		const auto &q = left[c.index[1]];
		// A new crossing belongs to the swept point/face pass. Resolving
		// it again as an existing puncture can push it through the surface.
		const Vec old_axis = (b.old - a.old).cross(d.old - a.old);
		if (old_axis.dot(p.old - a.old) * old_axis.dot(q.old - a.old) > 0) {
			return hit;
		}
		const float other = normal.dot(q.pos - a.pos);
		if (dist * other >= 0) {
			return hit;
		}
		edge_t = dist / (dist - other);
		point = p.pos + (q.pos - p.pos) * edge_t;
	}
	Vec w = barycentric(point, a.pos, b.pos, d.pos);
	if (variable) {
		const float edge = c.kind == EDGE_FACE ? (left[c.index[1]].radius - p.radius) * edge_t : 0;
		thickness = p.radius + edge + a.radius * w.x + b.radius * w.y + d.radius * w.z;
	}
	Vec closest = a.pos * w.x + b.pos * w.y + d.pos * w.z;
	Vec planar = point - closest - normal * (point - closest).dot(normal);
	if (c.kind == EDGE_FACE) {
		if (planar.dot(planar) > 1e-12f) {
			return hit;
		}
		// A pre-existing edge puncture has no unique historical side.
		// Resolve the shallower endpoint, respecting hard pins.
		const auto &q = left[c.index[1]];
		float other = normal.dot(q.pos - a.pos);
		int end = (std::abs(dist) > std::abs(other)) ? 1 : 0;
		if (c.move_a && p.inverse != q.inverse && (p.inverse == 0 || q.inverse == 0)) {
			end = p.inverse == 0 ? 1 : 0;
		}
		float signed_depth = end == 0 ? dist : other;
		hit.normal = normal * (signed_depth < 0 ? 1.f : -1.f);
		hit.depth = thickness + std::abs(signed_depth);
		hit.gradient[end] = 1;
	} else {
		if (planar.dot(planar) > thickness * thickness) {
			return hit;
		}
		Vec old_normal = (b.old - a.old).cross(d.old - a.old).unit(normal);
		// Use the previous closest-point direction.
		// Tangential approaches outside the face belong to edge contacts.
		Vec old_weights = barycentric(p.old, a.old, b.old, d.old);
		Vec prior = p.old - (a.old * old_weights.x + b.old * old_weights.y + d.old * old_weights.z);
		float side = old_normal.dot(prior);
		if (prior.dot(prior) > 1e-14f && side * side < 0.25f * prior.dot(prior)) {
			return hit;
		}
		if (!repairs.empty()) {
			auto it = repairs.find({ c.a, c.index[0], c.b, c.index[1], c.index[2], c.index[3] });
			if (it != repairs.end()) {
				if (it->second.iteration == iteration) {
					return hit; // Already solved by this round's intersection pass.
				}
				side = it->second.side;
			}
		}
		if (std::abs(side) < 1e-8f) {
			side = dist;
		}
		hit.normal = normal * (side < 0 ? -1.f : 1.f);
		hit.depth = thickness - hit.normal.dot(point - closest);
		hit.gradient[0] = 1;
	}
	hit.gradient[k] = -w.x;
	hit.gradient[k + 1] = -w.y;
	hit.gradient[k + 2] = -w.z;
	return hit;
}

struct ContactPass {
	std::vector<Body> &bodies;
	std::vector<SimulationPiece> &pieces;
	Dispatch dispatch;
	std::vector<BroadPhase> broad;
	std::vector<ContactSet> sets;
	std::vector<int> hits, seen;
	std::vector<Contact> results;
	bool measure = false;
	Repairs repairs;
	int iteration = 0;
	ContactPass(std::vector<Body> &p_bodies, std::vector<SimulationPiece> &p_pieces, Dispatch p_dispatch, size_t count) :
			bodies(p_bodies), pieces(p_pieces), dispatch(p_dispatch), broad(bodies.size()), sets(count) {}
	void process(CollisionStats &stats, float thickness, const Candidate *candidates, size_t count_candidates) {
		if (!count_candidates) {
			return;
		}
		if (!measure) {
			stats.narrow_visits += count_candidates;
		}
		results.resize(count_candidates);
		const uint32_t blocks = uint32_t((count_candidates + 127) / 128);
		const auto parallel = count_candidates >= 256 ? dispatch : nullptr;
		if (parallel && blocks > 1) {
			stats.parallel_ranges += int(blocks);
		}
		parallel_for(parallel, blocks, [&](uint32_t block) {
			for (size_t i = block * 128; i < std::min(count_candidates, size_t(block + 1) * 128); ++i) {
				results[i] = evaluate(candidates[i], bodies, thickness, repairs, iteration);
			}
		});
		// Always accumulate in primitive order. The parallel phase only writes
		// private contact slots; neither worker count nor tile size changes sums.
		for (size_t i = 0; i < results.size(); ++i) {
			const Contact &hit = results[i];
			if (!(hit.depth > 0) || !std::isfinite(hit.depth)) {
				continue;
			}
			const Candidate &c = candidates[i];
			const int split = c.kind == POINT_FACE ? 1 : 2, count = c.kind == EDGE_FACE ? 5 : 4;
			Vertex *vertices[5];
			float weighted[5] = {};
			float denom = 0;
			for (int k = 0; k < count; ++k) {
				bool lhs = k < split;
				auto &v = bodies[lhs ? c.a : c.b].vertices[c.index[k]];
				vertices[k] = &v;
				if ((lhs ? c.move_a : c.move_b) && (!v.puncture || c.kind == EDGE_FACE)) {
					weighted[k] = hit.gradient[k] * v.inverse;
					denom += weighted[k] * hit.gradient[k];
				}
			}
			if (denom < 1e-8f) {
				continue;
			}
			if (measure) {
				stats.residual = std::max(stats.residual, hit.depth);
				continue;
			}
			stats.peak = std::max(stats.peak, hit.depth);
			if (c.kind == POINT_FACE) {
				++stats.point_face;
			}
			if (c.kind == EDGE_EDGE) {
				++stats.edge_edge;
			}
			if (c.kind == EDGE_FACE) {
				++stats.intersections;
				if (weighted[2] != 0 || weighted[3] != 0 || weighted[4] != 0) {
					const int end = hit.gradient[0] != 0 ? 0 : 1;
					const auto normal = (vertices[3]->pos - vertices[2]->pos).cross(vertices[4]->pos - vertices[2]->pos);
					const float side = normal.dot(hit.normal) < 0 ? -1.f : 1.f;
					repairs[{ c.a, c.index[end], c.b, c.index[2], c.index[3], c.index[4] }] = { iteration, side };
				}
			}
			for (int k = 0; k < count; ++k) {
				if (weighted[k] == 0) {
					continue;
				}
				auto &v = *vertices[k];
				// Preserve the original face for other contacts. Only the
				// repaired endpoint changes side at the iteration barrier.
				v.puncture |= c.kind == EDGE_FACE && k < split;
				v.correction = v.correction + hit.normal * (hit.depth * weighted[k] / denom);
				++v.count;
			}
		}
	}
	template <class Emit>
	void generate(Pair pair, bool intersections, CollisionStats *stats, Emit emit) {
		if (!intersections) {
			detect(bodies, broad, hits, seen, pair, EDGE_EDGE, stats, emit);
		}
		Kind kind = intersections ? EDGE_FACE : POINT_FACE;
		detect(bodies, broad, hits, seen, pair, kind, stats, emit);
		if (pair.a != pair.b) {
			detect(bodies, broad, hits, seen, { pair.b, pair.a, pair.move_b, pair.move_a }, kind, stats, emit);
		}
	}
	size_t capacity(Pair pair) const {
		return size_t(std::max(1, std::min(pieces[pair.a].capacity, pieces[pair.b].capacity)));
	}
	void prepare(const std::vector<Pair> &pairs, int step) {
		for (size_t i = 0; i < bodies.size(); ++i) {
			if (bodies[i].mesh) {
				broad[i].build(bodies[i], pieces[i].thickness);
			}
		}
		for (size_t i = 0; i < pairs.size(); ++i) {
			auto &set = sets[i];
			auto &pair = set.pair;
			pair = pairs[i];
			pair.move_a &= step < pieces[pair.a].chain->last_steps;
			pair.move_b &= step < pieces[pair.b].chain->last_steps;
			if (!pair.move_a && !pair.move_b) {
				continue;
			}
			auto &stats = pieces[pair.a].stats;
			++stats.broadphase_builds;
			// The forward query indexes B. Face queries also run in reverse.
			stats.grid_cell_size = broad[pair.b].cell_size;
			stats.source_grid_cell_size = broad[pair.a].cell_size;
			set.cache.clear();
			set.streamed = false;
			size_t limit = capacity(pair);
			auto emit = [&](const Candidate &candidate) {
				++stats.candidates;
				if (set.cache.size() < limit) {
					set.cache.push_back(candidate);
				} else {
					set.streamed = true;
				}
			};
			generate(pair, true, &stats, emit);
			set.split = set.cache.size();
			generate(pair, false, &stats, emit);
		}
	}
	bool needs_refit() const {
		for (size_t i = 0; i < bodies.size(); ++i) {
			if (bodies[i].mesh && !broad[i].covers(bodies[i])) {
				return true;
			}
		}
		return false;
	}
	void solve(bool intersections) {
		for (auto &set : sets) {
			auto pair = set.pair;
			if (!pair.move_a && !pair.move_b) {
				continue;
			}
			auto &first = pieces[pair.a];
			if (measure && !first.measure_residual) {
				continue;
			}
			const float thickness = first.thickness + pieces[pair.b].thickness;
			auto &cache = set.cache;
			if (!set.streamed) {
				size_t start = intersections ? 0 : set.split;
				size_t end = intersections ? set.split : cache.size();
				if (start != end) {
					process(first.stats, thickness, cache.data() + start, end - start);
				}
				continue;
			}
			// On overflow traverse the immutable index again, in the same order.
			// Bound the memory for both the candidate and result buffers.
			size_t limit = capacity(pair);
			cache.clear();
			auto chunk = [&]() {
				if (cache.empty()) {
					return;
				}
				if (!measure) {
					++first.stats.overflow_passes;
				}
				process(first.stats, thickness, cache.data(), cache.size());
				cache.clear();
			};
			generate(pair, intersections, nullptr, [&](const Candidate &candidate) {
				cache.push_back(candidate);
				if (cache.size() == limit) {
					chunk();
				}
			});
			chunk();
		}
	}
};
} // namespace

void SimulationGroup::advance(std::vector<SimulationPiece> &pieces, Dispatch dispatch, uint64_t *contact_usec) {
	const int count = int(pieces.size());
	if (count == 1 && (!dispatch || pieces[0].input->pose.size() <= 256) && pieces[0].held_pose.empty() && !pieces[0].self_collision && pieces[0].partner < 0) {
		auto &piece = pieces[0];
		piece.stats = {};
		piece.chain->advance(*piece.input, piece.delta);
		return;
	}
	std::vector<double> dt(count);
	std::vector<Pair> pairs;
	std::vector<bool> involved(count);
	int steps = 0;
	for (int i = 0; i < count; ++i) {
		auto &piece = pieces[i];
		piece.stats = {};
		piece.stats.residual_measured = piece.measure_residual;
		int partner = piece.partner;
		if (piece.self_collision) {
			pairs.push_back({ i, i, true, true });
		}
		if (partner >= 0 && partner < count && partner != i) {
			auto &peer = pieces[partner];
			if (peer.partner == i && partner < i) {
				continue;
			}
			pairs.push_back({ i, partner, true, piece.two_way || peer.partner == i });
		}
	}
	// Newly equipped partners inherit the common fractional clock. They do
	// not inherit each other's velocities or contact history.
	std::vector<int> clocks(count);
	for (int i = 0; i < count; ++i) {
		clocks[i] = i;
	}
	for (const Pair &pair : pairs) {
		involved[pair.a] = involved[pair.b] = true;
		if (!pieces[pair.a].held_pose.empty() || !pieces[pair.b].held_pose.empty() || pieces[pair.a].delta != pieces[pair.b].delta || pieces[pair.a].chain->settings.time_scale != pieces[pair.b].chain->settings.time_scale) {
			continue;
		}
		int a = clocks[pair.a], b = clocks[pair.b];
		if (a != b) {
			for (int &clock : clocks) {
				if (clock == std::max(a, b)) {
					clock = std::min(a, b);
				}
			}
		}
	}
	for (int i = 0; i < count; ++i) {
		if (clocks[i] != i) {
			pieces[i].chain->remainder = pieces[clocks[i]].chain->remainder;
		}
	}
	for (int i = 0; i < count; ++i) {
		auto &piece = pieces[i];
		Chain &chain = *piece.chain;
		if (!piece.held_pose.empty()) {
			chain.last_steps = 0;
			dt[i] = -1;
			continue;
		}
		dt[i] = chain.begin_frame(*piece.input, piece.delta);
		steps = std::max(steps, chain.last_steps);
	}
	std::vector<Body> bodies(pairs.empty() ? 0 : count);
	ContactPass pass(bodies, pieces, count == 1 && !pieces[0].split_contacts ? nullptr : dispatch, pairs.size());
	const bool diagnostics = std::any_of(pieces.begin(), pieces.end(), [](const SimulationPiece &p) { return p.measure_residual; });
	for (int step = 0; step < steps; ++step) {
		parallel_for(dispatch, uint32_t(count), [&](uint32_t i) {
			auto &piece = pieces[i];
			if (step < piece.chain->last_steps) {
				const bool split = count == 1 && dispatch && piece.split_prediction && piece.input->pose.size() > 256;
				if (split) {
					const int ranges = int((piece.input->pose.size() + 255) / 256);
					piece.stats.parallel_ranges += ranges;
					piece.stats.prediction_ranges += ranges;
				}
				piece.chain->solve_step(*piece.input, step, split ? dispatch : nullptr);
			}
		});
		if (!pairs.empty()) {
			using Clock = std::chrono::steady_clock;
			const auto start = contact_usec ? Clock::now() : Clock::time_point{};
			for (int i = 0; i < count; ++i) {
				if (!involved[i]) {
					continue;
				}
				const auto &piece = pieces[i];
				const Chain &chain = *piece.chain;
				auto &body = bodies[i];
				body.mesh = chain.topology.get();
				body.variable = chain.settings.variable_thickness;
				body.vertices.resize(chain.particles.size());
				for (size_t k = 0; k < chain.particles.size(); ++k) {
					const auto &p = chain.particles[k];
					const bool moving = step < chain.last_steps;
					Vec pos = piece.held_pose.empty() ? p.pos : piece.held_pose[k];
					float inv = !moving || p.pinned || body.mesh->parent[k] < 0 ? 0 : 1 / (1 + 50 * piece.cloth_mass + 10 * p.contact);
					body.vertices[k] = { pos + piece.offset, (moving ? p.before : pos) + piece.offset, {}, inv, 0, false, {}, body.variable ? piece.thickness * chain.settings.surface_thickness_curve(p.depth) : piece.thickness, p.no_contact };
				}
				if (piece.self_collision) {
					auto &vertices = body.vertices;
					for (const auto &f : body.mesh->triangles) {
						Vec n = (vertices[f[1]].old - vertices[f[0]].old).cross(vertices[f[2]].old - vertices[f[0]].old);
						for (int k : f) {
							vertices[k].surface_normal = vertices[k].surface_normal + n;
						}
					}
					for (auto &v : vertices) {
						v.surface_normal = v.surface_normal.unit({});
					}
				}
			}
			pass.repairs.clear();
			pass.prepare(pairs, step);
			for (int iteration = 0; iteration < (diagnostics ? 5 : 4); ++iteration) {
				pass.iteration = iteration;
				pass.measure = iteration == 4;
				if (iteration && pass.needs_refit()) {
					pass.prepare(pairs, step);
				}
				// Resolve existing punctures before ordinary contacts, across all
				// pairs and chunks, so the latter cannot push a vertex back in.
				pass.solve(true);
				pass.solve(false);
				if (!pass.measure) {
					bool changed = false;
					for (auto &body : bodies) {
						for (auto &v : body.vertices) {
							if (v.count) {
								changed = true;
								v.pos = v.pos + v.correction * (1.0f / v.count);
								// Publish the repaired side only at the iteration barrier,
								// never between capacity-limited chunks.
								if (v.puncture) {
									v.old = v.pos;
									v.puncture = false;
								}
								v.count = 0;
								v.correction = {};
							}
						}
					}
					// No positive constraint in any pair. Repeating this pass would measure zero.
					if (!changed) {
						break;
					}
				}
			}
			for (int i = 0; i < count; ++i) {
				if (!involved[i] || step >= pieces[i].chain->last_steps) {
					continue;
				}
				auto &piece = pieces[i];
				for (size_t k = 0; k < bodies[i].vertices.size(); ++k) {
					auto &p = piece.chain->particles[k];
					const auto &v = bodies[i].vertices[k];
					if (v.inverse > 0) {
						piece.chain->correct(int(k), v.pos - (p.pos + piece.offset), 0.8f);
					}
				}
			}
			if (contact_usec) {
				*contact_usec += std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - start).count();
			}
		}
		for (auto &piece : pieces) {
			if (step < piece.chain->last_steps) {
				piece.chain->finish_step(float(1.0 / piece.chain->settings.frequency));
			}
		}
	}
	for (int i = 0; i < count; ++i) {
		if (dt[i] >= 0) {
			pieces[i].chain->finish_frame(*pieces[i].input, dt[i]);
		}
	}
}
} // namespace cloth_sim
