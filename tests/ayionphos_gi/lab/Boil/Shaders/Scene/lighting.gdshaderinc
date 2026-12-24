struct DirectLighting {
	vec3 diffuse;
	vec3 specular;
};

float pow5(float x) {
	return x*x*x*x*x;
}

// GGX with height-correlated Smith visibility, including the incident cosine.
float ggx(float nl, float nv, float nh, float rough) {
	float a2 = max(pow(rough,4.0),0.00000256);
	float d = (1.0-nh*nh)+nh*nh*a2;
	float vis = nl*sqrt(nv*nv*(1.0-a2)+a2) + nv*sqrt(nl*nl*(1.0-a2)+a2);
	return nl*a2/(PI*d*d*max(2.0*vis,0.00001));
}

DirectLighting default_bxdf(vec3 n, vec3 l, vec3 v, vec3 h, vec3 base, float rough, float metal) {
	float nl = max(dot(n,l),0.0);
	float nv = max(dot(n,v),0.001);
	vec3 f0 = mix(vec3(0.04),base,metal);
	vec3 f = mix(f0,vec3(1.0),pow5(1.0-clamp(dot(v,h),0.0,1.0)));
	DirectLighting result;
	// Forward+ applies albedo and (1-metallic) after light accumulation.
	result.diffuse = vec3(nl/PI)*0.96;
	result.specular = f*ggx(nl,nv,clamp(dot(n,h),0.0,1.0),rough);
	return result;
}

#ifdef SHADING_MODEL_FOLIAGE
DirectLighting foliage_bxdf(DirectLighting b, vec3 n, vec3 l, vec3 v, vec3 base, float thin) {
	b.specular *= leaf_specular;
	float wrap = transmission_wrap;
	float back = max(wrap-dot(n,l),0.0)/((1.0+wrap)*(1.0+wrap));
	// Thin lamina: concentrate transmitted light around the incident ray.
	float a2 = clamp(1.5/(1.0+scatter_power),0.12,0.75);
	float mu = clamp(-dot(l,v),0.0,1.0);
	float d = 1.0-(1.0-a2)*mu*mu;
	float phase = a2/(d*d);
	// Godot multiplies diffuse by albedo. Partially decouple transmission from surface pigment.
	vec3 gain = mix(vec3(1.0),clamp(0.56*inversesqrt(max(base,vec3(0.025))),vec3(1.0),vec3(2.6)),pigment_lift);
	b.diffuse += transmission_color * gain * (thin*transmission_strength*back*(0.28+0.86*phase)/PI);
	return b;
}
#elif defined(SHADING_MODEL_FABRIC)
DirectLighting fabric_bxdf(DirectLighting b, vec3 n, vec3 l, vec3 v, vec3 h) {
	float nl = max(dot(n,l),0.0);
	float nv = max(dot(n,v),0.001);
	float nh = max(dot(n,h),0.0);
	float inv_r = 1.0/(sheen_roughness*sheen_roughness);
	float charlie = (2.0+inv_r)*pow(max(1.0-nh*nh,0.0),0.5*inv_r)/(2.0*PI);
	float visibility = 0.25/max(nl+nv-nl*nv,0.001);
	b.diffuse *= 1.0-0.25*sheen_strength;
	b.specular = mix(b.specular,sheen_color*charlie*visibility*nl,sheen_strength);
	return b;
}
#elif defined(SHADING_MODEL_CLEARCOAT)
DirectLighting clearcoat_bxdf(DirectLighting b, vec3 n, vec3 l, vec3 v, vec3 h, vec2 layer) {
	float nl = max(dot(n,l),0.0);
	float nv = max(dot(n,v),0.001);
	float f = 0.04+0.96*pow5(1.0-clamp(dot(v,h),0.0,1.0));
	float through = mix(1.0,(1.0-f)*(1.0-f),layer.x);
	b.diffuse *= through;
	b.specular = b.specular*through + vec3(layer.x*f*ggx(nl,nv,clamp(dot(n,h),0.0,1.0),layer.y));
	return b;
}
#endif

DirectLighting integrate_bxdf(vec3 layer_n, vec2 layer_data, vec3 n, vec3 l, vec3 v, vec3 base, float rough, float metal) {
	vec3 h = (l+v)/max(length(l+v),0.00001);
	DirectLighting b = default_bxdf(n,l,v,h,base,rough,metal);
#ifdef SHADING_MODEL_FOLIAGE
	b = foliage_bxdf(b,n,l,v,base,layer_data.x);
#elif defined(SHADING_MODEL_GLASS)
	float f = mix(glass_f0(),1.0,pow5(1.0-clamp(dot(v,h),0.0,1.0)));
	b.diffuse = vec3(0.0);
	b.specular = vec3(glass_reflection*f*ggx(max(dot(n,l),0.0),max(dot(n,v),0.001),clamp(dot(n,h),0.0,1.0),rough));
#elif defined(SHADING_MODEL_FABRIC)
	b = fabric_bxdf(b,n,l,v,h);
#elif defined(SHADING_MODEL_CLEARCOAT)
	b = clearcoat_bxdf(b,layer_n,l,v,h,layer_data);
#endif
	return b;
}

void light() {
	vec3 layer_n = NORMAL;
	vec2 layer_data = vec2(0.0);
#ifdef SHADING_MODEL_FOLIAGE
	layer_data.x = leaf_transmission;
#elif defined(SHADING_MODEL_CLEARCOAT)
	layer_n = coat_normal;
	layer_data = coat_layer;
#endif
	DirectLighting b = integrate_bxdf(layer_n,layer_data,NORMAL,LIGHT,VIEW,ALBEDO,ROUGHNESS,METALLIC);
	vec3 energy = LIGHT_COLOR*ATTENUATION*local_light;
	DIFFUSE_LIGHT += b.diffuse*energy*LIGHT_AREA_DIFFUSE_MULTIPLIER;
#if defined(SHADING_MODEL_FABRIC) && defined(CLOTH_SCATTER_ON)
	// Thin folds forward-scatter warm light, with a small diffuse tail
	// beyond the hard solar shadow. Keep the response on the upper folds.
	float backlight = smoothstep(0.0, 0.85, -dot(LIGHT, VIEW));
	float rim = 1.0 - max(dot(NORMAL, VIEW), 0.0);
	float wrap = 1.0 - smoothstep(-0.25, 0.54, dot(NORMAL, LIGHT));
	float through = fiber_transmission * backlight * (0.36 + 0.64 * rim * rim) * wrap;
	float up = smoothstep(-0.18, 0.56, dot(NORMAL, VIEW_MATRIX[1].xyz));
	float scatter = LIGHT_IS_DIRECTIONAL ? 0.045 * up * up : 0.0;
	DIFFUSE_LIGHT += vec3(1.0, 0.73, 0.39) * through * LIGHT_COLOR
			* mix(ATTENUATION, 1.0, scatter) * LIGHT_AREA_DIFFUSE_MULTIPLIER / PI;
#endif
	SPECULAR_LIGHT += b.specular*energy*SPECULAR_AMOUNT*LIGHT_AREA_SPECULAR_MULTIPLIER;
}
