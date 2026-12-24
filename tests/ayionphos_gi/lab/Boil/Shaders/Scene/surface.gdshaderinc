struct SurfaceAttributes {
	vec3 albedo;
	float opacity;
	vec3 normal_ts;
	float roughness;
	float metallic;
	vec4 mesh;
	vec3 emission;
#ifdef SHADING_MODEL_FOLIAGE
	float transmission;
#elif defined(SHADING_MODEL_CLEARCOAT)
	vec2 coat;
#endif
};

// Forward+ uses a 4x4 transparent black texture for unbound samplers.
vec4 packed_data(sampler2D tex, vec2 uv, vec4 fallback) {
	vec4 data = texture(tex,uv);
	return (textureSize(tex,0) == ivec2(4) && data == vec4(0.0)) ? fallback : data;
}

vec3 decode_normal(vec2 rg, float strength) {
	vec2 xy = (rg*2.0-1.0)*strength;
	return normalize(vec3(xy,sqrt(max(0.0,1.0-dot(xy,xy)))));
}

SurfaceAttributes read_surface(vec2 uv) {
	SurfaceAttributes s;
	vec2 colour_uv = uv;
#ifdef PATINA_ENABLE_ON
	// Only pigment follows the four room elevations. Grain stays at physical scale.
	if (ageing_mode == 2 && plaster_colour_atlas) colour_uv = patina_uv;
#endif
	vec4 base = texture(main_tex,colour_uv)*color;
	vec4 data = packed_data(material_tex,uv,vec4(0.5,0.5,1,0));
	s.albedo = base.rgb;
	s.opacity = clamp(base.a * alpha_intensity,0.0,1.0);
	s.normal_ts = decode_normal(data.rg,normal_intensity);
	s.roughness = clamp(data.b*roughness_intensity,0.04,1.0);
	s.metallic = clamp(data.a*metallic_intensity,0.0,1.0);
	s.mesh = packed_data(mesh_data_tex,uv,vec4(0.5,1,0,0));
	s.mesh.r = clamp(0.5+(s.mesh.r-0.5)*curvature_intensity,0.0,1.0);
	s.mesh.g = clamp(mix(1.0,s.mesh.g,ao_intensity),0.0,1.0);
	vec4 glow = texture(emission_tex,uv);
	s.emission = glow.rgb * glow.a * emission_color.rgb * emission_intensity;
#ifdef SHADING_MODEL_FOLIAGE
	s.transmission = 1.0 - s.mesh.b * thickness_strength;
#elif defined(SHADING_MODEL_CLEARCOAT)
	vec2 layer = texture(coat_tex,uv).rg;
	s.coat = vec2(coat_amount*layer.r,max(0.04,coat_roughness*layer.g));
#endif
	return s;
}

#ifdef DETAIL_ENABLE_ON
float detail_mask(vec4 paint, vec4 mesh, float up) {
#ifdef DETAIL_MASK_TYPE_VERTEX_R
	return paint.r;
#elif defined(DETAIL_MASK_TYPE_VERTEX_G)
	return paint.g;
#elif defined(DETAIL_MASK_TYPE_VERTEX_B)
	return paint.b;
#elif defined(DETAIL_MASK_TYPE_VERTEX_A)
	return paint.a;
#elif defined(DETAIL_MASK_TYPE_MESH_R)
	return mesh.r;
#elif defined(DETAIL_MASK_TYPE_MESH_G)
	return mesh.g;
#elif defined(DETAIL_MASK_TYPE_MESH_B)
	return mesh.b;
#elif defined(DETAIL_MASK_TYPE_MESH_A)
	return mesh.a;
#else
	return smoothstep(up_threshold-up_softness,up_threshold+up_softness,up);
#endif
}

SurfaceAttributes blend_detail(SurfaceAttributes s, vec2 uv, float mask) {
	vec4 layer = texture(detail_main_tex,uv);
	vec4 data = packed_data(detail_material_tex,uv,vec4(0.5,0.5,1,0));
	float w = mask * layer.a;
	s.albedo = mix(s.albedo,layer.rgb,w);
	vec3 n = decode_normal(data.rg,detail_normal_intensity);
	s.normal_ts = normalize(vec3(s.normal_ts.xy+n.xy*w,max(0.001,s.normal_ts.z*mix(1.0,n.z,w))));
	s.roughness = mix(s.roughness,clamp(data.b*detail_roughness_intensity,0.04,1.0),w);
	s.metallic = mix(s.metallic,clamp(data.a*detail_metallic_intensity,0.0,1.0),w);
	return s;
}
#endif

void fragment() {
	local_light = light_gain;
	SurfaceAttributes s = read_surface(UV);
#ifndef CULL_MODE_BACK
	// Forward+ already reverses the interpolated normal for back faces.
	if (!FRONT_FACING && !flip_back_normal) {
		NORMAL = -NORMAL;
	}
#endif
#ifdef DETAIL_ENABLE_ON
	float up = (mat3(INV_VIEW_MATRIX)*NORMAL).y;
	s = blend_detail(s,detail_uv,detail_mask(COLOR,s.mesh,up));
#endif
#ifdef PATINA_ENABLE_ON
	// Linear masks, independent of repeating grain and the GI lightmap channel.
	vec4 ageing = texture(patina_tex,patina_uv);
	vec3 marks = ageing.rgb * patina_strength * step(0.0,patina_uv.x);
	bool strip=ageing_mode==3 && timber_uv.x>0. && timber_uv.x<.999 && timber_uv.y>0.;
	if (strip) {
		ageing=texture(timber_sheet,timber_uv);
		marks=clamp(marks+ageing.rgb,0.,1.);
	}
	// Negative coordinates encode a periodic run. Fade before mips cross the gutter.
	bool milled=ageing_mode==3 && timber_uv.x < -4.0 && timber_uv.y>0.0;
	if (milled) {
		vec2 run=vec2(-timber_uv.x-8.,timber_uv.y);
		vec2 dx=dFdx(run), dy=dFdy(run);
		float pixels=max(abs(dx.y),abs(dy.y))*256.;
		float fade=1.-smoothstep(4.,12.,pixels);
		ageing=textureGrad(millwork_trim,run,dx,dy);
		ageing=mix(vec4(0.,0.,0.,.5),ageing,fade);
		marks=clamp(marks+ageing.rgb*vec3(.82,.71,.65),0.,1.);
	}
	if (ageing_mode==6) {
		// Shared run coordinates keep oxidation continuous across a union.
		float scale=texture(material_tex,UV*2.17).g;
		marks.r=clamp(marks.r*(.52+scale)+.17*tool_marks.y,0.,1.);
		marks.g*=.35+.65*tool_marks.x;
		s.roughness=clamp(s.roughness+.085*(scale-.5),.15,.85);
	}
	if (ageing_mode==1 || ageing_mode==2 || ageing_mode==4 || ageing_mode==5 || strip || milled) {
		// Surface gradient of the physical relief. Independent of the grain UV orientation.
		vec3 du=dFdx(VERTEX), dv=dFdy(VERTEX);
		vec3 co_u=cross(dv,NORMAL), co_v=cross(NORMAL,du);
		float area=dot(co_u,du);
		float height_m=ageing.a*(ageing_mode==1?.0026:(ageing_mode>=4?.00085:.002));
		vec3 slope=(co_u*dFdx(height_m)+co_v*dFdy(height_m))*sign(area)/max(abs(area),1e-10);
		s.normal_ts=normalize(s.normal_ts-vec3(clamp(vec2(dot(slope,TANGENT),dot(slope,BINORMAL)),vec2(-.38),vec2(.38)),0.));
		if (ageing_mode==1) {
			s.roughness=clamp(s.roughness-.083*marks.g,.2,.95);
			s.albedo*=1.-.38*marks.r;
		}
	}
#ifdef DETAIL_ENABLE_ON
	if (ageing_mode==3 || ageing_mode==1 || ageing_mode==4 || ageing_mode==5) {
		// Vary chipped shellac along exposed edges. Keep intact areas between worn runs.
		vec2 pos=UV;
		vec3 stroke=texture(detail_main_tex,pos*.63+vec2(.29,.54)).rgb;
		float abrasion=texture(detail_main_tex,pos*.91).a;
		float grain_break=smoothstep(.19,.67,abrasion+.13*s.normal_ts.x);
		float edge=clamp(max(tool_marks.x*geometry_finish,COLOR.a*2.15),0.,1.);
		if (ageing_mode==5) {
			// Distance to the two arrises of each board and the concave corbel.
			float drop=(finish_pos.y>1.56?1.851:1.435)-finish_pos.y;
			float x=finish_pos.x;
			float z=abs(finish_pos.z);
			float dist;
			if (patina_uv.y<.806) {
				float side=min(abs(.410-z),abs(.270-x));
				dist=min(length(vec2(side,drop)),length(vec2(min(abs(.410-z),abs(.255-x)),drop-.028)));
				dist=min(dist,length(vec2(.410-z,.270-x)));
			} else {
				float arc=(length((vec2(x,drop)-vec2(.230,.203))/vec2(.209,.161))-1.)*.17;
				dist=length(vec2(abs(z-.315)-.016,min(abs(arc),abs(.203-drop))));
			}
			float lip=1.-smoothstep(.001,.005,dist);
			edge=max(edge,.76*lip);
			marks.b+=lip*(.21+.44*grain_break);
		}
		// Keep the break-up continuous where grain projection changes at a fillet.
		vec2 local_cut=vec2(finish_pos.x+.577*finish_pos.z,finish_pos.y-.811*finish_pos.z);
		float patch=texture(detail_main_tex,local_cut*1.54+vec2(.237,.513)).a;
		float contact=smoothstep(.23,.68,patch*.72+abrasion*.28);
		float rubbed=edge*(.32+.38*grain_break+.30*contact)*(1.-tool_marks.y*.65);
		// Exposed fibres stay legible in the diffuse colour under soft light.
		vec3 sapwood=max(stroke*vec3(.96,.90,.80),s.albedo*vec3(1.56,1.48,1.33));
		s.albedo=mix(s.albedo,sapwood,.75*rubbed);
		s.roughness=clamp(s.roughness-.115*rubbed+.084*edge*(1.-grain_break),.16,.96);
	}
#endif
	float dust = marks.r * (1.0 - 0.55*marks.g);
	float metal = s.metallic;
	s.albedo *= 1.0 - vec3(0.40,0.44,0.47)*dust;
	s.albedo *= 1.0 + marks.g*0.09 + marks.b*vec3(0.62,0.53,0.40);
	s.roughness = clamp(s.roughness + dust*0.15 - marks.g*0.14 + marks.b*0.17,0.09,1.0);
	// Desaturate tarnished recesses while retaining clean polished rims.
	s.albedo = mix(s.albedo,vec3(0.092,0.076,0.052),metal*dust*0.34);
	s.metallic = metal * (1.0 - dust*0.36);
	s.normal_ts = normalize(vec3(s.normal_ts.xy*(1.0-0.32*marks.g),s.normal_ts.z));
#endif
	// Bake-derived selection, broken up with the local finish, not a uniform bright outline.
	if (geometry_finish > 0.0) {
		float grain = clamp(0.65+0.23*s.normal_ts.x+0.21*s.normal_ts.y+0.48*(s.roughness-0.38),0.24,1.0);
		float recess = clamp(tool_marks.y*geometry_finish*grain,0.0,1.0);
		float polish = clamp(tool_marks.x*geometry_finish*(1.0-recess)*(1.22-grain*0.6),0.0,1.0);
		s.albedo *= mix(vec3(1.0),vec3(0.62,0.52,0.42),recess);
		s.albedo *= 1.0+mix(vec3(0.34,0.27,0.18),vec3(0.16),s.metallic)*polish;
		s.roughness = clamp(s.roughness+0.21*recess-0.145*polish,0.085,1.0);
		s.metallic *= 1.0-0.32*recess;
		s.normal_ts = normalize(vec3(s.normal_ts.xy*(1.0-0.35*polish),s.normal_ts.z));
	}
#ifdef ALPHA_CLIP_ENABLE_ON
	float threshold = alpha_cutoff;
#ifdef SHADING_MODEL_FABRIC
    if (pile_height_mm > 0.0) {
        // Nested masks share one fibre field. Mips converge to the woven base.
        float fibres = texture(material_tex,UV).g;
        s.opacity *= smoothstep(0.41,0.61,fibres);
        s.albedo *= 1.0 + 0.034*pile_height_mm;
    }
#endif
	if (alpha_dither) {
		float noise = fract(52.982 * fract(dot(floor(FRAGCOORD.xy),vec2(0.06711056,0.00583715))));
		threshold = clamp(threshold+noise-0.5,0.00001,1.0);
	}
	if (s.opacity < threshold) { discard; }
#endif
#if defined(SURFACE_TYPE_TRANSPARENT) && !defined(SHADING_MODEL_GLASS)
	ALPHA = s.opacity;
#endif
	vec3 mapped = mat3(TANGENT,BINORMAL,NORMAL)*s.normal_ts;
	mapped = dot(mapped,mapped)>0.00001 ? normalize(mapped) : NORMAL;
#ifdef SHADING_MODEL_FOLIAGE
	leaf_transmission = s.transmission;
	SPECULAR = 0.5 * sqrt(leaf_specular);
#elif defined(SHADING_MODEL_CLEARCOAT)
	coat_normal = normalize(mix(NORMAL,mapped,coat_normal_strength));
	coat_layer = s.coat;
	CLEARCOAT = s.coat.x;
	CLEARCOAT_ROUGHNESS = s.coat.y;
#endif
	NORMAL = mapped;
#ifdef SHADING_MODEL_GLASS
	// Thin dielectric. The framebuffer already holds the transmitted scene.
	float nv = clamp(abs(dot(mapped,VIEW)),0.0,1.0);
	float f0 = glass_f0();
	float f = (f0+(1.0-f0)*pow(1.0-nv,5.0))*glass_reflection;
	float thickness = glass_thickness_mm;
#ifdef GLASS_REFRACTION_ON
	thickness += COLOR.a * glass_extra_mm_vertex_a * (1.0+2.5*pow(1.0-nv,2.0));
#endif
	float path_mm = thickness * inversesqrt(max(0.04,1.0-(1.0-nv*nv)/(glass_ior*glass_ior)));
	vec3 trans = pow(max(glass_transmittance,vec3(0.0001)),vec3(path_mm*0.1));
	float through = dot(trans,vec3(0.2126,0.7152,0.0722));
	ALPHA = (1.0-through*(1.0-f))*s.opacity;
	PREMUL_ALPHA_FACTOR = s.opacity;
	ALBEDO = vec3(0.0);
	SPECULAR = min(1.0,sqrt(f0*glass_reflection/0.16));
	ROUGHNESS = s.roughness;
	METALLIC = 0.0;
	EMISSION = s.emission;
#ifdef GLASS_REFRACTION_ON
	// Reproject through a thin slab. Reject the offset if it crosses a foreground object.
	vec3 ray = refract(-VIEW,faceforward(mapped,-VIEW,mapped),1.0/glass_ior);
	vec4 clip = PROJECTION_MATRIX*vec4(VERTEX+ray*(path_mm*0.001*glass_distortion),1.0);
	vec2 uv = clip.xy/max(clip.w,0.001)*0.5+0.5;
	vec2 margin = min(uv,1.0-uv);
	float z = textureLod(glass_depth,uv,0.0).r;
	vec4 bg = INV_PROJECTION_MATRIX*vec4(uv*2.0-1.0,z,1.0);
	float valid = smoothstep(0.0,0.025,VERTEX.z-bg.z/max(bg.w,0.00001))*smoothstep(0.0,0.018,min(margin.x,margin.y));
	vec2 sample_uv = mix(SCREEN_UV,uv,valid);
	vec3 behind = textureLod(glass_screen,sample_uv,0.0).rgb * EXPOSURE;
	ALPHA = s.opacity;
	PREMUL_ALPHA_FACTOR = s.opacity;
	EMISSION = behind * trans * (1.0-f) + s.emission;
	if (dot(glass_source_radiance,glass_source_radiance)>0.0) {
		vec3 r = mat3(INV_VIEW_MATRIX)*reflect(-VIEW,mapped);
		vec3 delta = glass_source_center - (INV_VIEW_MATRIX*vec4(VERTEX,1.0)).xyz;
		vec3 axis = cross(glass_source_right,glass_source_up);
		float t = dot(delta,axis)/min(dot(r,axis),-0.0001);
		vec3 hit = t*r-delta;
		vec2 st = vec2(dot(hit,glass_source_right),dot(hit,glass_source_up));
		st /= max(vec2(0.0001),vec2(dot(glass_source_right,glass_source_right),dot(glass_source_up,glass_source_up)));
		vec2 card_uv = 0.5+st*vec2(0.5,-0.5);
		float light = texture(glass_source_mask,card_uv,s.roughness*4.0).r;
		float visible = step(0.0,t)*step(dot(r,axis),-0.0001)*step(max(abs(st.x),abs(st.y)),1.0);
		EMISSION += glass_source_radiance * (glass_source_visibility*visible*f*light);
	}
#endif
	// Optional fill from the same glass capture; keep the original direct and probe lighting.
	if (glass_capture_strength > 0.) {
		vec2 capture_uv = .5 + glass_capture_scale * (glass_capture_uv(VIEW, mapped) - .5);
#ifndef GLASS_REFRACTION_ON
		// Slightly uneven drawn panes. Distort only the reflection, leaving the skyline sharp.
		vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX,1.)).xyz;
		capture_uv += .004 * sin(wp.yx * vec2(19.,36.) + wp.z * 6.);
#endif
		vec3 fill_light = glass_capture_sample(glass_capture, capture_uv, glass_capture_softness);
		float gain = glass_capture_strength * glass_source_visibility * s.opacity;
		EMISSION += fill_light * (gain * EXPOSURE);
#ifndef GLASS_REFRACTION_ON
		ALPHA += (1. - ALPHA) * gain * (.16 + .32 * fill_light.r);
#endif
	}
#else
	ALBEDO = s.albedo * mix(vec3(1.0), COLOR.rgb, vertex_tint);
#if defined(SHADING_MODEL_FABRIC) && defined(CLOTH_SCATTER_ON)
	SSS_STRENGTH = fiber_scatter;
#endif
	ROUGHNESS = s.roughness;
	METALLIC = s.metallic;
	// Only tagged instances receive the attic's local bounce corrections.
	if (attic_zone != 0) {
		vec3 p = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
		if (attic_zone == 1) {
			// Wrap the same falloff around both faces of the plaster corner.
			vec2 offset = p.xz + vec2(2.15, 2.05);
			float d = length(offset * vec2(1.25, 0.85));
			float height = 1.0 - smoothstep(2.28, 2.67, p.y);
			float seam = (1.0 - smoothstep(0.0, 0.14, d)) * height;
			vec3 bisector = mat3(VIEW_MATRIX) * normalize(vec3(1.0, 0.0, 1.0));
			if (seam > 0.0) { NORMAL = normalize(mix(NORMAL, bisector, seam)); }
			local_light *= 1.0 - 0.57 * height * (1.0 - smoothstep(0.12, 0.96, d));
		} else if (attic_zone == 2) {
			// Two left roof bays flanking the rafter at z = -0.45.
#ifdef PATINA_ENABLE_ON
			vec3 board = finish_pos;
			if (board.x < 0.0 && board.z > -1.35 && board.z < 0.48) {
				ALBEDO *= vec3(1.32, 1.32, 1.08);
			}
#endif
		} else if (attic_zone == 3) {
			float study = (1.0 - smoothstep(-1.27, -0.83, p.x)) * smoothstep(-1.30, -0.72, p.z);
			// Keep the foreground planks outside the desk and boiler footprints.
			float front = mix(1.27, 0.12, smoothstep(-1.67, -1.17, p.x));
			study *= 1.0 - smoothstep(front, front + 0.32, p.z);
			float tea = (1.0 - smoothstep(0.57, 0.94, abs(p.x))) * (1.0 - smoothstep(-1.53, -1.09, p.z));
			local_light *= 1.0 - (0.42 * study + 0.59 * tea) * (1.0 - smoothstep(0.49, 0.74, p.y));
		} else if (attic_zone == 4) {
			local_light *= mix(0.75, 1.0, smoothstep(0.44, 0.65, p.y));
		} else if (attic_zone == 5) {
			local_light *= mix(0.40, 1.0, smoothstep(0.51, 0.68, p.y));
		}
	}
	AO = s.mesh.g * local_light;
	AO_LIGHT_AFFECT = 1.0 - local_light;
	// Attenuate reflected fill on metals as well as the direct highlight.
	ALBEDO *= mix(1.0, light_gain, 0.62 * METALLIC);
	EMISSION = s.emission;
#endif
}
