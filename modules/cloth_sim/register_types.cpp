/**************************************************************************/
/*  register_types.cpp                                                    */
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

#include "register_types.h"

#include "render/cloth_dynamic_mesh.h"

#include "core/config/project_settings.h"
#include "core/object/class_db.h"
#include "scene/cloth_collider_3d.h"
#include "scene/cloth_environment.h"
#include "scene/cloth_mesh_3d.h"
#include "scene/cloth_profile.h"
#include "scene/cloth_rig_modifier_3d.h"

#include "modules/modules_enabled.gen.h"

#if defined(TOOLS_ENABLED) && defined(MODULE_GDSCRIPT_ENABLED)
#include "core/object/script_language.h"
#include "editor/cloth_tools.gen.h"
#include "editor/plugins/editor_plugin.h"

static EditorPlugin *create_cloth_tools() {
	EditorPlugin *plugin = memnew(EditorPlugin);
	Ref<Script> script = Object::cast_to<Script>(ClassDB::instantiate("GDScript"));
	ERR_FAIL_COND_V(script.is_null(), plugin);
	script->set_source_code(String::utf8(cloth_tools));
	ERR_FAIL_COND_V_MSG(script->reload() != OK, plugin, "Could not load the built-in Cloth Tools editor.");
	plugin->set_script(script);
	return plugin;
}
#endif

#ifdef DEBUG_ENABLED
#include "core/debugger/engine_debugger.h"
#include "scene/cloth_space.h"
#include "scene/main/scene_tree.h"
#include "scene/main/window.h"

struct ClothDebugger {
	static Dictionary snapshot(Node *p_node) {
		Dictionary result;
		const cloth_sim::Chain *chain = nullptr;
		Vector3 origin;
		PackedVector3Array lines;
		if (auto *mesh = Object::cast_to<ClothMesh3D>(p_node)) {
			if (mesh->reset_pending || mesh->chain.output.empty()) {
				return result;
			}
			result = mesh->get_simulation_stats();
			result["clock"] = int(mesh->get_update_clock());
			result["contacts"] = mesh->get_contact_lines();
			origin = mesh->origin;
			chain = &mesh->chain;
			for (const auto &edge : chain->get_topology().edges) {
				for (int id : edge) {
					lines.push_back(origin + cloth_sim::unpack(chain->output[id]));
				}
			}
		} else if (auto *rig = Object::cast_to<ClothRigModifier3D>(p_node)) {
			if (rig->reset_pending || rig->chain.output.empty() || !rig->get_skeleton()) {
				return result;
			}
			result["clock"] = int(ClothMesh3D::CLOCK_SKELETON);
			result["resolved_mode"] = int(ClothMesh3D::SOLVE_SERIAL);
			result["contacts"] = rig->get_contact_lines();
			lines = rig->get_skeleton()->get_global_transform().xform(rig->get_connection_lines());
			origin = rig->origin;
			chain = &rig->chain;
		} else {
			return result;
		}
		PackedVector3Array points;
		PackedFloat32Array radii;
		PackedByteArray fixed;
		float correction = 0;
		for (size_t i = 0; i < chain->output.size(); ++i) {
			const auto &particle = chain->get_particles()[i];
			points.push_back(origin + cloth_sim::unpack(chain->output[i]));
			radii.push_back(chain->settings.particle_radius * chain->get_scale_ratio() * chain->settings.particle_radius_curve(particle.depth));
			fixed.push_back(particle.pinned || (!chain->settings.spring && chain->get_topology().parent[i] < 0));
			correction = MAX(correction, particle.deepest_contact.length());
		}
		result["correction"] = correction;
		result["points"] = points;
		result["radii"] = radii;
		result["fixed"] = fixed;
		result["links"] = lines;
		result["substeps"] = chain->last_steps;
		return result;
	}

	static Error capture(void *, const String &p_msg, const Array &p_args, bool &r_captured) {
		if (p_msg == "list") {
			r_captured = true;
			if (!p_args.is_empty() || !SceneTree::get_singleton()) {
				return ERR_INVALID_PARAMETER;
			}
			Node *scene = SceneTree::get_singleton()->get_current_scene();
			PackedStringArray paths;
			if (scene) {
				LocalVector<Node *> pending;
				pending.push_back(scene);
				for (uint32_t i = 0; i < pending.size(); ++i) {
					Node *node = pending[i];
					auto *rig = Object::cast_to<ClothRigModifier3D>(node);
					if (Object::cast_to<ClothMesh3D>(node) || (rig && rig->get_mode() != ClothRigModifier3D::MESH_DRIVER)) {
						paths.push_back(String(scene->get_path_to(node)));
					}
					for (int j = 0; j < node->get_child_count(); ++j) {
						pending.push_back(node->get_child(j));
					}
				}
			}
			Array packet;
			packet.push_back(paths);
			EngineDebugger::get_singleton()->send_message("cloth_sim:list", packet);
			return OK;
		}
		r_captured = p_msg == "sample";
		if (!r_captured || p_args.size() != 1 || p_args[0].get_type() != Variant::STRING || !SceneTree::get_singleton()) {
			return ERR_INVALID_PARAMETER;
		}
		const NodePath path = String(p_args[0]);
		Node *root = SceneTree::get_singleton()->get_current_scene();
		Node *node = root && !path.is_empty() ? root->get_node_or_null(path) : nullptr;
		Array packet;
		packet.push_back(snapshot(node));
		EngineDebugger::get_singleton()->send_message("cloth_sim:sample", packet);
		return OK;
	}
};
#endif

void initialize_cloth_sim_module(ModuleInitializationLevel p_level) {
#if defined(TOOLS_ENABLED) && defined(MODULE_GDSCRIPT_ENABLED)
	if (p_level == MODULE_INITIALIZATION_LEVEL_EDITOR) {
		EditorPlugins::add_create_func(create_cloth_tools);
	}
#endif
	if (p_level == MODULE_INITIALIZATION_LEVEL_SCENE) {
		GLOBAL_DEF(PropertyInfo(Variant::INT, "physics/cloth_sim/frequency", PROPERTY_HINT_RANGE, "30,150,1"), 90);
		GLOBAL_DEF(PropertyInfo(Variant::INT, "physics/cloth_sim/max_steps", PROPERTY_HINT_RANGE, "1,5,1"), 3);
		GLOBAL_DEF(PropertyInfo(Variant::FLOAT, "physics/cloth_sim/time_scale", PROPERTY_HINT_RANGE, "0,1,0.001"), 1.0);
		GLOBAL_DEF(PropertyInfo(Variant::INT, "physics/cloth_sim/auto_split_threshold", PROPERTY_HINT_RANGE, "257,1048576,1"), 4096);
		GDREGISTER_CLASS(ClothBakeData);
		GDREGISTER_CLASS(ClothProfile);
		GDREGISTER_CLASS(ClothRigModifier3D);
		GDREGISTER_CLASS(ClothCollider3D);
		GDREGISTER_CLASS(ClothDynamicMesh);
		GDREGISTER_CLASS(ClothWindZone3D);
		GDREGISTER_CLASS(ClothMesh3D);
#ifdef DEBUG_ENABLED
		if (EngineDebugger::is_active()) {
			EngineDebugger::register_message_capture("cloth_sim", EngineDebugger::Capture(nullptr, ClothDebugger::capture));
		}
#endif
	}
}

void uninitialize_cloth_sim_module(ModuleInitializationLevel p_level) {
	if (p_level == MODULE_INITIALIZATION_LEVEL_SCENE) {
#ifdef DEBUG_ENABLED
		if (EngineDebugger::has_capture("cloth_sim")) {
			EngineDebugger::unregister_message_capture("cloth_sim");
		}
#endif
		ClothMesh3D::shutdown_scheduler();
	}
}
