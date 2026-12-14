/**************************************************************************/
/*  ayionphos_gi_volume_editor_plugin.cpp                                 */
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

#include "ayionphos_gi_volume_editor_plugin.h"

#include "core/io/resource_saver.h"
#include "core/object/callable_mp.h"
#include "editor/editor_interface.h"
#include "editor/editor_node.h"
#include "editor/editor_string_names.h"
#include "editor/file_system/editor_file_system.h"
#include "editor/gui/editor_file_dialog.h"
#include "scene/gui/box_container.h"
#include "scene/gui/button.h"
#include "scene/main/scene_tree.h"

EditorProgress *AyionphosGIVolumeEditorPlugin::tmp_progress = nullptr;

void AyionphosGIVolumeEditorPlugin::bake_func_begin() {
	ERR_FAIL_COND(tmp_progress != nullptr);
	tmp_progress = memnew(EditorProgress("bake_ayionphos_gi", TTR("Bake AyionphosGI Volume"), 1000, true));
}

bool AyionphosGIVolumeEditorPlugin::bake_func_step(int p_progress, const String &p_description) {
	ERR_FAIL_NULL_V(tmp_progress, false);
	return tmp_progress->step(p_description, p_progress, false);
}

void AyionphosGIVolumeEditorPlugin::bake_func_end() {
	ERR_FAIL_NULL(tmp_progress);
	memdelete(tmp_progress);
	tmp_progress = nullptr;
}

void AyionphosGIVolumeEditorPlugin::_bake() {
	if (!volume) {
		return;
	}
	Ref<AyionphosGIData> existing = volume->get_data();
	if (existing.is_null() || !existing->get_path().is_resource_file()) {
		String path;
		if (get_tree() && get_tree()->get_edited_scene_root()) {
			path = get_tree()->get_edited_scene_root()->get_scene_file_path();
		}
		if (path.is_empty()) {
			path = "res://" + volume->get_name() + "_aygi.res";
		} else {
			path = path.get_basename() + "." + volume->get_name() + "_aygi.res";
		}
		data_file->set_current_path(path);
		data_file->popup_file_dialog();
		return;
	}

	Node *scene_root = get_tree() ? get_tree()->get_edited_scene_root() : nullptr;
	volume->bake(scene_root);
	Ref<AyionphosGIData> baked = volume->get_data();
	if (baked.is_null() || !baked->is_valid_data()) {
		EditorNode::get_singleton()->show_warning(TTR("AyionphosGI bake produced no geometry. Ensure visible MeshInstance3D nodes inside the volume have GI Mode set to Static."));
		return;
	}
	if (baked->get_path().is_resource_file()) {
		Error err = ResourceSaver::save(baked, baked->get_path());
		if (err != OK) {
			EditorNode::get_singleton()->show_warning(vformat(TTR("Failed to save AyionphosGI data to '%s' (error %d)."), baked->get_path(), int(err)));
		} else {
			EditorFileSystem::get_singleton()->update_file(baked->get_path());
			print_line(vformat("AyionphosGI: Saved baked data to %s", baked->get_path()));
		}
	}
}

void AyionphosGIVolumeEditorPlugin::_save_path_and_bake(const String &p_path) {
	data_file->hide();
	if (!volume) {
		return;
	}
	String save_path = p_path;
	if (!save_path.ends_with(".res")) {
		save_path += ".res";
	}

	Node *scene_root = get_tree() ? get_tree()->get_edited_scene_root() : nullptr;
	volume->bake(scene_root);
	Ref<AyionphosGIData> baked = volume->get_data();
	if (baked.is_null() || !baked->is_valid_data()) {
		EditorNode::get_singleton()->show_warning(TTR("AyionphosGI bake produced no geometry. Ensure visible MeshInstance3D nodes inside the volume have GI Mode set to Static."));
		return;
	}

	baked->set_path(save_path, true);
	Error err = ResourceSaver::save(baked, save_path, ResourceSaver::FLAG_CHANGE_PATH);
	if (err != OK) {
		EditorNode::get_singleton()->show_warning(vformat(TTR("Failed to save AyionphosGI data to '%s' (error %d)."), save_path, int(err)));
		return;
	}

	volume->set_data(baked);
	EditorFileSystem::get_singleton()->update_file(save_path);
	print_line(vformat("AyionphosGI: Saved baked data to %s", save_path));
}

void AyionphosGIVolumeEditorPlugin::edit(Object *p_object) {
	AyionphosGIVolume *v = Object::cast_to<AyionphosGIVolume>(p_object);
	if (v) {
		volume = v;
	}
}

bool AyionphosGIVolumeEditorPlugin::handles(Object *p_object) const {
	return p_object->is_class("AyionphosGIVolume");
}

void AyionphosGIVolumeEditorPlugin::make_visible(bool p_visible) {
	if (p_visible) {
		bake_hb->show();
	} else {
		bake_hb->hide();
	}
}

AyionphosGIVolumeEditorPlugin::AyionphosGIVolumeEditorPlugin() {
	bake_hb = memnew(HBoxContainer);
	bake_hb->set_h_size_flags(Control::SIZE_EXPAND_FILL);
	bake_hb->hide();

	bake_btn = memnew(Button);
	bake_btn->set_theme_type_variation(SceneStringName(FlatButton));
	bake_btn->set_button_icon(EditorNode::get_singleton()->get_editor_theme()->get_icon(SNAME("Bake"), EditorStringName(EditorIcons)));
	bake_btn->set_text(TTR("Bake AyionphosGI"));
	bake_btn->connect(SceneStringName(pressed), callable_mp(this, &AyionphosGIVolumeEditorPlugin::_bake));
	bake_hb->add_child(bake_btn);

	add_control_to_container(CONTAINER_SPATIAL_EDITOR_MENU, bake_hb);

	data_file = memnew(EditorFileDialog);
	data_file->set_file_mode(EditorFileDialog::FILE_MODE_SAVE_FILE);
	data_file->add_filter("*.res");
	data_file->connect("file_selected", callable_mp(this, &AyionphosGIVolumeEditorPlugin::_save_path_and_bake));
	EditorInterface::get_singleton()->get_base_control()->add_child(data_file);
	data_file->set_title(TTR("Select path for AyionphosGI Data File"));

	AyionphosGIVolume::bake_begin_function = bake_func_begin;
	AyionphosGIVolume::bake_step_function = bake_func_step;
	AyionphosGIVolume::bake_end_function = bake_func_end;
}
