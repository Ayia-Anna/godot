/**************************************************************************/
/*  wind.cpp                                                              */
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

namespace cloth_sim {

// Continuous gradient noise with a repeatable integer lattice. This keeps
// the kernel independent of engine math and random-number state.
static float gradient(int x, int y, float dx, float dy) {
	uint32_t h = uint32_t(x) * 0x9e3779b1u + uint32_t(y) * 0x85ebca77u;
	h = (h ^ (h >> 16)) * 0x7feb352du;
	h ^= h >> 15;
	return ((h & 1) ? dx : -dx) + ((h & 2) ? dy : -dy);
}
static float noise(float x, float y) {
	int i = int(std::floor(x)), j = int(std::floor(y));
	x -= i;
	y -= j;
	auto smooth = [](float t) { return t * t * t * (t * (t * 6 - 15) + 10); };
	auto row = [&](int k, float v) { return gradient(i, k, x, v) * (1 - smooth(x)) + gradient(i + 1, k, x - 1, v) * smooth(x); };
	return row(j, y) * (1 - smooth(y)) + row(j + 1, y - 1) * smooth(y);
}

void Chain::prepare_wind(const Input &input, Vec velocity, float h) {
	if (settings.motion_wind_strength <= 0.01f && std::none_of(input.wind.begin(), input.wind.end(), [](const Wind &w) { return w.id != 0; })) {
		root_wind.clear();
		wind_clocks = {};
		return;
	}
	root_wind.assign(particles.size(), Vec{});
	const auto previous_clocks = wind_clocks;
	wind_clocks = {};
	for (int slot = 0; slot < 5; ++slot) {
		Wind zone;
		if (slot < 4) {
			zone = input.wind[slot];
		} else if (settings.motion_wind_strength > 0.01f) {
			zone = { UINT64_MAX, velocity * (-settings.motion_wind_strength), 1, 0 };
		}
		if (!zone.id) {
			continue;
		}
		const float strength = zone.force.length();
		if (!std::isfinite(strength)) {
			continue;
		}
		auto &clock = wind_clocks[slot];
		clock.id = zone.id;
		for (const auto &old : previous_clocks) {
			if (old.id == zone.id) {
				clock.time = old.time;
				break;
			}
		}
		const float ratio = strength / 7.5f;
		clock.time += std::min(1.5f, (0.2f + 0.5f * ratio) * settings.wind_frequency) * h;
		if (clock.time > 10000) {
			clock.time -= 20000;
		}
		if (strength < 0.01f || settings.wind_influence <= 0) {
			continue;
		}
		const Vec forward = zone.force * (1 / strength);
		const Vec right = forward.cross(std::abs(forward.y) < 0.99f ? Vec{ 0, 1, 0 } : Vec{ 1, 0, 0 }).unit({});
		const Vec up = right.cross(forward);
		const float turbulence = settings.wind_turbulence * zone.turbulence;
		for (int i = 0; i < int(particles.size()); ++i) {
			if (topology->parent[i] >= 0) {
				continue;
			}
			if (turbulence <= 0) {
				root_wind[i] = root_wind[i] + zone.force;
				continue;
			}
			// Share phase along a root path. A stable seed makes replays deterministic.
			const float phase = (zone.seed % 4096 + 1) * 4.19230645f + i * 0.23963f * (1 - settings.wind_synchronization);
			const float blend = settings.wind_blend;
			// A scalar broadcast to both axes makes noise(x,y) and noise(y,x)
			// identical. Offset yaw deterministically without breaking root sync.
			const float second = phase + 1.57079633f;
			const float sine = std::sin(phase + clock.time * 10);
			const float q = phase + clock.time * 2.3132f;
			const float r = second + clock.time * 2.3132f;
			const float wave = sine * (1 - blend) + noise(q, r) * 2.3f * blend;
			const float lateral = std::sin(second + clock.time * 10) * (1 - blend) + noise(r, q) * 2.3f * blend;
			const float pitch = wave * 0.78539816f * turbulence;
			const float yaw = lateral * 0.78539816f * turbulence * (0.1f + 0.4f * blend);
			const Vec dir = (forward * std::cos(yaw) + right * std::sin(yaw)) * std::cos(pitch) + up * std::sin(pitch);
			const float speed = strength * std::max(0.0f, 1 - std::clamp((wave + 1) * 0.5f, 0.0f, 1.0f) * std::max(0.0f, 1 - ratio) * turbulence);
			root_wind[i] = root_wind[i] + dir * speed;
		}
	}
}
} // namespace cloth_sim
