/**************************************************************************/
/*  cloth_environment.h                                                   */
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

#include "../solver/chain.h"

#include "scene/3d/node_3d.h"
#include "scene/resources/curve.h"

class ClothWindZone3D : public Node3D {
	GDCLASS(ClothWindZone3D, Node3D);

public:
	enum Mode { GLOBAL_DIRECTION = 0,
		SPHERE_DIRECTION = 1,
		BOX_DIRECTION = 2,
		SPHERE_RADIAL = 3 };

private:
	Mode mode = GLOBAL_DIRECTION;
	Ref<Curve> attenuation;
	bool additive = false;
	Vector3 box_size = Vector3(2, 2, 2);
	int turbulence_seed = 0;
	float strength = 5;
	float turbulence = 1;
	float radius = 1;
	bool enabled = true;

protected:
	void _notification(int p_what);
	static void _bind_methods();
	void _validate_property(PropertyInfo &p_property) const;

public:
	void set_mode(Mode p_mode) {
		if (mode != p_mode && p_mode >= GLOBAL_DIRECTION && p_mode <= SPHERE_RADIAL) {
			mode = p_mode;
			notify_property_list_changed();
			update_gizmos();
		}
	}
	Mode get_mode() const { return mode; }
	void set_attenuation(const Ref<Curve> &p_curve) { attenuation = p_curve; }
	Ref<Curve> get_attenuation() const { return attenuation; }
	void set_additive(bool p_value) { additive = p_value; }
	bool get_additive() const { return additive; }
	void set_box_size(Vector3 p_value) { box_size = p_value; }
	Vector3 get_box_size() const { return box_size; }
	void set_turbulence_seed(int p_value) { turbulence_seed = p_value; }
	int get_turbulence_seed() const { return turbulence_seed; }

	void set_strength(float p_value) {
		if (!Math::is_finite(p_value)) {
			return;
		}
		strength = CLAMP(p_value, 0.0f, 100.0f);
	}
	float get_strength() const { return strength; }
	void set_turbulence(float p_value) {
		if (!Math::is_finite(p_value)) {
			return;
		}
		turbulence = CLAMP(p_value, 0.0f, 1.0f);
	}
	float get_turbulence() const { return turbulence; }
	void set_radius(float p_value) {
		if (!Math::is_finite(p_value)) {
			return;
		}
		radius = CLAMP(p_value, 0.0f, 1000.0f);
	}
	float get_radius() const { return radius; }
	void set_enabled(bool p_value) { enabled = p_value; }
	bool get_enabled() const { return enabled; }

	bool sample(const Vector3 &p_at, Vector3 &r_force, real_t &r_volume) const;
};

struct ClothEnvironment {
	static void apply_clock(cloth_sim::Settings &settings, bool project, bool unscaled = false);
	static int split_threshold(int local, bool project);
	bool discover_wind = false;
	static Transform3D anchor_delta(const Transform3D &p_motion, const Vector3 &p_previous_origin, real_t p_inertia);
	enum Visibility { ACTIVE,
		RESET,
		KEEP,
		DISTANT };
	Visibility state = ACTIVE;
	float weight = 1;

	Visibility evaluate(Node3D *p_owner, const Vector3 &p_center, const AABB &p_world_bounds, int p_mode, const NodePath &p_reference, float p_distance, float p_fade, const NodePath &p_notifier);
	cloth_sim::WindZones wind(Node3D *p_owner, const NodePath &p_path, const TypedArray<NodePath> &p_extra, const Vector3 &p_center);
};

VARIANT_ENUM_CAST(ClothWindZone3D::Mode);
