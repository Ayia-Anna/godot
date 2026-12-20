/**************************************************************************/
/*  shader_variant_collection.h                                           */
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

#include "core/object/class_db.h"
#include "core/variant/typed_array.h"
#include "scene/resources/material.h"

// The exporter's recursive resource walk sees these the same way it sees
// materials assigned to surfaces, including their texture dependencies.
class ShaderVariantCollection : public Resource {
	GDCLASS(ShaderVariantCollection, Resource);

	TypedArray<ShaderMaterial> materials;
	Vector<Ref<Shader>> pinned;

protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("warm_up", "index"), &ShaderVariantCollection::warm_up, DEFVAL(-1));
		ClassDB::bind_method(D_METHOD("clear_warmup"), &ShaderVariantCollection::clear_warmup);
		ClassDB::bind_method(D_METHOD("set_materials", "materials"), &ShaderVariantCollection::set_materials);
		ClassDB::bind_method(D_METHOD("get_materials"), &ShaderVariantCollection::get_materials);
		ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "materials", PROPERTY_HINT_ARRAY_TYPE, MAKE_RESOURCE_TYPE_HINT("ShaderMaterial")), "set_materials", "get_materials");
	}

public:
	void clear_warmup() { pinned.clear(); }

	Dictionary warm_up(int p_index = -1) {
		Dictionary report;
		Array failed;
		int prepared = 0;
		for (int i = 0; i < materials.size(); i++) {
			if (p_index >= 0 && i != p_index) {
				continue;
			}
			Ref<ShaderMaterial> mat = materials[i];
			Ref<Shader> source = mat.is_valid() ? mat->get_shader() : Ref<Shader>();
			if (source.is_null() || mat->has_invalid_shader_features()) {
				failed.push_back(i);
				continue;
			}
			Dictionary values;
			for (const Variant &entry : source->get_features()) {
				const Dictionary info = entry;
				values[info["name"]] = String(mat->get_shader_feature(String(info["name"])));
			}
			Ref<Shader> program = source->permits_features(values) ? source->resolve_features(values) : Ref<Shader>();
			if (program.is_null() || program->get_rid().is_null()) {
				failed.push_back(i);
				continue;
			}
			if (!pinned.has(program)) {
				pinned.push_back(program);
			}
			prepared++;
		}
		if (p_index >= materials.size() || p_index < -1) {
			failed.push_back(p_index);
		}
		report["prepared"] = prepared;
		report["failed"] = failed;
		return report;
	}

	void set_materials(const TypedArray<ShaderMaterial> &p_materials) {
		pinned.clear();
		materials = p_materials;
		emit_changed();
	}

	TypedArray<ShaderMaterial> get_materials() const { return materials; }
};
