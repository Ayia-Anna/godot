/**************************************************************************/
/*  ayionphos_gi_volume.h                                                 */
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

#include "core/io/resource.h"
#include "scene/3d/node_3d.h"

class Material;
class ShaderMaterial;
class Mesh;

class AyionphosGIData : public Resource {
	GDCLASS(AyionphosGIData, Resource);

	AABB local_bounds;
	Vector3i grid_size;
	Vector3i brick_grid_size;
	Vector3i atlas_bricks;
	float voxel_size = 0.08f;

	PackedByteArray indirection_data;
	PackedByteArray coarse_sdf_data;
	PackedByteArray sdf_atlas_data;
	PackedByteArray surface_voxels_data;

	void _set_data(const Dictionary &p_data);
	Dictionary _get_data() const;

protected:
	static void _bind_methods();

public:
	void allocate(
			const AABB &p_local_bounds,
			const Vector3i &p_grid_size,
			const Vector3i &p_brick_grid_size,
			const Vector3i &p_atlas_bricks,
			float p_voxel_size,
			const PackedByteArray &p_indirection_data,
			const PackedByteArray &p_coarse_sdf_data,
			const PackedByteArray &p_sdf_atlas_data,
			const PackedByteArray &p_surface_voxels_data);

	AABB get_local_bounds() const { return local_bounds; }
	Vector3i get_grid_size() const { return grid_size; }
	Vector3i get_brick_grid_size() const { return brick_grid_size; }
	Vector3i get_atlas_bricks() const { return atlas_bricks; }
	float get_voxel_size() const { return voxel_size; }
	const PackedByteArray &get_indirection_data() const { return indirection_data; }
	const PackedByteArray &get_coarse_sdf_data() const { return coarse_sdf_data; }
	const PackedByteArray &get_sdf_atlas_data() const { return sdf_atlas_data; }
	const PackedByteArray &get_surface_voxels_data() const { return surface_voxels_data; }
	bool is_valid_data() const { return !surface_voxels_data.is_empty() && grid_size.x > 0; }

	AyionphosGIData();
	~AyionphosGIData();
};

class MeshInstance3D;

class AyionphosGIVolume : public Node3D {
	GDCLASS(AyionphosGIVolume, Node3D);

public:
	enum DynamicMaterialMode {
		DYNAMIC_MATERIAL_AUTO,
		DYNAMIC_MATERIAL_CACHED,
		DYNAMIC_MATERIAL_REALTIME,
		DYNAMIC_MATERIAL_MANUAL,
	};

	typedef void (*BakeBeginFunc)();
	typedef bool (*BakeStepFunc)(int, const String &);
	typedef void (*BakeEndFunc)();

private:
	RID volume_rid;
	Vector3 size = Vector3(16.0f, 8.0f, 16.0f);
	float voxel_size = 0.08f;
	int memory_budget_mb = 32;
	Ref<AyionphosGIData> data;

	struct PlotMesh {
		Ref<Material> override_material;
		Vector<Ref<Material>> instance_materials;
		Ref<Mesh> mesh;
		Transform3D local_xform;
	};

	struct DynamicGridState;
	DynamicGridState *dynamic_state = nullptr;

	void _find_meshes(Node *p_at_node, const AABB &p_bounds, List<PlotMesh> &r_plot_meshes);
	void _sync_data_to_server();
	void _on_data_changed();
	void _on_dynamic_mesh_changed(ObjectID p_mesh_id);
	void _clear_dynamic_state(bool p_keep_policies = false);
	void _inject_dynamic_meshes_full(const TypedArray<MeshInstance3D> &p_meshes);
	void _update_server_state();

protected:
	void _notification(int p_what);
	static void _bind_methods();

public:
	static BakeBeginFunc bake_begin_function;
	static BakeStepFunc bake_step_function;
	static BakeEndFunc bake_end_function;

	void set_size(const Vector3 &p_size);
	Vector3 get_size() const { return size; }

	void set_voxel_size(float p_voxel_size);
	float get_voxel_size() const { return voxel_size; }

	void set_memory_budget_mb(int p_mb);
	int get_memory_budget_mb() const { return memory_budget_mb; }

	void set_data(const Ref<AyionphosGIData> &p_data);
	Ref<AyionphosGIData> get_data() const { return data; }

	AABB get_aabb() const { return AABB(-size * 0.5f, size); }

	void inject_dynamic_meshes(const TypedArray<MeshInstance3D> &p_meshes);
	void set_dynamic_material_update(const Ref<ShaderMaterial> &p_material, DynamicMaterialMode p_mode, int p_hz = 15);
	void refresh_dynamic_material(const Ref<ShaderMaterial> &p_material);
	Dictionary get_dynamic_material_stats() const;
	void bake(Node *p_from_node = nullptr);

	PackedStringArray get_configuration_warnings() const override;

	AyionphosGIVolume();
	~AyionphosGIVolume();
};

VARIANT_ENUM_CAST(AyionphosGIVolume::DynamicMaterialMode);
