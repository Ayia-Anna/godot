/**************************************************************************/
/*  dynamic_surface_writer.h                                              */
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

#include "scene/resources/mesh.h"

// CPU data is indexed in source surface order, even for unindexed input.
class DynamicSurfaceWriter {
	// Created and encoded on the main thread. Only the source snapshot
	// retains the packed template after materialization.
	struct InitialSurface {
		Array arrays;
		RenderingServerTypes::SurfaceData data;
	};
	struct Surface {
		int start = 0;
		bool authored = false;
		Vector<Vector3> vertices, normals, tan, bitan, sums;
		Vector<float> tangents, bind_tangents, animated_tangents;
		std::shared_ptr<InitialSurface> initial;
		Vector<Vector2> uv;
		Vector<int> indices, bones;
		Vector<float> weights;
		Vector<uint8_t> buffer, submitted, original_skin, skin_buffer, submitted_skin;
		struct Morph {
			Vector<Vector3> vertices, normals;
			Vector<float> tangents;
		};
		std::vector<Morph> morphs;
		Vector<Vector3> morphed, morphed_normals, shape_delta;
		Vector<float> morphed_tangents;
		// Shape shading is evaluated after the simulation pose.
		Vector<Vector3> display_normals, pose_tangents;
		void update_frame(const float *p_mask = nullptr, const Vector3 *p_normals = nullptr);
	};
	std::vector<Surface> surfaces;

public:
	std::vector<cloth_sim::ClothBuildData::Triangle> triangles;
	PackedVector3Array rest, positions, normals, animated, animated_normals;
	bool skinned = false;
	Vector<float> simulated;
	// Per-output deformation of authored normals and UV tangent frames.
	std::vector<Quaternion> frame_delta;
	bool gpu = false, normalized_shapes = false, use_partial_upload = false;
	Vector<float> morph_weights;
	Transform3D rigid_inverse;
	int rigid_slot = 0, rigid_bind = 0;
	int64_t uploaded = 0;
	int64_t upload_bytes() const { return uploaded; }
	int surface_count() const { return int(surfaces.size()); }
	Array build_inputs() const;
	Error materialize(const Ref<Mesh> &p_source, Ref<ArrayMesh> &r_target);
	Quaternion skin_rotation(int p_source) const;
	Error sample(const Vector<Transform3D> &p_matrices);
	AABB bounds;
	Error create(const Ref<Mesh> &p_source, Ref<ArrayMesh> &r_target, bool p_snapshot_only = false);
	Vector3 *begin_composition();
	Error pack();
	Error commit(ArrayMesh *p_target);
};
