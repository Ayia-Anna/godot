/**************************************************************************/
/*  network.cpp                                                           */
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
#include <map>
#include <set>

namespace cloth_sim {

std::shared_ptr<const ClothBuildData> ClothBuildData::network(const std::vector<Vec> &rest, const std::vector<int> &parents, Connection mode, const std::vector<int> &groups, const std::vector<uint8_t> &flags) {
	if (mode == LINE) {
		return build(rest, parents, {}, {}, {}, TEAM_DEPTH, flags);
	}
	if (rest.size() != parents.size()) {
		return {};
	}
	std::map<int, std::vector<int>> layers;
	std::vector<int> next(rest.size(), -1);
	size_t roots = 0;
	for (int i = 0; i < int(parents.size()); ++i) {
		int p = parents[i];
		if (p < 0) {
			if (!groups.empty() && roots >= groups.size()) {
				return {};
			}
			layers[groups.empty() ? 0 : groups[roots]].push_back(i);
			++roots;
		} else if (p < i) {
			// The first registered child defines the main path at a fork.
			if (next[p] < 0) {
				next[p] = i;
			}
		} else {
			return {};
		}
	}
	if (!groups.empty() && roots != groups.size()) {
		return {};
	}
	std::vector<Edge> lateral, diagonal;
	std::vector<Triangle> faces;
	auto connect = [&](int a, int b) {
		bool even = true;
		while (true) {
			lateral.push_back({ a, b });
			const int c = next[a], d = next[b];
			if (c < 0 || d < 0) {
				if (c >= 0 || d >= 0) {
					const int last = c >= 0 ? c : d;
					diagonal.push_back({ c >= 0 ? b : a, last });
					faces.push_back({ a, b, last });
				}
				break;
			}
			diagonal.push_back({ b, c });
			diagonal.push_back({ a, d });
			// Keep one triangulation for crossing, nearly coplanar
			// diagonals (20 degrees). Keep both shear links for distance.
			auto planar = [&](int u, int v, int x, int y) {
				const Vec axis = rest[v] - rest[u];
				const Vec left = axis.cross(rest[x] - rest[u]).unit({});
				const Vec right = (rest[y] - rest[u]).cross(axis).unit({});
				return left.dot(right) >= .93969262f;
			};
			const bool duplicate = planar(b, c, a, d) && planar(a, d, b, c);
			const Vec bc = rest[b] - rest[c], ad = rest[a] - rest[d];
			// Alternate equal diagonals to avoid introducing a twist bias.
			const float diff = bc.dot(bc) - ad.dot(ad);
			const bool use_bc = std::abs(diff) <= 1e-6f * std::max(bc.dot(bc), ad.dot(ad)) ? even : diff < 0;
			even = !even;
			if (!duplicate || use_bc) {
				faces.push_back({ a, b, c });
				faces.push_back({ b, d, c });
			}
			if (!duplicate || !use_bc) {
				faces.push_back({ a, b, d });
				faces.push_back({ a, d, c });
			}
			a = c;
			b = d;
		}
	};
	for (auto &layer : layers) {
		auto &lines = layer.second;
		if (lines.size() < 2) {
			continue;
		}
		// Follow the nearest unused root and split long gaps.
		float spacing = 0;
		size_t first = 0;
		auto close = [&](size_t end) {
			if (end > first + 1 && (mode == LOOP || (mode == AUTOMATIC && (rest[lines[end]] - rest[lines[first]]).length() < 1.5f * spacing))) {
				connect(lines[end], lines[first]);
			}
		};
		for (size_t i = 1; i < lines.size(); ++i) {
			int prev = lines[i - 1];
			if (mode == AUTOMATIC) {
				auto dist = [&](int j) { return (rest[j] - rest[prev]).length(); };
				auto candidate = std::min_element(lines.begin() + i, lines.end(), [&](int a, int b) { return dist(a) < dist(b); });
				std::iter_swap(candidate, lines.begin() + i);
				const float gap = dist(lines[i]);
				if (gap < 1e-6f || (spacing > 0 && gap >= 1.5f * spacing)) {
					close(i - 1);
					first = i;
					spacing = 0;
					continue;
				}
				spacing = spacing > 0 ? (spacing + gap) * 0.5f : gap;
			}
			connect(prev, lines[i]);
		}
		close(lines.size() - 1);
	}
	return build(rest, parents, lateral, faces, diagonal, TEAM_DEPTH, flags);
}

std::vector<int> ClothBuildData::weld_vertices(const std::vector<Vec> &vertices, float weld_distance, int &particle_count) {
	const int n = int(vertices.size());
	std::vector<int> representative(n);
	for (int i = 0; i < n; ++i) {
		representative[i] = i;
	}
	particle_count = n;

	if (weld_distance > 0) {
		// Check neighboring cells as well. A quantization boundary can
		// separate two nearly coincident copies of a UV seam.
		using Cell = std::array<double, 3>;
		std::map<Cell, std::vector<int>> cells;

		for (int i = 0; i < n; ++i) {
			Vec v = vertices[i];
			if (!std::isfinite(v.length())) {
				return {};
			}
			auto bin = [&](float x) { return std::floor(double(x) / weld_distance); };
			Cell cell{ bin(v.x), bin(v.y), bin(v.z) };
			int best = -1;
			float distance = weld_distance;
			for (int x = -1; x <= 1; ++x) {
				for (int y = -1; y <= 1; ++y) {
					for (int z = -1; z <= 1; ++z) {
						auto found = cells.find({ cell[0] + x, cell[1] + y, cell[2] + z });
						if (found == cells.end()) {
							continue;
						}
						for (int j : found->second) {
							float gap = (vertices[j] - v).length();
							if (gap <= distance) {
								distance = gap;
								best = j;
							}
						}
					}
				}
			}
			if (best < 0) {
				cells[cell].push_back(i);
			} else {
				representative[i] = best;
				--particle_count;
			}
		}
	}
	return representative;
}

// Multi-source breadth first traversal orders
// parents before children. UV and hard-normal splits keep separate frames.
std::shared_ptr<const ClothBuildData> ClothBuildData::surface(const std::vector<Vec> &vertices, const std::vector<Triangle> &faces, const std::vector<int> &pins, std::vector<int> &order, float weld_distance, std::vector<int> *source_to_particle, DepthMode depth_mode) {
	int n = int(vertices.size());
	order.clear();
	if (!n || faces.empty() || pins.empty()) {
		return {};
	}
	int particle_count;
	const auto representative = weld_vertices(vertices, weld_distance, particle_count);
	if (representative.empty()) {
		return {};
	}
	// Collapse only the solver topology. Render copies keep independent UVs
	// and normal frames. Remap pins before traversal, including seam copies.
	std::vector<Triangle> mapped;
	mapped.reserve(faces.size());
	for (auto f : faces) {
		for (int &i : f) {
			if (i < 0 || i >= n) {
				return {};
			}
			i = representative[i];
		}
		if (f[0] != f[1] && f[0] != f[2] && f[1] != f[2]) {
			mapped.push_back(f);
		}
	}
	std::vector<std::vector<int>> adj(n);
	std::set<Edge> edges;
	auto add = [&](int a, int b) {
		if (a != b && edges.insert({ std::min(a, b), std::max(a, b) }).second) {
			adj[a].push_back(b);
			adj[b].push_back(a);
		}
	};
	for (const auto &f : mapped) {
		for (int j = 0; j < 3; ++j) {
			add(f[j], f[(j + 1) % 3]);
		}
	}
	std::vector<int> parents, index(n, -1);
	auto append = [&](int i, int parent) {
		if (index[i] == -1) {
			index[i] = int(order.size());
			order.push_back(i);
			parents.push_back(parent);
		}
	};
	for (int i : pins) {
		if (i < 0 || i >= n) {
			return {};
		}
		append(representative[i], -1);
	}
	std::vector<int> candidate(n, -1);
	for (size_t start = 0; start < order.size();) {
		const size_t end = order.size();
		std::vector<int> next;
		for (size_t i = start; i < end; ++i) {
			for (int j : adj[order[i]]) {
				if (index[j] != -1) {
					continue;
				}
				int &best = candidate[j];
				if (best < 0) {
					next.push_back(j);
				}
				if (best < 0 || (vertices[order[i]] - vertices[j]).length() < (vertices[order[best]] - vertices[j]).length()) {
					best = int(i);
				}
			}
		}
		for (int j : next) {
			append(j, candidate[j]);
		}
		start = end;
	}
	if (int(order.size()) != particle_count) {
		return {}; // Every disconnected island needs at least one pin.
	}
	std::vector<Vec> rest;
	for (int i : order) {
		rest.push_back(vertices[i]);
	}
	// Add the other diagonal across near-flat quads.
	std::map<Edge, int> opposite;
	for (const Triangle &f : mapped) {
		for (int k = 0; k < 3; k++) {
			int a = f[k], b = f[(k + 1) % 3], c = f[(k + 2) % 3];
			if (a > b) {
				std::swap(a, b);
			}
			auto item = opposite.emplace(Edge{ a, b }, c);
			if (item.second) {
				continue;
			}
			int d = item.first->second;
			Vec edge = vertices[b] - vertices[a], u = edge.cross(vertices[c] - vertices[a]), v = edge.cross(vertices[d] - vertices[a]);
			float len = edge.length(), span = (vertices[c] - vertices[d]).length();
			if (c != d && len > 1e-7f && std::abs(span / len - 1) <= 0.3f && u.length() > 1e-9f && v.length() > 1e-9f && std::abs(u.dot(v)) >= 0.9396926f * u.length() * v.length()) {
				edges.insert({ std::min(c, d), std::max(c, d) });
			}
		}
	}
	std::vector<Edge> cross;
	for (const auto &e : edges) {
		int a = index[e[0]], b = index[e[1]];
		if (parents[a] != b && parents[b] != a) {
			cross.push_back({ a, b });
		}
	}
	std::vector<Triangle> triangles;
	for (const auto &f : mapped) {
		if (f[0] != f[1] && f[1] != f[2] && f[0] != f[2]) {
			triangles.push_back({ index[f[0]], index[f[1]], index[f[2]] });
		}
	}
	if (source_to_particle) {
		source_to_particle->resize(n);
		for (int i = 0; i < n; ++i) {
			(*source_to_particle)[i] = index[representative[i]];
		}
	}
	return build(rest, parents, cross, triangles, {}, depth_mode);
}
} // namespace cloth_sim
