shader_type spatial;
render_mode blend_mix, unshaded, depth_draw_never, cull_back;

uniform sampler2D backdrop : hint_screen_texture, filter_linear, repeat_disable;
uniform float strength : hint_range(0.,1.) = .88;

void fragment() {
	vec2 q = UV;
	q.x *= 1. + .13*q.y;
	float d = dot(q,q);
	float aa = clamp(fwidth(d),.05,1.);
	float face = smoothstep(.14,.53,dot(normalize(NORMAL),VIEW));
	float pin = exp(-dot(q-vec2(-.31,.42),q-vec2(-.31,.42))*18.);
	float pool = smoothstep(.18,.86,-q.y);
	vec2 offset = vec2(q.x,-q.y) * vec2(PROJECTION_MATRIX[0][0],abs(PROJECTION_MATRIX[1][1])) * .002 / max(.14,-VERTEX.z);
	vec3 bg = textureLod(backdrop,SCREEN_UV+offset,0.).rgb;
	ALBEDO = bg*(.93-.54*d)+vec3(.87,.95,1.)*(.86*pin+.17*pool);
	ALPHA = strength * face * (1.-smoothstep(1.-aa,1.,d));
}
