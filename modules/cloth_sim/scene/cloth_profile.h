/**************************************************************************/
/*  cloth_profile.h                                                       */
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

#include "scene/resources/curve.h"

#include <bitset>

class ClothProfile : public Resource {
	GDCLASS(ClothProfile, Resource);

public:
	enum Parameter {
		GRAVITY,
		GRAVITY_FALLOFF,
		DAMPING,
		WORLD_INERTIA,
		LOCAL_INERTIA,
		PARTICLE_SPEED_LIMIT,
		TETHER_COMPRESSION,
		DISTANCE_STIFFNESS,
		ANGLE_RECOVERY_STIFFNESS,
		ANGLE_LIMIT,
		MAX_DISPLACEMENT,
		BACKSTOP_RADIUS,
		SPRING_STIFFNESS,
		SPRING_MAX_OFFSET,
		PARTICLE_RADIUS,
		FRICTION,
		SPRING_NORMAL_RATIO,
		WORLD_ANGULAR_SPEED_LIMIT,
		BENDING,
		WIND_INFLUENCE,
		WIND_DEPTH_FALLOFF,
		WIND_FREQUENCY,
		WIND_TURBULENCE,
		WIND_BLEND,
		WIND_SYNCHRONIZATION,
		MOTION_WIND_STRENGTH,
		ANGLE_LIMIT_STIFFNESS,
		ANGLE_GRAVITY_FALLOFF,
		RESTORATION_ATTENUATION,
		MOTION_STIFFNESS,
		BACKSTOP_DISTANCE,
		ANIMATION_POSE_RATIO,
		DEPTH_INERTIA,
		MOVEMENT_SMOOTHING,
		WORLD_LINEAR_SPEED_LIMIT,
		LOCAL_LINEAR_SPEED_LIMIT,
		LOCAL_ANGULAR_SPEED_LIMIT,
		CENTRIFUGAL_ACCELERATION,
		TELEPORT_MODE,
		TELEPORT_DISTANCE,
		TELEPORT_ROTATION,
		SPRING_NOISE,
		NORMAL_AXIS,
		SPRING_CONTACT_LIMIT,
		SCALAR_COUNT,
		GRAVITY_DIRECTION = SCALAR_COUNT,
		EDGE_COLLISION,
		COLLISION_ENABLED,
		PARAMETER_COUNT
	};

	using Overrides = std::bitset<PARAMETER_COUNT>;

private:
	cloth_sim::Settings settings;

	Ref<Curve> curves[9];
	void bake_curves();

protected:
	static void _bind_methods();

public:
	void set_gravity_direction(const Vector3 &p_direction);
	Vector3 get_gravity_direction() const;
	void set_collision_enabled(bool p_value) {
		if (settings.collision_enabled != p_value) {
			settings.collision_enabled = p_value;
			emit_changed();
		}
	}
	bool get_collision_enabled() const { return settings.collision_enabled; }
	void set_edge_collision(bool p_value) {
		settings.edge_collision = p_value;
		emit_changed();
	}
	bool get_edge_collision() const { return settings.edge_collision; }
	static void set_instance_parameter(int p_index, float p_value, const Ref<ClothProfile> &p_profile, Overrides &r_overrides, cloth_sim::Settings &r_settings);
	static float read_parameter(int p_index, const cloth_sim::Settings &p_settings);
	void set_parameter(int p_index, float p_value);
	void set_option(int p_index, int p_value) { set_parameter(p_index, p_value); }
	int get_option(int p_index) const { return int(get_parameter(p_index)); }
	float get_parameter(int p_index) const;
	void set_depth_curve(int p_index, const Ref<Curve> &p_curve);
	Ref<Curve> get_depth_curve(int p_index) const;

	static Dictionary save_overrides(const Object *p_owner, const Overrides &p_overrides);
	static void load_overrides(Object *p_owner, const Dictionary &p_values, Overrides &r_overrides);
	static PropertyInfo scalar_property(int p_index);
	static StringName parameter_name(int p_index);
	static int find_parameter(const StringName &p_name);
	static void apply(const Ref<ClothProfile> &p_profile, const Overrides &p_overrides, cloth_sim::Settings &r_settings);
};
