/**************************************************************************/
/*  topology.cpp                                                          */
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
#include <numeric>
#include <set>

namespace cloth_sim {
std::shared_ptr<const ClothBuildData> ClothBuildData::line(const std::vector<Vec> &rest, const std::vector<uint8_t> &flags) {
	std::vector<int> parents(rest.size());
	std::iota(parents.begin(), parents.end(), -1);
	return build(rest, parents, {}, {}, {}, TEAM_DEPTH, flags);
}

std::shared_ptr<const ClothBuildData> ClothBuildData::build(const std::vector<Vec> &rest, const std::vector<int> &parents, const std::vector<Edge> &cross_edges, const std::vector<Triangle> &faces, const std::vector<Edge> &diagonals, DepthMode depth_mode, const std::vector<uint8_t> &flags) {
	if (parents.size() != rest.size() || rest.empty() || (!flags.empty() && flags.size() != rest.size())) {
		return {};
	}
	auto data = std::make_shared<ClothBuildData>();
	const int count = int(rest.size());
	data->parent = parents;
	std::vector<std::vector<Link>> neighbors(count);
	data->depth.resize(count);
	data->root_distance.resize(count);
	data->root.resize(count);
	// Use a common scale for bone chains. On reduced triangle meshes,
	// diagonal parent links can stretch a single baseline. Keep the
	// established per-root scale for these surface trees.
	// A pinned descendant starts a local depth interval. Uncut team roots
	// still share one scale, independently of the length below a pin.
	auto depth_group = [&](int root) { return depth_mode == TEAM_DEPTH && parents[root] < 0 ? 0 : root; };
	std::vector<float> longest(depth_mode == TEAM_DEPTH && flags.empty() ? 1 : count);
	std::vector<int> branch(count, -1);
	auto add_edge = [&](int a, int b, Link::Kind kind) {
		if (a < 0 || b < 0 || a >= count || b >= count || a == b) {
			return false;
		}
		for (const Link &link : neighbors[a]) {
			if (link.other == b) {
				return false;
			}
		}
		float length = (rest[a] - rest[b]).length();
		if (!std::isfinite(length)) {
			return false;
		}
		data->edges.push_back({ a, b });
		neighbors[a].push_back({ b, length, kind });
		neighbors[b].push_back({ a, length, kind });
		return true;
	};
	for (int i = 0; i < count; ++i) {
		int p = parents[i];
		if (p < -1 || p >= i || !std::isfinite(rest[i].length())) {
			return {};
		}
		if (p == -1) {
			data->root[i] = i;
			continue;
		}
		if (!add_edge(p, i, Link::BASELINE)) {
			return {};
		}
		// Keep the incoming distance link and the original network faces.
		// Only angle paths, motion carriers and tethers restart here.
		if (!flags.empty() && (flags[i] & Input::PIN)) {
			data->parent[i] = -1;
			data->root[i] = i;
			continue;
		}
		const int root = data->root[p];
		data->root[i] = root;
		data->root_distance[i] = (rest[i] - rest[root]).length();
		data->depth[i] = data->depth[p] + neighbors[i].front().length;
		float &maximum = longest[depth_group(root)];
		maximum = std::max(maximum, data->depth[i]);
		// Each parent edge occurs once, even when multiple branches share a prefix.
		int line_index = branch[p];
		if (line_index < 0) {
			line_index = int(data->baselines.size());
			data->baselines.push_back({ p });
		}
		branch[p] = -1;
		data->baselines[line_index].push_back(i);
		branch[i] = line_index;
	}
	for (int i = 0; i < count; ++i) {
		data->depth[i] /= std::max(longest[depth_group(data->root[i])], 1e-7f);
	}
	for (const Edge &edge : cross_edges) {
		if (!add_edge(edge[0], edge[1], Link::HORIZONTAL)) {
			return {};
		}
	}
	for (const Edge &edge : diagonals) {
		if (!add_edge(edge[0], edge[1], Link::DIAGONAL)) {
			return {};
		}
	}
	for (const Triangle &face : faces) {
		for (int i = 0; i < 3; ++i) {
			if (face[i] < 0 || face[i] >= count || face[i] == face[(i + 1) % 3]) {
				return {};
			}
		}
	}
	data->neighbor_links.reserve(data->edges.size() * 2);
	data->neighbor_offsets.push_back(0);
	for (const auto &row : neighbors) {
		data->neighbor_links.insert(data->neighbor_links.end(), row.begin(), row.end());
		data->neighbor_offsets.push_back(data->neighbor_links.size());
	}
	data->triangles = faces;
	std::map<Edge, std::vector<int>> opposite;
	std::set<std::array<int, 4>> registered;
	for (const Triangle &face : faces) {
		for (int j = 0; j < 3; ++j) {
			int c = face[j], d = face[(j + 1) % 3], b = face[(j + 2) % 3];
			Edge key{ std::min(c, d), std::max(c, d) };
			auto &others = opposite[key];
			for (int a : others) {
				float angle = 0;
				if (a == b || (parents[a] < 0 && parents[b] < 0 && parents[c] < 0 && parents[d] < 0) || !hinge_angle(rest[a], rest[b], rest[c], rest[d], angle)) {
					continue;
				}
				const float magnitude = std::abs(angle);
				if (magnitude < 2.0943951f) {
					data->hinges.push_back({ a, b, c, d, angle });
				}
				// Register both constraints between 90 and 120 degrees.
				// The same tetrahedron can be reached through more than one edge.
				if (magnitude >= 1.57079633f && magnitude <= 3.12413936f) {
					std::array<int, 4> ids = { a, b, c, d };
					std::sort(ids.begin(), ids.end());
					if (registered.insert(ids).second) {
						data->volumes.push_back({ a, b, c, d, volume(rest[a], rest[b], rest[c], rest[d]) });
					}
				}
			}
			others.push_back(b);
		}
	}
	if (opposite.empty()) {
		return data;
	}
	// A tangent contact on a second, disconnected sheet is still a collision.
	auto &island = data->surface_island;
	island.resize(count);
	for (int i = 0; i < count; ++i) {
		island[i] = i;
	}
	auto root_of = [&](int vertex) {
		while (island[vertex] != vertex) {
			island[vertex] = island[island[vertex]];
			vertex = island[vertex];
		}
		return vertex;
	};
	data->surface_edges.reserve(opposite.size());
	for (const auto &entry : opposite) {
		data->surface_edges.push_back(entry.first);
		const int a = root_of(entry.first[0]), b = root_of(entry.first[1]);
		island[std::max(a, b)] = std::min(a, b);
	}
	for (int i = 0; i < count; ++i) {
		island[i] = root_of(i);
	}
	return data;
}
} // namespace cloth_sim
