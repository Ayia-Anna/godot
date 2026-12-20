/**************************************************************************/
/*  shader.cpp                                                            */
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

#include "shader.h"
#include "shader.compat.inc"

#include "core/config/engine.h"
#include "core/config/project_settings.h"
#include "core/io/file_access.h"
#include "core/io/file_access_pack.h"
#include "servers/rendering/shader_types.h"
#include "core/object/callable_mp.h"
#include "core/object/class_db.h"
#include "scene/main/scene_tree.h"
#include "scene/resources/texture.h"
#include "servers/rendering/rendering_server.h"
#include "servers/rendering/shader_language.h"
#include "servers/rendering/shader_preprocessor.h"

#ifdef TOOLS_ENABLED
#include "core/string/regex.h"
#include "editor/doc/editor_help.h"
#endif

Shader::Mode Shader::get_mode() const {
	return mode;
}

void Shader::_check_shader_rid() const {
	MutexLock lock(shader_rid_mutex);
	if (shader_rid.is_null() && !preprocessed_code.is_empty()) {
		shader_rid = RenderingServer::get_singleton()->shader_create_from_code(preprocessed_code, get_path());
		preprocessed_code = String();
	}
}

void Shader::_dependency_changed() {
	// Preprocess and compile the code again because a dependency has changed. It also calls emit_changed() for us.
	_recompile();
}

void Shader::_recompile() {
	set_code(get_code());
}

void Shader::set_path(const String &p_path, bool p_take_over) {
	Resource::set_path(p_path, p_take_over);

	if (shader_rid.is_valid()) {
		RS::get_singleton()->shader_set_path_hint(shader_rid, p_path);
	}
}

void Shader::set_include_path(const String &p_path) {
	// Used only if the shader does not have a resource path set,
	// for example during loading stage or when created by code.
	include_path = p_path;
}

String Shader::get_feature_key(const Dictionary &p_values) const {
	Vector<String> parts;
	for (const Variant &entry : features) {
		const Dictionary info = entry;
		if (String(info["policy"]) == "shader_feature") {
			const String group = info["name"];
			parts.push_back(group + "=" + String(p_values.get(group, info["default"])));
		}
	}
	parts.sort();
	// Subresource paths can change when text scenes are converted to binary.
	String identity = get_path().ends_with(".gdshader") ? get_path() : String();
	Vector<String> dependencies;
	for (const Ref<ShaderInclude> &dep : include_dependencies) {
		dependencies.push_back(dep->get_path() + ":" + dep->get_code().sha256_text());
	}
	dependencies.sort();
	return (identity + "\n" + valid_code.sha256_text() + "\n" + String("\n").join(dependencies)).sha256_text() + ";" + String(";").join(parts);
}

bool Shader::permits_features(const Dictionary &p_values) const {
	if (features.is_empty() || !bool(GLOBAL_GET("rendering/shader_compiler/strict_shader_features"))) {
		return true;
	}
#ifdef TOOLS_ENABLED
	if (Engine::get_singleton()->is_editor_hint() || !PackedData::get_singleton()->has_path("res://.godot/shader_features.list")) {
		return true;
	}
#endif
	static const Vector<String> manifest = FileAccess::get_file_as_string("res://.godot/shader_features.list").split("\n", false);
	return manifest.has(get_feature_key(p_values));
}

Dictionary Shader::get_variant_stats() const {
	_update_shader();
	MutexLock lock(variant_mutex);
	Dictionary stats;
	int64_t total = 1;
	for (const Variant &entry : features) {
		const Dictionary info = entry;
		const Vector<String> options = info["options"];
		total = total > INT64_MAX / options.size() ? INT64_MAX : total * options.size();
	}
	stats["combinations"] = total;
	stats["cached"] = variants.size();
	stats["hits"] = variant_hits;
	stats["misses"] = variant_misses;
	stats["evictions"] = variant_evictions;
	stats["last_error"] = feature_error;
	return stats;
}

Dictionary Shader::validate_shader_variants() const {
	Dictionary stats = get_variant_stats();
	const int64_t total = stats["combinations"];
	const int budget = GLOBAL_GET("rendering/shader_compiler/variant_budget");
	Array failures;
	int checked = 0;
	if (total <= budget) {
		for (int i = 0; i < total; i++) {
			int index = i;
			Dictionary choices;
			for (const Variant &entry : features) {
				const Dictionary info = entry;
				const Vector<String> options = info["options"];
				choices[info["name"]] = options[index % options.size()];
				index /= options.size();
			}
			if (!permits_features(choices)) {
				continue;
			}
			if (!feature_valid || resolve_features(choices).is_null()) {
				failures.push_back(choices);
			}
			checked++;
		}
	}
	stats = get_variant_stats();
	stats["checked"] = checked;
	stats["over_budget"] = total > budget;
	stats["failed"] = failures;
	return stats;
}

Ref<Shader> Shader::resolve_features(const Dictionary &p_choices) const {
	String key;
	bool use_default = true;
	String snapshot;
	String path;
	uint64_t generation;
	HashMap<StringName, HashMap<int, Ref<Texture>>> textures;
	{
		MutexLock lock(variant_mutex);
		for (const Variant &entry : features) {
			const Dictionary info = entry;
			const String group_name = info["name"];
			const Vector<String> options = info["options"];
			const String value = p_choices.get(group_name, options[0]);
			if (!options.has(value)) {
				return Ref<Shader>();
			}
			key += value + ";";
			use_default &= value == options[0];
		}
		if (use_default) {
			return feature_valid ? Ref<Shader>(const_cast<Shader *>(this)) : Ref<Shader>();
		}
		generation = revision;
	}
	// Serialize competing misses for the same key without holding the cache
	// mutex during ResourceLoader callbacks or server calls.
	static Mutex build_locks[64];
	MutexLock build_lock(build_locks[(uint64_t(get_instance_id()) ^ key.hash()) % 64]);
	{
		MutexLock lock(variant_mutex);
		if (generation != revision) {
			return Ref<Shader>();
		}
		const Ref<Shader> *cached = variants.getptr(key);
		if (cached) {
			variant_hits++;
			recent_variants.erase(key);
			recent_variants.push_back(key);
			return *cached;
		}
		variant_misses++;
		snapshot = valid_code;
		path = get_path().is_empty() ? include_path : get_path();
		textures = default_textures;
	}
	Ref<Shader> program;
	program.instantiate();
	program->selections = p_choices.duplicate();
	program->set_include_path(path);
	program->set_code(snapshot);
	if (!program->feature_valid) {
		return Ref<Shader>();
	}
	for (const KeyValue<StringName, HashMap<int, Ref<Texture>>> &maps : textures) {
		for (const KeyValue<int, Ref<Texture>> &slot : maps.value) {
			program->set_default_texture_parameter(maps.key, slot.value, slot.key);
		}
	}
	const int limit = MAX(1, int(GLOBAL_GET("rendering/shader_compiler/variant_cache_limit")));
	Vector<Ref<Shader>> retired;
	MutexLock lock(variant_mutex);
	if (generation != revision) {
		return Ref<Shader>();
	}
	for (int i = 0; i < recent_variants.size() && int(variants.size()) >= limit;) {
		const String oldest = recent_variants[i];
		if (variants[oldest]->get_reference_count() > 1) {
			i++;
			continue;
		}
		retired.push_back(variants[oldest]);
		variants.erase(oldest);
		recent_variants.remove_at(i);
		variant_evictions++;
	}
	variants.insert(key, program);
	recent_variants.push_back(key);
	return program;
}

void Shader::set_code(const String &p_code) {
	for (const Ref<ShaderInclude> &E : include_dependencies) {
		E->disconnect_changed(callable_mp(this, &Shader::_dependency_changed));
	}

	code = p_code;
	preprocessed_code = p_code;

	{
		String path = get_path();
		if (path.is_empty()) {
			path = include_path;
		}
		// Preprocessor must run here and not in the server because:
		// 1) Need to keep track of include dependencies at resource level
		// 2) Server does not do interaction with Resource filetypes, this is a scene level feature.
		HashSet<Ref<ShaderInclude>> new_include_dependencies;
		ShaderPreprocessor preprocessor;
		preprocessor.selections = selections;
		Error result = preprocessor.preprocess(p_code, path, preprocessed_code, &new_include_dependencies);
		feature_error = String();
		if (result == OK && !preprocessor.features.is_empty()) {
			ShaderLanguage language;
			ShaderLanguage::ShaderCompileInfo info;
			ShaderTypes *types = ShaderTypes::get_singleton();
			info.functions = types->get_functions(RSE::SHADER_SPATIAL);
			info.render_modes = types->get_modes(RSE::SHADER_SPATIAL);
			info.stencil_modes = types->get_stencil_modes(RSE::SHADER_SPATIAL);
			info.shader_types = types->get_types();
			info.global_shader_uniform_type_func = [](const StringName &p_variable) {
				return (ShaderLanguage::DataType)RS::global_shader_uniform_type_get_shader_datatype(RS::get_singleton()->global_shader_parameter_get_type(p_variable));
			};
			result = language.compile(preprocessed_code, info);
			if (result != OK) {
				feature_error = path + ":" + itos(language.get_error_line()) + " " + language.get_error_text();
				ERR_PRINT(feature_error);
				preprocessed_code.clear();
			}
		}
		if (result != OK && feature_error.is_empty()) {
			feature_error = "Shader preprocessing failed.";
		}
		if (result != OK && !features.is_empty() && !valid_code.is_empty()) {
			// Keep the live program during an incomplete edit, and retain the
			// original include subscriptions so a subsequent edit can recover.
			for (const Ref<ShaderInclude> &dependency : include_dependencies) {
				dependency->connect_changed(callable_mp(this, &Shader::_dependency_changed));
			}
			return;
		}
		MutexLock lock(variant_mutex);
		revision++;
		variants.clear();
		recent_variants.clear();
		feature_valid = result == OK;
		valid_code = feature_valid && !preprocessor.features.is_empty() ? p_code : String();
		features = preprocessor.features;
		if (result == OK) {
			// This ensures previous include resources are not freed and then re-loaded during parse (which would make compiling slower)
			include_dependencies = new_include_dependencies;
		}
	}

	// Try to get the shader type from the final, fully preprocessed shader code.
	String type = ShaderLanguage::get_shader_type(preprocessed_code);

	if (type == "canvas_item") {
		mode = MODE_CANVAS_ITEM;
	} else if (type == "particles") {
		mode = MODE_PARTICLES;
	} else if (type == "sky") {
		mode = MODE_SKY;
	} else if (type == "fog") {
		mode = MODE_FOG;
	} else if (type == "texture_blit") {
		mode = MODE_TEXTURE_BLIT;
	} else {
		mode = MODE_SPATIAL;
	}

	for (const Ref<ShaderInclude> &E : include_dependencies) {
		E->connect_changed(callable_mp(this, &Shader::_dependency_changed));
	}

	if (shader_rid.is_valid()) {
		RenderingServer::get_singleton()->shader_set_code(shader_rid, preprocessed_code);
		preprocessed_code = String();
	}

	emit_changed();
}

String Shader::get_code() const {
	_update_shader();
	return code;
}

void Shader::inspect_native_shader_code() {
	SceneTree *st = SceneTree::get_singleton();
	RID _shader = get_rid();
	if (st && _shader.is_valid()) {
		st->call_group_flags(SceneTree::GROUP_CALL_DEFERRED, "_native_shader_source_visualizer", "_inspect_shader", _shader);
	}
}

void Shader::get_shader_uniform_list(List<PropertyInfo> *p_params, bool p_get_groups) const {
	_update_shader();
	_check_shader_rid();

	List<PropertyInfo> local;
	RenderingServer::get_singleton()->get_shader_parameter_list(shader_rid, &local);

#ifdef TOOLS_ENABLED
	DocData::ClassDoc class_doc;
	bool generate_doc = Engine::get_singleton()->is_editor_hint() && !get_path().is_empty();
	if (generate_doc) {
		class_doc.name = get_path().trim_prefix("res://").quote();
		class_doc.is_script_doc = true;
		class_doc.inherits = "Shader";
	}
#endif

	for (PropertyInfo &pi : local) {
		bool is_group = pi.usage == PROPERTY_USAGE_GROUP || pi.usage == PROPERTY_USAGE_SUBGROUP;
		if (!p_get_groups && is_group) {
			continue;
		}
		if (!is_group) {
			if (default_textures.has(pi.name)) { //do not show default textures
				continue;
			}
		}
		if (p_params) {
			//small little hack
			if (pi.type == Variant::RID) {
				pi.type = Variant::OBJECT;
			}
#ifdef TOOLS_ENABLED
			if (generate_doc) {
				DocData::PropertyDoc prop_doc;
				prop_doc.name = "shader_parameter/" + pi.name;
				const RegEx pattern("/\\*\\*\\s([^*]|[\\r\\n]|(\\*+([^*/]|[\\r\\n])))*\\*+/\\s*uniform\\s+\\w+\\s+" + pi.name + "(?=[\\s:;=])");
				Ref<RegExMatch> pattern_ref = pattern.search(code);
				if (pattern_ref.is_valid()) {
					RegExMatch *match = pattern_ref.ptr();
					const RegEx pattern_tip("\\/\\*\\*([\\s\\S]*?)\\*/");
					Ref<RegExMatch> pattern_tip_ref = pattern_tip.search(match->get_string(0));
					RegExMatch *match_tip = pattern_tip_ref.ptr();
					const RegEx pattern_stripped("\\n\\s*\\*\\s*");
					prop_doc.description = pattern_stripped.sub(match_tip->get_string(1), "\n", true);

					pi.class_name = class_doc.name;
					class_doc.properties.push_back(prop_doc);
				}
			}
#endif
			p_params->push_back(pi);
		}
	}
#ifdef TOOLS_ENABLED
	if (generate_doc && class_doc.properties.size() > 0) {
		EditorHelp::add_doc(class_doc);
	}
#endif
}

RID Shader::get_rid() const {
	_update_shader();
	_check_shader_rid();

	return shader_rid;
}

void Shader::set_default_texture_parameter(const StringName &p_name, const Ref<Texture> &p_texture, int p_index) {
	_check_shader_rid();

	Vector<Ref<Shader>> programs;
	{
		MutexLock lock(variant_mutex);
		revision++;
		if (p_texture.is_valid()) {
			default_textures[p_name][p_index] = p_texture;
		} else if (default_textures.has(p_name)) {
			default_textures[p_name].erase(p_index);
			if (default_textures[p_name].is_empty()) {
				default_textures.erase(p_name);
			}
		}
		for (const KeyValue<String, Ref<Shader>> &entry : variants) {
			programs.push_back(entry.value);
		}
	}
	RS::get_singleton()->shader_set_default_texture_parameter(shader_rid, p_name, p_texture.is_valid() ? p_texture->get_rid() : RID(), p_index);
	for (const Ref<Shader> &program : programs) {
		program->set_default_texture_parameter(p_name, p_texture, p_index);
	}
	emit_changed();
}

Ref<Texture> Shader::get_default_texture_parameter(const StringName &p_name, int p_index) const {
	if (default_textures.has(p_name) && default_textures[p_name].has(p_index)) {
		return default_textures[p_name][p_index];
	}
	return Ref<Texture2D>();
}

void Shader::get_default_texture_parameter_list(List<StringName> *r_textures) const {
	for (const KeyValue<StringName, HashMap<int, Ref<Texture>>> &E : default_textures) {
		r_textures->push_back(E.key);
	}
}

bool Shader::is_text_shader() const {
	return true;
}

void Shader::_update_shader() const {
	// Base implementation does nothing.
}

Array Shader::_get_shader_uniform_list(bool p_get_groups) {
	List<PropertyInfo> uniform_list;
	get_shader_uniform_list(&uniform_list, p_get_groups);
	Array ret;
	for (const PropertyInfo &pi : uniform_list) {
		ret.push_back(pi.operator Dictionary());
	}
	return ret;
}

void Shader::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_variant_stats"), &Shader::get_variant_stats);
	ClassDB::bind_method(D_METHOD("validate_shader_variants"), &Shader::validate_shader_variants);
	ClassDB::bind_method(D_METHOD("get_shader_feature_list"), &Shader::get_shader_feature_list);
	ClassDB::bind_method(D_METHOD("get_mode"), &Shader::get_mode);

	ClassDB::bind_method(D_METHOD("set_code", "code"), &Shader::set_code);
	ClassDB::bind_method(D_METHOD("get_code"), &Shader::get_code);

	ClassDB::bind_method(D_METHOD("set_default_texture_parameter", "name", "texture", "index"), &Shader::set_default_texture_parameter, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("get_default_texture_parameter", "name", "index"), &Shader::get_default_texture_parameter, DEFVAL(0));

	ClassDB::bind_method(D_METHOD("get_shader_uniform_list", "get_groups"), &Shader::_get_shader_uniform_list, DEFVAL(false));

	ClassDB::bind_method(D_METHOD("set_include_path", "path"), &Shader::set_include_path);

	ClassDB::bind_method(D_METHOD("inspect_native_shader_code"), &Shader::inspect_native_shader_code);
	ClassDB::set_method_flags(get_class_static(), StringName("inspect_native_shader_code"), METHOD_FLAGS_DEFAULT | METHOD_FLAG_EDITOR);

	ADD_PROPERTY(PropertyInfo(Variant::STRING, "code", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_NO_EDITOR), "set_code", "get_code");

	BIND_ENUM_CONSTANT(MODE_SPATIAL);
	BIND_ENUM_CONSTANT(MODE_CANVAS_ITEM);
	BIND_ENUM_CONSTANT(MODE_PARTICLES);
	BIND_ENUM_CONSTANT(MODE_SKY);
	BIND_ENUM_CONSTANT(MODE_FOG);
	BIND_ENUM_CONSTANT(MODE_TEXTURE_BLIT);
}

Shader::Shader() {
	// Shader RID will be empty until it is required.
}

Shader::~Shader() {
	if (shader_rid.is_valid()) {
		ERR_FAIL_NULL(RenderingServer::get_singleton());
		RenderingServer::get_singleton()->free_rid(shader_rid);
	}
}
