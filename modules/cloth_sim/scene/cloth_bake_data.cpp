/**************************************************************************/
/*  cloth_bake_data.cpp                                                   */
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

#include "cloth_bake_data.h"

#include "core/crypto/hashing_context.h"
#include "core/io/marshalls.h"
#include "core/object/class_db.h"

using Build = cloth_sim::ClothBuildData;

void ClothBakeData::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_data", "data"), &ClothBakeData::set_data);
	ClassDB::bind_method(D_METHOD("get_data"), &ClothBakeData::get_data);
	ADD_PROPERTY(PropertyInfo(Variant::PACKED_BYTE_ARRAY, "data", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_STORAGE), "set_data", "get_data");
}

PackedByteArray ClothBakeData::fingerprint(const Array &p_inputs) {
	int size = 0;
	if (encode_variant(p_inputs, nullptr, size) != OK || size <= 0) {
		return {};
	}
	PackedByteArray data;
	data.resize(size);
	if (encode_variant(p_inputs, data.ptrw(), size) != OK) {
		return {};
	}
	Ref<HashingContext> hash;
	hash.instantiate();
	hash->start(HashingContext::HASH_SHA256);
	hash->update(data);
	return hash->finish();
}

// Little-endian words. Reconstruct distance, hinge and volume constants
// from validated rest points instead of trusting serialized solver offsets.
void ClothBakeData::store(const PackedByteArray &p_key, const cloth_sim::Proxy &p_proxy) {
	const auto &t = *p_proxy.topology;
	size_t cross = 0;
	for (auto e : t.edges) {
		if (t.parent[e[0]] != e[1] && t.parent[e[1]] != e[0]) {
			++cross;
		}
	}
	const uint64_t size = 4 * (4 + 2 * p_proxy.order.size() + 2 * cross + 3 * t.triangles.size() + 10 * p_proxy.mapping.size());
	if (size > INT32_MAX - 32 || p_key.size() != 32) {
		return;
	}
	bytes.resize(size);
	auto *dst = bytes.ptrw();
	auto put = [&](int id) { dst += encode_uint32(id, dst); };
	// v2 did not distinguish welding from a successful lateral reduction.
	// Keep full-density bakes readable and disambiguate new reduction requests.
	put(p_proxy.reduction_fallback ? 3 : p_proxy.is_reduced ? 4
															: 5);
	put(int(p_proxy.order.size()));
	put(int(cross));
	put(int(t.triangles.size()));
	for (int i : p_proxy.order) {
		put(i);
	}
	for (int i : t.parent) {
		put(i);
	}
	for (auto e : t.edges) {
		if (t.parent[e[0]] != e[1] && t.parent[e[1]] != e[0]) {
			put(e[0]);
			put(e[1]);
		}
	}
	for (auto f : t.triangles) {
		for (auto i : f) {
			put(i);
		}
	}
	for (const auto &m : p_proxy.mapping) {
		put(m.representative);
		dst += encode_float(m.center_weight, dst);
		for (auto i : m.index) {
			put(i);
		}
		for (auto w : m.weight) {
			dst += encode_float(w, dst);
		}
	}
	bytes.append_array(fingerprint(Array{ p_key, bytes }));
}

bool ClothBakeData::load_proxy(const PackedByteArray &p_key, const cloth_sim::SurfaceInput &p_input, cloth_sim::Proxy &r_proxy) const {
	if (bytes.size() < 48 || p_key.size() != 32) {
		return false;
	}
	const auto *src = bytes.ptr();
	auto get = [&]() {
		int value = int(decode_uint32(src));
		src += 4;
		return value;
	};
	const int version = get();
	if (version < 2 || version > 5 || (version == 2 && p_input.reduction > p_input.weld)) {
		return false;
	}
	const int count = get(), cross = get(), faces = get();
	const int64_t vertices = p_input.vertices.size();
	if (count <= 0 || count > vertices || cross < 0 || faces < 0 || size_t(faces) > p_input.faces.size() || int64_t(cross) > int64_t(p_input.faces.size()) * 6) {
		return false;
	}
	if (bytes.size() != 48 + 4 * (2LL * count + 2LL * cross + 3LL * faces + 10 * vertices)) {
		return false;
	}
	if (fingerprint(Array{ p_key, bytes.slice(0, bytes.size() - 32) }) != bytes.slice(bytes.size() - 32)) {
		return false;
	}
	cloth_sim::Proxy result;
	result.reduction_fallback = version == 3;
	result.is_reduced = version == 4;
	std::vector<cloth_sim::Vec> rest;
	std::vector<bool> used(vertices);
	for (int i = 0; i < count; ++i) {
		int vertex = get();
		if (vertex < 0 || vertex >= vertices || used[vertex]) {
			return false;
		}
		used[vertex] = true;
		result.order.push_back(vertex);
		rest.push_back(p_input.vertices[vertex]);
	}
	std::vector<int> parents(count);
	for (int &p : parents) {
		p = get();
	}
	std::vector<Build::Edge> edges(cross);
	for (auto &e : edges) {
		for (int &i : e) {
			i = get();
		}
	}
	std::vector<Build::Triangle> triangles(faces);
	for (auto &f : triangles) {
		for (int &i : f) {
			i = get();
		}
	}
	result.mapping.resize(vertices);
	std::vector<double> center_sums(count);
	std::fill(rest.begin(), rest.end(), cloth_sim::Vec{});
	int vertex_index = 0;
	for (auto &m : result.mapping) {
		m.representative = get();
		if (m.representative < 0 || m.representative >= count) {
			return false;
		}
		m.center_weight = decode_float(src);
		src += 4;
		if (!std::isfinite(m.center_weight) || m.center_weight < 0 || m.center_weight > 1) {
			return false;
		}
		center_sums[m.representative] += m.center_weight;
		rest[m.representative] = rest[m.representative] + p_input.vertices[vertex_index++] * m.center_weight;
		for (int &i : m.index) {
			i = get();
			if (i < 0 || i >= count) {
				return false;
			}
		}
		float sum = 0;
		for (float &w : m.weight) {
			w = decode_float(src);
			src += 4;
			if (!std::isfinite(w) || w < 0 || w > 1) {
				return false;
			}
			sum += w;
		}
		if (!Math::is_equal_approx(sum, 1.0f)) {
			return false;
		}
	}
	for (double sum : center_sums) {
		if (std::abs(sum - 1.0) > 1e-5) {
			return false;
		}
	}
	result.topology = Build::build(rest, parents, edges, triangles, {}, result.is_reduced && !p_input.staged ? Build::ROOT_DEPTH : Build::TEAM_DEPTH);
	if (!result.topology) {
		return false;
	}
	r_proxy = std::move(result);
	return true;
}
