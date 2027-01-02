/**************************************************************************/
/*  simulation_group.h                                                    */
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
struct CollisionStats {
	int64_t candidates = 0, point_face = 0, edge_edge = 0, intersections = 0, oversized = 0;
	int64_t overflow_passes = 0, parallel_ranges = 0, prediction_ranges = 0, broadphase_builds = 0, narrow_visits = 0;
	bool residual_measured = false;
	float peak = 0, residual = 0, grid_cell_size = 0, source_grid_cell_size = 0;
};
struct SimulationPiece {
	Chain *chain = nullptr;
	const Input *input = nullptr;
	Vec offset;
	double delta = 0;
	bool self_collision = false;
	bool split_prediction = true;
	bool split_contacts = true;
	bool measure_residual = false;
	// Nonempty for explicitly frozen pieces. World-aligned proxy positions
	// are supplied by the scene sampler without mutating the integrator.
	std::vector<Vec> held_pose;
	float thickness = 0.005f;
	float cloth_mass = 0;
	int capacity = 65536;
	int partner = -1;
	bool two_way = false;
	CollisionStats stats;
};
struct SimulationGroup {
	// A dispatch is synchronous. No worker observes engine resources or scene nodes.
	static void advance(std::vector<SimulationPiece> &pieces, Dispatch dispatch = nullptr, uint64_t *contact_usec = nullptr);
};
} // namespace cloth_sim
