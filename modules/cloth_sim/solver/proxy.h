/**************************************************************************/
/*  proxy.h                                                               */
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

#include "chain.h"

namespace cloth_sim {
// A build request owns all of its data. Worker threads never dereference a scene object.
struct SurfaceInput {
	std::vector<Vec> vertices;
	std::vector<ClothBuildData::Triangle> faces;
	std::vector<int> pins;
	float weld = 0, reduction = 0;
	bool staged = false;
};

struct Proxy {
	struct Mapping {
		int representative = 0;
		// Contribution to the animated center, independent of render weights.
		float center_weight = 0;
		std::array<int, 4> index{};
		std::array<float, 4> weight{ 1, 0, 0, 0 };
	};
	std::shared_ptr<const ClothBuildData> topology;
	std::vector<int> order;
	std::vector<Mapping> mapping;
	bool reduction_fallback = false;
	bool is_reduced = false;
	bool build(const SurfaceInput &input);
};
// Runtime frames stay with the instance, never with the shared bake.
struct ProxyFrames {
	std::vector<Vec> from_normal, to_normal;
	std::vector<Rotation> rotation;
	void update(const ClothBuildData &topology, const std::vector<Vec> &pose, const std::vector<Vec> &display);
	Vec map(const Proxy::Mapping &mapping, Vec point, const std::vector<Vec> &pose, const std::vector<Vec> &display) const;
};
} // namespace cloth_sim
