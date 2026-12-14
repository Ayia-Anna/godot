/**************************************************************************/
/*  ayionphos_gi_volume_gizmo_plugin.cpp                                  */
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

#include "ayionphos_gi_volume_gizmo_plugin.h"

#include "editor/editor_node.h"
#include "editor/editor_string_names.h"
#include "editor/scene/3d/gizmos/gizmo_3d_helper.h"
#include "scene/3d/ayionphos_gi_volume.h"

AyionphosGIVolumeGizmoPlugin::AyionphosGIVolumeGizmoPlugin() {
	helper.instantiate();
	create_material("ayionphos_gi_volume_material", Color(0.25f, 0.92f, 0.65f, 0.85f));
	create_icon_material("ayionphos_gi_volume_icon", EditorNode::get_singleton()->get_editor_theme()->get_icon(SNAME("GizmoVoxelGI"), EditorStringName(EditorIcons)));
	create_handle_material("handles");
}

bool AyionphosGIVolumeGizmoPlugin::has_gizmo(Node3D *p_spatial) {
	return Object::cast_to<AyionphosGIVolume>(p_spatial) != nullptr;
}

String AyionphosGIVolumeGizmoPlugin::get_gizmo_name() const {
	return "AyionphosGIVolume";
}

int AyionphosGIVolumeGizmoPlugin::get_priority() const {
	return -1;
}

String AyionphosGIVolumeGizmoPlugin::get_handle_name(const EditorNode3DGizmo *p_gizmo, int p_id, bool p_secondary) const {
	return helper->box_get_handle_name(p_id);
}

Variant AyionphosGIVolumeGizmoPlugin::get_handle_value(const EditorNode3DGizmo *p_gizmo, int p_id, bool p_secondary) const {
	AyionphosGIVolume *vol = Object::cast_to<AyionphosGIVolume>(p_gizmo->get_node_3d());
	return vol->get_size();
}

void AyionphosGIVolumeGizmoPlugin::begin_handle_action(const EditorNode3DGizmo *p_gizmo, int p_id, bool p_secondary) {
	helper->initialize_handle_action(get_handle_value(p_gizmo, p_id, p_secondary), p_gizmo->get_node_3d()->get_global_transform());
}

void AyionphosGIVolumeGizmoPlugin::set_handle(const EditorNode3DGizmo *p_gizmo, int p_id, bool p_secondary, Camera3D *p_camera, const Point2 &p_point) {
	AyionphosGIVolume *vol = Object::cast_to<AyionphosGIVolume>(p_gizmo->get_node_3d());
	Vector3 sg[2];
	helper->get_segment(p_camera, p_point, sg);

	Vector3 size = vol->get_size();
	Vector3 position;
	helper->box_set_handle(sg, p_id, size, position);
	vol->set_size(size);
	vol->set_global_position(position);
}

void AyionphosGIVolumeGizmoPlugin::commit_handle(const EditorNode3DGizmo *p_gizmo, int p_id, bool p_secondary, const Variant &p_restore, bool p_cancel) {
	helper->box_commit_handle(TTR("Change AyionphosGI Volume Size"), p_cancel, p_gizmo->get_node_3d());
}

void AyionphosGIVolumeGizmoPlugin::redraw(EditorNode3DGizmo *p_gizmo) {
	p_gizmo->clear();

	if (p_gizmo->is_selected()) {
		AyionphosGIVolume *vol = Object::cast_to<AyionphosGIVolume>(p_gizmo->get_node_3d());
		Ref<Material> material = get_material("ayionphos_gi_volume_material", p_gizmo);
		AABB aabb = vol->get_aabb();

		Vector<Vector3> lines;
		for (int i = 0; i < 12; i++) {
			Vector3 a, b;
			aabb.get_edge(i, a, b);
			lines.push_back(a);
			lines.push_back(b);
		}
		p_gizmo->add_lines(lines, material);

		Vector<Vector3> handles = helper->box_get_handles(vol->get_size());
		p_gizmo->add_handles(handles, get_material("handles"));
	}

	Ref<Material> icon = get_material("ayionphos_gi_volume_icon", p_gizmo);
	p_gizmo->add_unscaled_billboard(icon, 0.05);
}
