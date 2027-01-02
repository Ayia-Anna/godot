/**************************************************************************/
/*  cloth_collider_3d.cpp                                                 */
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

#include "cloth_collider_3d.h"

#include "cloth_space.h"

#include "core/object/class_db.h"
#include "scene/3d/skeleton_3d.h"
#include "scene/resources/3d/world_3d.h"

void ClothCollider3D::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_symmetry"), &ClothCollider3D::get_symmetry);
	ClassDB::bind_method(D_METHOD("set_symmetry", "value"), &ClothCollider3D::set_symmetry);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "symmetry", PROPERTY_HINT_ENUM, "None,X,Y,Z,XYZ"), "set_symmetry", "get_symmetry");
	ClassDB::bind_method(D_METHOD("set_center", "value"), &ClothCollider3D::set_center);
	ClassDB::bind_method(D_METHOD("get_center"), &ClothCollider3D::get_center);
	ADD_PROPERTY(PropertyInfo(Variant::VECTOR3, "center"), "set_center", "get_center");
	ClassDB::bind_method(D_METHOD("set_axis", "value"), &ClothCollider3D::set_axis);
	ClassDB::bind_method(D_METHOD("get_axis"), &ClothCollider3D::get_axis);
	ClassDB::bind_method(D_METHOD("set_centered", "value"), &ClothCollider3D::set_centered);
	ClassDB::bind_method(D_METHOD("get_centered"), &ClothCollider3D::get_centered);
	ClassDB::bind_method(D_METHOD("set_reversed", "value"), &ClothCollider3D::set_reversed);
	ClassDB::bind_method(D_METHOD("get_reversed"), &ClothCollider3D::get_reversed);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "axis", PROPERTY_HINT_ENUM, "X,Y,Z"), "set_axis", "get_axis");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "centered"), "set_centered", "get_centered");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "reversed"), "set_reversed", "get_reversed");

	ClassDB::bind_method(D_METHOD("set_enabled", "enabled"), &ClothCollider3D::set_enabled);
	ClassDB::bind_method(D_METHOD("is_enabled"), &ClothCollider3D::is_enabled);
	ClassDB::bind_method(D_METHOD("set_shape", "value"), &ClothCollider3D::set_shape);
	ClassDB::bind_method(D_METHOD("get_shape"), &ClothCollider3D::get_shape);
	ClassDB::bind_method(D_METHOD("set_radius", "value"), &ClothCollider3D::set_radius);
	ClassDB::bind_method(D_METHOD("get_radius"), &ClothCollider3D::get_radius);
	ClassDB::bind_method(D_METHOD("set_end_radius", "value"), &ClothCollider3D::set_end_radius);
	ClassDB::bind_method(D_METHOD("get_end_radius"), &ClothCollider3D::get_end_radius);
	ClassDB::bind_method(D_METHOD("set_segment_length", "value"), &ClothCollider3D::set_segment_length);
	ClassDB::bind_method(D_METHOD("get_segment_length"), &ClothCollider3D::get_segment_length);
	ClassDB::bind_method(D_METHOD("set_bone_name", "value"), &ClothCollider3D::set_bone_name);
	ClassDB::bind_method(D_METHOD("get_bone_name"), &ClothCollider3D::get_bone_name);

	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "enabled"), "set_enabled", "is_enabled");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "shape", PROPERTY_HINT_ENUM, "Sphere,Capsule,Plane"), "set_shape", "get_shape");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "radius", PROPERTY_HINT_RANGE, "0,100,0.001,suffix:m"), "set_radius", "get_radius");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "end_radius", PROPERTY_HINT_RANGE, "0,100,0.001,suffix:m"), "set_end_radius", "get_end_radius");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "segment_length", PROPERTY_HINT_RANGE, "0,100,0.001,suffix:m"), "set_segment_length", "get_segment_length");
	ADD_PROPERTY(PropertyInfo(Variant::STRING_NAME, "bone_name"), "set_bone_name", "get_bone_name");
}

void ClothCollider3D::set_shape(int p_shape) {
	ERR_FAIL_INDEX(p_shape, 3);
	if (shape != p_shape) {
		shape = p_shape;
		notify_property_list_changed();
		update_gizmos();
	}
}

void ClothCollider3D::_validate_property(PropertyInfo &p_property) const {
	const StringName &name = p_property.name;
	const bool capsule_only = name == "segment_length" || name == "axis" || name == "end_radius" || name == "centered" || name == "reversed";
	if ((shape != cloth_sim::ContactShape::CAPSULE && capsule_only) || (shape == cloth_sim::ContactShape::PLANE && name == "radius")) {
		p_property.usage &= ~PROPERTY_USAGE_EDITOR;
	}
}

void ClothCollider3D::set_radius(float p_value) {
	if (Math::is_finite(p_value)) {
		radius = MAX(p_value, 0.0f);
	}
}

void ClothCollider3D::set_end_radius(float p_value) {
	if (Math::is_finite(p_value)) {
		end_radius = MAX(p_value, 0.0f);
	}
}

void ClothCollider3D::set_segment_length(float p_value) {
	if (Math::is_finite(p_value)) {
		segment_length = MAX(p_value, 0.0f);
	}
}

bool ClothCollider3D::sample(Skeleton3D *p_rig, const Vector3 &p_origin, cloth_sim::ContactShape &r_shape, bool p_mirror) const {
	if (!enabled || !is_inside_tree() || (p_rig && get_world_3d() != p_rig->get_world_3d())) {
		return false;
	}
	r_shape.id = get_instance_id();
	Transform3D world = get_global_transform();
	if (!bone_name.is_empty()) {
		const int bone = p_rig ? p_rig->find_bone(bone_name) : -1;
		if (bone < 0) {
			return false;
		}
		world = p_rig->get_global_transform() * p_rig->get_bone_global_pose(bone) * get_transform();
	}
	if (p_mirror) {
		if (!symmetry || Math::abs(get_transform().basis.determinant()) < CMP_EPSILON) {
			return false;
		}
		Vector3 signs(1, 1, 1);
		if (symmetry == 4) {
			signs = -signs;
		} else {
			signs[symmetry - 1] = -1;
		}
		world = world * get_transform().affine_inverse() * Transform3D(Basis::from_scale(signs), {}) * get_transform();
		r_shape.id ^= (uint64_t(1) << 63);
	}
	const bool capsule = shape == cloth_sim::ContactShape::CAPSULE;
	const Vector3 direction = world.basis.get_column(capsule ? axis : shape == cloth_sim::ContactShape::SPHERE ? 0
																											   : 1) *
			(capsule && reversed ? -1 : 1);
	const float scale = direction.length();
	if (!world.is_finite() || scale < CMP_EPSILON) {
		return false;
	}
	const Vector3 pivot = world.xform(center) - p_origin;
	Vector3 start = pivot - (capsule && centered ? direction * (segment_length * 0.5f) : Vector3());
	Vector3 end = start + direction * segment_length;
	r_shape.kind = cloth_sim::ContactShape::Kind(shape);
	r_shape.a = cloth_sim::pack(start);
	r_shape.b = cloth_sim::pack(shape == cloth_sim::ContactShape::PLANE ? direction.normalized() : end);
	if (capsule && Math::abs(world.basis.determinant()) > CMP_EPSILON) {
		r_shape.orientation = cloth_sim::pack_rotation(world.basis.get_rotation_quaternion());
	}
	r_shape.radius = radius * scale;
	r_shape.end_radius = end_radius * scale;
	return true;
}
