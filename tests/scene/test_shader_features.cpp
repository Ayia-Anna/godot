/**************************************************************************/
/*  test_shader_features.cpp                                              */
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

#include "tests/test_macros.h"

TEST_FORCE_LINK(test_shader_features)

#include "scene/resources/material.h"
#include "scene/resources/shader_variant_collection.h"

namespace TestShaderFeatures {

TEST_CASE("[SceneTree][ShaderMaterial] Static variants are shared independently from material values") {
	Ref<Shader> shader;
	shader.instantiate();
	shader->set_code(R"(shader_type spatial;
#pragma shader_feature_fragment STYLE PLAIN TINT DETAIL
#pragma multi_compile_vertex WIND OFF ON
#ifdef STYLE_DETAIL
uniform float gain = 0.5;
#endif
void fragment() {
#ifdef STYLE_DETAIL
	ALBEDO = vec3(gain);
#endif
}
)");
	Ref<ShaderMaterial> a;
	Ref<ShaderMaterial> b;
	a.instantiate();
	b.instantiate();
	a->set_shader(shader);
	b->set_shader(shader);
	const RID initial = a->get_shader_rid();
	REQUIRE(initial.is_valid());
	CHECK(initial == b->get_shader_rid());
	REQUIRE(a->set_shader_feature("STYLE", "DETAIL") == OK);
	CHECK(a->get_shader_rid() != initial);
	CHECK(b->get_shader_rid() == initial);
	CHECK(a->get_active_shader_uniform_list().size() == 1);
	CHECK(b->get_active_shader_uniform_list().is_empty());
	REQUIRE(b->set_shader_feature("STYLE", "DETAIL") == OK);
	CHECK(a->get_shader_rid() == b->get_shader_rid());
	a->set_shader_parameter("gain", 0.75);
	b->set_shader_parameter("gain", 0.25);
	Dictionary changes;
	changes["STYLE"] = "TINT";
	changes["WIND"] = "INVALID";
	CHECK(a->set_shader_features(changes) == ERR_INVALID_PARAMETER);
	CHECK(a->get_shader_feature("STYLE") == SNAME("DETAIL"));
	CHECK(a->reset_shader_feature("STYLE") == OK);
	CHECK(a->get_shader_rid() == initial);
	CHECK(a->set_shader_feature("STYLE", "DETAIL") == OK);
	CHECK(double(a->get_shader_parameter("gain")) == 0.75);
	CHECK(double(b->get_shader_parameter("gain")) == 0.25);
}

TEST_CASE("[SceneTree][ShaderMaterial] Migration, exhaustive validation and warmup") {
	Ref<Shader> source;
	source.instantiate();
	source->set_code("shader_type spatial;\n#pragma shader_feature STYLE A B C\n#pragma multi_compile QUALITY LOW HIGH\n");
	Ref<ShaderMaterial> material;
	material.instantiate();
	material->set_shader(source);
	REQUIRE(material->set_shader_feature("STYLE", "B") == OK);
	Ref<Shader> replacement;
	replacement.instantiate();
	replacement->set_code(source->get_code().replace("A B C", "A C B"));
	material->set_shader(replacement);
	CHECK(material->get_shader_feature("STYLE") == SNAME("B"));
	const Dictionary validation = replacement->validate_shader_variants();
	CHECK(int(validation["checked"]) == 6);
	CHECK(Array(validation["failed"]).is_empty());
	Ref<ShaderVariantCollection> collection;
	collection.instantiate();
	TypedArray<ShaderMaterial> items;
	items.push_back(material);
	collection->set_materials(items);
	CHECK(int(collection->warm_up(0)["prepared"]) == 1);
	CHECK(int(collection->warm_up(1)["prepared"]) == 0);
	CHECK(int(replacement->get_variant_stats()["hits"]) > 0);
	collection->clear_warmup();
}

TEST_CASE("[SceneTree][ShaderMaterial] Semantic errors leave the live variant intact") {
	Ref<Shader> source;
	source.instantiate();
	source->set_code("shader_type spatial;\n#pragma shader_feature MODE OK INVALID\n#ifdef MODE_INVALID\nvoid fragment() { ALBEDO = missing_symbol; }\n#endif\n");
	Ref<ShaderMaterial> material;
	material.instantiate();
	material->set_shader(source);
	const RID before = material->get_shader_rid();
	ERR_PRINT_OFF
	const Error error = material->set_shader_feature("MODE", "INVALID");
	ERR_PRINT_ON
	CHECK(error == ERR_INVALID_DATA);
	CHECK(material->get_shader_rid() == before);
	CHECK(material->get_shader_feature("MODE") == SNAME("OK"));
}

} // namespace TestShaderFeatures
