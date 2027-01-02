/**************************************************************************/
/*  proxy.cpp                                                             */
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

#include "proxy.h"

#include <algorithm>
#include <map>
#include <set>

namespace cloth_sim {
bool Proxy::build(const SurfaceInput &input) {
	reduction_fallback = false;
	is_reduced = false;
	std::vector<int> welded;
	topology = ClothBuildData::surface(input.vertices, input.faces, input.pins, order, input.weld, &welded);
	if (!topology) {
		return false;
	}
	mapping.assign(welded.size(), {});
	for (int i : order) {
		mapping[i].center_weight = 1;
	}
	for (size_t i = 0; i < welded.size(); ++i) {
		mapping[i].representative = mapping[i].index[0] = welded[i];
	}
	if (input.reduction <= input.weld) {
		return true;
	}

	// Merge only along the local topology. Never
	// collapse fixed points, jump between layers or merge across a cut.
	const int n = int(order.size());
	// Retain the silhouette and free corners. Losing a free corner changes
	// the effective length of the entire hanging strip.
	std::map<ClothBuildData::Edge, int> incidence;
	for (auto face : topology->triangles) {
		for (int k = 0; k < 3; ++k) {
			int a = face[k], b = face[(k + 1) % 3];
			++incidence[{ std::min(a, b), std::max(a, b) }];
		}
	}
	std::vector<bool> boundary(n);
	for (const auto &item : incidence) {
		if (item.second != 2) {
			boundary[item.first[0]] = boundary[item.first[1]] = true;
		}
	}
	// Keep the first moving ring and the support ring inside free ends.
	// Collapsing them changes the boundary conditions of the whole panel.
	std::vector<bool> protect(n), has_child(n);
	std::vector<Vec> normals(n);
	for (auto f : topology->triangles) {
		Vec a = input.vertices[order[f[0]]];
		Vec face = (input.vertices[order[f[1]]] - a).cross(input.vertices[order[f[2]]] - a);
		for (int v : f) {
			normals[v] = normals[v] + face;
		}
	}
	for (int i = 0; i < n; ++i) {
		normals[i] = normals[i].unit({});
		int parent = topology->parent[i];
		if (parent >= 0) {
			has_child[parent] = true;
			protect[i] = topology->parent[parent] < 0;
		}
	}
	for (int i = 0; i < n; ++i) {
		int parent = topology->parent[i];
		if (boundary[i] && !has_child[i] && parent >= 0) {
			protect[parent] = true;
		}
	}
	std::vector<int> cluster(n, -1), retained, pins;
	std::vector<int> contributors;
	std::vector<Vec> reduced;
	if (input.staged) {
		// Same-distance welding was performed by surface(). Collapse only
		// connected interior edges. Each cluster votes once per pass.
		std::vector<int> leader(n), size(n, 1);
		std::vector<Vec> center(n);
		for (int i = 0; i < n; ++i) {
			leader[i] = i;
			center[i] = input.vertices[order[i]];
		}
		for (int pass = 0; pass < 5; ++pass) {
			const bool shape = pass == 4;
			const float threshold = input.reduction * (1 << pass) / 16.f;
			std::vector<std::pair<float, ClothBuildData::Edge>> candidates;
			for (auto link : topology->surface_edges) {
				const int a = leader[link[0]], b = leader[link[1]];
				if (a == b || boundary[a] || boundary[b] || protect[a] || protect[b] || topology->parent[a] < 0 || topology->parent[b] < 0) {
					continue;
				}
				const float dot = normals[a].dot(normals[b]);
				const float length = (center[a] - center[b]).length();
				if (length > threshold || dot < (shape ? .97f : .8660254f)) {
					continue;
				}
				candidates.push_back({ length * (shape ? 2 - dot : 1), { a, b } });
			}
			std::sort(candidates.begin(), candidates.end());
			std::vector<bool> used(n, false);
			for (const auto &entry : candidates) {
				int a = entry.second[0], b = entry.second[1];
				if (used[a] || used[b]) {
					continue;
				}
				used[a] = used[b] = true;
				center[a] = (center[a] * float(size[a]) + center[b] * float(size[b])) * (1.f / (size[a] + size[b]));
				normals[a] = (normals[a] * float(size[a]) + normals[b] * float(size[b])).unit(normals[a]);
				size[a] += size[b];
				leader[b] = a;
			}
			for (int &root : leader) {
				root = leader[root];
			}
		}
		for (int i = 0; i < n; ++i) {
			if (leader[i] != i) {
				continue;
			}
			cluster[i] = int(retained.size());
			if (topology->parent[i] < 0) {
				pins.push_back(cluster[i]);
			}
			retained.push_back(order[i]);
			contributors.push_back(size[i]);
			reduced.push_back(center[i]);
		}
		for (int i = 0; i < n; ++i) {
			cluster[i] = cluster[leader[i]];
		}
	} else {
		for (int i = 0; i < n; ++i) {
			if (cluster[i] >= 0) {
				continue;
			}
			int id = int(retained.size());
			cluster[i] = id;
			retained.push_back(order[i]);
			contributors.push_back(1);
			reduced.push_back(input.vertices[order[i]]);
			if (topology->parent[i] < 0) {
				pins.push_back(id);
				continue;
			}

			if (protect[i]) {
				continue;
			}
			// Favor lateral merges along equal-depth rows. Keeping the longitudinal
			// chains intact preserves the length and phase of a hanging panel.
			const Vec axis = (reduced.back() - input.vertices[order[topology->parent[i]]]).unit({});
			std::vector<int> frontier{ i };
			for (size_t q = 0; q < frontier.size(); ++q) {
				int current = frontier[q];
				for (size_t j = topology->neighbor_offsets[current]; j < topology->neighbor_offsets[current + 1]; ++j) {
					int other = topology->neighbor_links[j].other;
					if (cluster[other] >= 0 || topology->parent[other] < 0 || protect[other] || normals[i].dot(normals[other]) < 0.8660254f) {
						continue;
					}
					const Vec edge = input.vertices[order[other]] - reduced.back();
					float length = edge.length();
					if (length > input.reduction || std::abs(edge.dot(axis)) > length * 0.25f) {
						continue;
					}
					if (boundary[other]) {
						// A straight hem can lose samples but its corners must survive.
						if (!boundary[i]) {
							continue;
						}
						bool continuation = false;
						for (size_t k = topology->neighbor_offsets[other]; k < topology->neighbor_offsets[other + 1]; ++k) {
							int next = topology->neighbor_links[k].other;
							Vec dir = input.vertices[order[next]] - input.vertices[order[other]];
							if (boundary[next] && dir.dot(edge) > 0.999f * dir.length() * length) {
								continuation = true;
							}
						}
						if (!continuation) {
							continue;
						}
					}
					cluster[other] = id;
					frontier.push_back(other);
				}
			}
			// Average the interior cluster, keeping silhouette anchors at their
			// original coordinates. Weld duplicates do not get an extra vote.
			if (!boundary[i] && frontier.size() > 1) {
				contributors[id] = int(frontier.size());
				Vec sum;
				for (int v : frontier) {
					sum = sum + input.vertices[order[v]];
				}
				reduced.back() = sum * (1.0f / float(frontier.size()));
			}
		}
	}
	if (int(retained.size()) == n) {
		return true;
	}
	std::vector<ClothBuildData::Triangle> faces;
	std::set<ClothBuildData::Triangle> seen;
	for (auto face : topology->triangles) {
		for (int &i : face) {
			i = cluster[i];
		}
		auto key = face;
		std::sort(key.begin(), key.end());
		if (key[0] != key[1] && key[1] != key[2] && seen.insert(key).second) {
			faces.push_back(face);
		}
	}
	std::vector<int> remap, new_order;
	auto low = ClothBuildData::surface(reduced, faces, pins, new_order, 0, &remap, input.staged ? ClothBuildData::TEAM_DEPTH : ClothBuildData::ROOT_DEPTH);
	if (!low) {
		// order and mapping still refer to the valid welded input.
		reduction_fallback = true;
		return true;
	}
	// Take the closest four
	// candidates, inverse fourth power, prune below one percent and normalize.
	for (size_t i = 0; i < welded.size(); ++i) {
		Mapping &m = mapping[i];
		int center = remap[cluster[welded[i]]];
		m.representative = m.index[0] = center;
		const Vec v = input.vertices[order[welded[i]]];
		const int id = new_order[center];
		m.center_weight = (int(i) == order[welded[i]] && (contributors[id] > 1 || int(i) == retained[id])) ? 1.0f / contributors[id] : 0.0f;
		if ((v - reduced[id]).length() <= 1e-8f) {
			continue;
		}
		std::vector<std::pair<float, int>> candidates;
		auto add = [&](int idx) { candidates.emplace_back((v - reduced[new_order[idx]]).length(), idx); };
		add(center);
		for (size_t j = low->neighbor_offsets[center]; j < low->neighbor_offsets[center + 1]; ++j) {
			add(low->neighbor_links[j].other);
		}
		size_t count = std::min<size_t>(4, candidates.size());
		std::partial_sort(candidates.begin(), candidates.begin() + count, candidates.end());
		m.index[0] = candidates[0].second;
		if (candidates[0].first <= 1e-8f) {
			continue;
		}
		float sum = 0;
		for (size_t k = 0; k < count; ++k) {
			float ratio = candidates[0].first / candidates[k].first;
			m.index[k] = candidates[k].second;
			m.weight[k] = ratio * ratio * ratio * ratio;
			sum += m.weight[k];
		}
		float total = 0;
		for (float &w : m.weight) {
			if (w < 0.01f * sum) {
				w = 0;
			}
			total += w;
		}
		for (float &w : m.weight) {
			w /= total;
		}
	}
	order.clear();
	for (int i : new_order) {
		order.push_back(retained[i]);
	}
	is_reduced = true;
	topology = low;
	return true;
}

void ProxyFrames::update(const ClothBuildData &topology, const std::vector<Vec> &pose, const std::vector<Vec> &display) {
	const size_t count = pose.size();
	from_normal.assign(count, {});
	to_normal.assign(count, {});
	rotation.resize(count);
	for (const auto &face : topology.triangles) {
		auto normal = [&](const std::vector<Vec> &points) {
			return (points[face[1]] - points[face[0]]).cross(points[face[2]] - points[face[0]]);
		};
		Vec a = normal(pose), b = normal(display);
		for (int v : face) {
			from_normal[v] = from_normal[v] + a;
			to_normal[v] = to_normal[v] + b;
		}
	}
	// Align the normal first, then remove twist with all projected
	// edges. A collapsed patch falls back to the parent edge or identity.
	for (size_t i = 0; i < count; ++i) {
		Vec a = from_normal[i].unit({}), b = to_normal[i].unit({});
		const bool valid = a.dot(a) > 0 && b.dot(b) > 0;
		Rotation swing = valid ? Rotation::between(a, b) : Rotation{};
		float sine = 0, cosine = 0;
		float longest = 0;
		Rotation fallback = swing;
		for (size_t j = topology.neighbor_offsets[i]; j < topology.neighbor_offsets[i + 1]; ++j) {
			int other = topology.neighbor_links[j].other;
			Vec u = pose[other] - pose[i], v = display[other] - display[i];
			if (!valid) {
				float span = std::min(u.dot(u), v.dot(v));
				if (span > longest) {
					longest = span;
					fallback = Rotation::between(u, v);
				}
				continue;
			}
			u = swing.apply(u - a * u.dot(a));
			v = v - b * v.dot(b);
			// Circular mean, weighted by both projected lengths. Collapsing
			// edges lose influence continuously instead of switching the basis.
			cosine += u.dot(v);
			sine += b.dot(u.cross(v));
		}
		rotation[i] = fallback;
		if (valid && std::abs(sine) + std::abs(cosine) > 1e-14f) {
			float half = 0.5f * std::atan2(sine, cosine);
			rotation[i] = (Rotation{ b * std::sin(half), std::cos(half) } * swing).unit();
		}
	}
}

Vec ProxyFrames::map(const Proxy::Mapping &mapping, Vec point, const std::vector<Vec> &pose, const std::vector<Vec> &display) const {
	Vec delta;
	for (int k = 0; k < 4; ++k) {
		if (mapping.weight[k] == 0) {
			continue;
		}
		int idx = mapping.index[k];
		Vec arm = point - pose[idx];
		delta = delta + (display[idx] - pose[idx] + (rotation[idx].apply(arm) - arm)) * mapping.weight[k];
	}
	return delta;
}
} // namespace cloth_sim
