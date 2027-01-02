/**************************************************************************/
/*  cloth_target.h                                                        */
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

#include "../solver/proxy.h"
#include "dynamic_surface_writer.h"

#include "scene/resources/3d/skin.h"

#include <atomic>

class MeshInstance3D;
class Skeleton3D;

// Borrowed registry, owned by live targets. Resource changes invalidate all
// variants, but do not mutate snapshots already used by pending builds.
struct ClothSource : public RefCounted {
	struct Key {
		real_t scale = 0;
		Array inputs;

		bool matches(const Key &p_other) const {
			return Math::is_equal_approx(scale, p_other.scale) && inputs == p_other.inputs;
		}
	};
	struct VariantData {
		Key key;
		std::weak_ptr<const cloth_sim::Proxy> proxy;
		std::vector<int> selected;
	};
	DynamicSurfaceWriter snapshot;
	std::vector<VariantData> variants;
	std::atomic_bool dirty{ false };
	ObjectID id;
	static void check_released();
	const VariantData *find_variant(const Key &p_key);
	void invalidate() { dirty.store(true); }
	~ClothSource();
};

// Shared only by cloth pieces controlling the same MeshInstance3D.
struct ClothTarget {
	struct Part {
		ObjectID id;
		std::shared_ptr<ClothTarget> target;
		Transform3D local;
	};
	std::vector<Part> parts;
	Error join(const Vector<MeshInstance3D *> &targets, bool gpu, bool snapshot_only);
	Error materialize();
	int private_bind = 0;
	Error sample_parts(MeshInstance3D *root, bool initial);
	Ref<Mesh> source;
	Ref<ClothSource> decoded;
	bool shared_source_hit = false;
	Ref<ArrayMesh> output;
	Ref<Skin> explicit_skin, skin, private_skin;
	NodePath path;
	ObjectID rig_id;
	Vector<Transform3D> matrices;
	DynamicSurfaceWriter writer;
	Vector<ObjectID> members;
	bool published = false;
	uint64_t submissions = 0;
	uint64_t registration = 0;
	bool has_skin_frames = false;
	Quaternion skin_rotation(int p_source) const;
	Error prepare(MeshInstance3D *p_target, bool p_snapshot_only = false, bool p_gpu = false);
	Error sample(MeshInstance3D *p_target, bool *r_unchanged = nullptr);
	bool matches(MeshInstance3D *p_target) const;
	void restore(MeshInstance3D *p_target);
	void publish(MeshInstance3D *p_target);
	Error commit(MeshInstance3D *p_target);
};
