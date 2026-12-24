struct VertexAttributes {
	vec3 position;
	vec2 uv;
#ifdef SHADING_MODEL_FOLIAGE
	vec2 root;
	float height;
	float phase;
#endif
};

#ifdef SHADING_MODEL_FOLIAGE
VertexAttributes apply_wind(VertexAttributes a, mat4 model, float time) {
	vec2 dir = wind_direction / max(length(wind_direction), 0.0001);
	if (wind_data == 3) {
		// Sample the same displacement field on leaf and stem at the petiole.
		vec3 pos = (model * vec4(a.position,1.0)).xyz;
		float phase3 = dot(pos, vec3(3.7,1.5,2.2));
		float clock = time * wind_speed;
		float gust = 0.73 + 0.27*sin(0.47*clock + phase3*0.32);
		float bend = sin(clock + phase3) + 0.31*sin(1.71*clock + 1.52*phase3);
		float twist = sin(3.23*clock + dot(pos,vec3(12.,8.,13.)))*flutter*a.phase;
		vec2 offset = dir*bend + vec2(-dir.y,dir.x)*(0.32*cos(1.26*clock+phase3)+twist);
		vec3 shift3 = vec3(offset.x,twist-bend*0.10,offset.y)*wind_strength*a.height*gust;
		a.position += inverse(mat3(model))*shift3;
		return a;
	}
	vec2 pivot = (model * vec4(a.root.x, root_y, a.root.y, 1.0)).xz;
	float phase = dot(pivot, vec2(1.7,2.3)) + a.phase * TAU;
	float t = time * wind_speed;
	float wave = sin(t + phase) + 0.35 * sin(1.83*t + phase*1.37);
	float ripple = sin(5.4*t + phase + dot(a.position,vec3(8.0,6.0,9.0)));
	vec2 shift = dir * (wave + flutter * ripple) * wind_strength * a.height * a.height;
	a.position += inverse(mat3(model)) * vec3(shift.x,0.0,shift.y);
	return a;
}
#endif

void vertex() {
	tool_marks = step(0.99,CUSTOM0.z)*vec2(max(CUSTOM0.z-1.0,0.0),CUSTOM0.w);
#ifdef PATINA_ENABLE_ON
	patina_uv = CUSTOM0.xy;
	finish_pos = VERTEX;
	timber_uv = CUSTOM0.zw;
	if (ageing_mode == 1) {
		patina_uv = (VERTEX.xz+vec2(2.4))/vec2(4.8,5.8);
	} else if (ageing_mode == 2) {
		bool side_wall = abs(NORMAL.x)>0.7;
		vec2 field = side_wall ? (VERTEX.zy+vec2(2.4,.3))/vec2(5.8,3.3) : (VERTEX.xy+vec2(2.5,.3))/vec2(5.,4.6);
		patina_uv = .5*(clamp(field,vec2(.002),vec2(.998))+vec2(step(0.,side_wall?VERTEX.x:VERTEX.z),side_wall?0.:1.));
	}
#endif
	VertexAttributes a;
	a.position = VERTEX;
	a.uv = UV;
#ifdef SHADING_MODEL_FOLIAGE
	a.root = vec2(0.0);
	a.height = clamp((VERTEX.y-root_y)/max(plant_height,0.001),0.0,1.0);
	a.phase = 0.0;
	if (wind_data == 3) {
		a.height = clamp(CUSTOM0.x,0.0,1.0);
		a.phase = clamp(CUSTOM0.y,0.0,1.0);
	} else if (wind_data == 1) {
		a.root = CUSTOM0.xy;
		a.height = COLOR.a;
	} else if (wind_data == 2) {
		a.root = CUSTOM1.xy;
		a.height = clamp(CUSTOM1.z,0.0,1.0);
		a.phase = CUSTOM1.w;
	}
	if (wind_strength > 0.0 && wind_speed > 0.0) {
		a = apply_wind(a, MODEL_MATRIX, TIME);
	}
#endif
#ifdef DETAIL_ENABLE_ON
#ifdef DETAIL_UV_CHANNEL_UV1
	detail_uv = a.uv;
#else
#ifdef DETAIL_UV_CHANNEL_UV2
	vec2 channel = UV2;
#elif defined(DETAIL_UV_CHANNEL_UV3)
	vec2 channel = CUSTOM0.xy;
#else
	vec2 channel = CUSTOM0.zw;
#endif
	float angle = radians(detail_uv_rotation);
	vec2 axis = vec2(cos(angle),sin(angle));
	detail_uv = mat2(axis,vec2(-axis.y,axis.x)) * (channel-detail_uv_pivot) + detail_uv_pivot;
#endif
	detail_uv = detail_uv * detail_tiling_offset.xy + detail_tiling_offset.zw;
#endif
#ifdef SHADING_MODEL_FABRIC
    // Normal offset rolls the shell over the bound edge.
    a.position += NORMAL * (0.001 * pile_height_mm * smoothstep(-0.1,0.85,NORMAL.y));
#endif
    VERTEX = a.position;
	UV = a.uv * tiling_offset.xy + tiling_offset.zw;
}
