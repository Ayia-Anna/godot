shader_type spatial;
#pragma shader_feature SURFACE_TYPE OPAQUE TRANSPARENT
#pragma shader_feature ALPHA_CLIP_ENABLE OFF ON
#pragma shader_feature CULL_MODE BACK FRONT ALL
#pragma shader_feature SHADING_MODEL DEFAULT FOLIAGE FABRIC CLEARCOAT GLASS
#pragma shader_feature CLOTH_SCATTER OFF ON
#pragma shader_feature GLASS_REFRACTION OFF ON
#pragma shader_feature PATINA_ENABLE OFF ON
#pragma shader_feature DETAIL_ENABLE OFF ON
#pragma shader_feature DETAIL_MASK_TYPE VERTEX_R VERTEX_G VERTEX_B VERTEX_A MESH_R MESH_G MESH_B MESH_A UP
#pragma shader_feature DETAIL_UV_CHANNEL UV1 UV2 UV3 UV4

#ifdef SHADING_MODEL_GLASS
render_mode blend_premul_alpha, depth_draw_never, fog_disabled;
group_uniforms Glass;
uniform float glass_ior : hint_range(1.0,2.5,0.01) = 1.5;
uniform float glass_thickness_mm : hint_range(0,30,0.1) = 3.0;
uniform vec3 glass_transmittance : source_color = vec3(0.96,0.985,0.98);
uniform float glass_reflection : hint_range(0,1.0) = 1.0;
#include "glass_capture.gdshaderinc"
uniform sampler2D glass_capture : source_color, hint_default_black, filter_linear_mipmap, repeat_disable;
uniform float glass_capture_strength : hint_range(0.,1.) = 0.;
uniform float glass_capture_scale : hint_range(.5,3.) = 1.;
uniform float glass_capture_softness : hint_range(0.,8.) = 5.;
instance uniform float glass_source_visibility : hint_range(0,1) = 1.0;
#ifdef GLASS_REFRACTION_ON
uniform sampler2D glass_screen : hint_screen_texture, repeat_disable, filter_linear;
uniform sampler2D glass_depth : hint_depth_texture, repeat_disable, filter_nearest;
uniform float glass_extra_mm_vertex_a : hint_range(0,50) = 0.0;
// Optional rectangular source in world space. Axis lengths are its half extents.
uniform sampler2D glass_source_mask : hint_default_black, filter_linear_mipmap, repeat_disable;
uniform vec3 glass_source_center = vec3(0.0);
uniform vec3 glass_source_right = vec3(1.0,0.0,0.0);
uniform vec3 glass_source_up = vec3(0.0,1.0,0.0);
uniform vec3 glass_source_radiance = vec3(0.0);
uniform float glass_distortion : hint_range(0,2) = 1.0;
#endif
float glass_f0() {
	float r = (glass_ior-1.0)/(glass_ior+1.0);
	return r*r;
}
#endif

#ifdef CULL_MODE_BACK
render_mode cull_back;
#elif defined(CULL_MODE_FRONT)
render_mode cull_front;
#else
render_mode cull_disabled;
#endif

group_uniforms Surface;
#ifdef ALPHA_CLIP_ENABLE_ON
uniform float alpha_cutoff : hint_range(0,1) = 0.5;
uniform bool alpha_dither = false;
#endif
#ifndef CULL_MODE_BACK
uniform bool flip_back_normal = false;
#endif

group_uniforms Main;
uniform vec4 tiling_offset = vec4(1,1,0,0);
uniform sampler2D main_tex : source_color, hint_default_white;
uniform vec4 color : source_color = vec4(1.0);
uniform float alpha_intensity : hint_range(0,2) = 1.0;
uniform float geometry_finish : hint_range(0,1.5) = 0.0;
varying vec2 tool_marks;
uniform float vertex_tint : hint_range(0,1) = 0.0;
uniform sampler2D material_tex : hint_default_transparent;
uniform float normal_intensity : hint_range(0,2) = 1.0;
uniform float roughness_intensity : hint_range(0,2) = 1.0;
uniform float metallic_intensity : hint_range(0,2) = 0.0;

#ifdef PATINA_ENABLE_ON
group_uniforms Patina;
uniform sampler2D patina_tex : hint_default_black, repeat_disable;
uniform float patina_strength : hint_range(0,1) = 1.0;
uniform bool plaster_colour_atlas = false;
uniform int ageing_mode : hint_enum("Standard","Boards","Lime","Joinery","Contact atlas","Wall shelf","Pipework") = 0;
varying vec2 patina_uv;
varying vec3 finish_pos;
uniform sampler2D timber_sheet : hint_default_black, repeat_disable;
uniform sampler2D millwork_trim : hint_default_black, repeat_enable, filter_linear_mipmap_anisotropic;
varying vec2 timber_uv;
#endif

group_uniforms MeshData;
uniform sampler2D mesh_data_tex : hint_default_transparent;
uniform float curvature_intensity : hint_range(0,2) = 1.0;
uniform float ao_intensity : hint_range(0,2) = 1.0;

group_uniforms Emission;
uniform sampler2D emission_tex : source_color, hint_default_transparent;
uniform vec4 emission_color : source_color = vec4(0,0,0,1);
uniform float emission_intensity : hint_range(0,16) = 1.0;

#ifdef DETAIL_ENABLE_ON
group_uniforms Detail;
#ifdef DETAIL_MASK_TYPE_UP
uniform float up_threshold : hint_range(-1,1) = 0.5;
uniform float up_softness : hint_range(0.001,1) = 0.25;
#endif
uniform vec4 detail_tiling_offset = vec4(1,1,0,0);
#ifndef DETAIL_UV_CHANNEL_UV1
uniform float detail_uv_rotation : hint_range(-180,180) = 0.0;
uniform vec2 detail_uv_pivot = vec2(0.5);
#endif
uniform sampler2D detail_main_tex : source_color, hint_default_white;
uniform sampler2D detail_material_tex : hint_default_transparent;
uniform float detail_normal_intensity : hint_range(0,2) = 1.0;
uniform float detail_roughness_intensity : hint_range(0,2) = 1.0;
uniform float detail_metallic_intensity : hint_range(0,2) = 1.0;
varying vec2 detail_uv;
#endif

#ifdef SHADING_MODEL_FOLIAGE
group_uniforms Foliage;
uniform float pigment_lift : hint_range(0,1) = 0.0;
uniform float leaf_specular : hint_range(0,1) = 1.0;
uniform vec3 transmission_color : source_color = vec3(1.0,0.94,0.55);
uniform float transmission_strength : hint_range(0,5) = 1.65;
uniform float transmission_wrap : hint_range(0,1) = 0.45;
uniform float scatter_power : hint_range(1,16) = 4.0;
uniform float thickness_strength : hint_range(0,1) = 1.0;
uniform int wind_data : hint_enum("Local Y","UV3 + Color A","Custom1","Branch + blade") = 0;
uniform float root_y = 0.0;
uniform float plant_height : hint_range(0.01,20,0.01) = 1.0;
uniform vec2 wind_direction = vec2(1.0,0.35);
uniform float wind_strength : hint_range(0,1) = 0.04;
uniform float wind_speed : hint_range(0,8) = 1.4;
uniform float flutter : hint_range(0,1) = 0.16;
varying float leaf_transmission;
#elif defined(SHADING_MODEL_FABRIC)
group_uniforms Fabric;
#ifdef CLOTH_SCATTER_ON
uniform float fiber_scatter : hint_range(0,1) = 0.0;
uniform float fiber_transmission : hint_range(0,1) = 0.0;
#endif
uniform float pile_height_mm : hint_range(0,6,0.05) = 0.0;

uniform vec3 sheen_color : source_color = vec3(1.0,0.9,0.8);
uniform float sheen_strength : hint_range(0,1) = 0.45;
uniform float sheen_roughness : hint_range(0.1,1) = 0.55;
#elif defined(SHADING_MODEL_CLEARCOAT)
group_uniforms ClearCoat;
uniform float coat_amount : hint_range(0,1) = 1.0;
uniform float coat_roughness : hint_range(0.04,1) = 0.18;
uniform sampler2D coat_tex : hint_default_white;
uniform float coat_normal_strength : hint_range(0,1) = 0.25;
varying vec3 coat_normal;
varying vec2 coat_layer;
#endif
group_uniforms;

instance uniform float light_gain : hint_range(0.0,1.0) = 1.0;
instance uniform int attic_zone : hint_enum("None","Plaster","Left roof boards","Lower room","Desk","Tea furniture") = 0;
varying float local_light;

#include "vertex.gdshaderinc"
#include "surface.gdshaderinc"
#include "lighting.gdshaderinc"
