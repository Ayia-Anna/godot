shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_back;

uniform sampler2D backdrop : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D depth_map : hint_depth_texture, filter_nearest, repeat_disable;
uniform sampler2D window_mask : filter_linear_mipmap, repeat_disable;
uniform sampler2D dew_map : filter_linear_mipmap, repeat_enable;
uniform sampler2D matcap : source_color, filter_linear_mipmap, repeat_enable;
instance uniform float glass_source_visibility : hint_range(0.,1.) = 1.;
uniform float condensation : hint_range(0.,1.) = 1.;
uniform float wall_mm : hint_range(1.,6.) = 2.6;

#include "glass_capture.gdshaderinc"

void fragment() {
	vec3 n = normalize(NORMAL);
	float nv = clamp(dot(n, VIEW), 0., 1.);
	vec3 ray = refract(-VIEW, n, 1./1.49);
	// Travel to the INSIDE of the shell before sampling the fixed condensation map.
	float travel = .001 * wall_mm / max(.65, -dot(ray,n));
	vec2 inner_uv = UV + travel * vec2(dot(ray,TANGENT),dot(ray,BINORMAL)) / vec2(1.08,.72);
	vec4 dew = texture(dew_map,inner_uv,-.36);
	float wet = dew.a * condensation * (1.-smoothstep(.79,.82,UV.y));
	vec2 slope = (dew.rg * 2. - 1.) / max(.36,dew.a);
	vec3 lens = normalize(n + .94 * (TANGENT * slope.x + BINORMAL * slope.y));
	float thick = COLOR.a;
	vec3 offset = (lens - n) * (.018 * wet);
	vec4 clip = PROJECTION_MATRIX * vec4(VERTEX + ray * (travel + .041 * thick) + offset, 1.);
	vec2 uv = clip.xy / max(.001, clip.w) * .5 + .5;
	float z = textureLod(depth_map,uv,0.).r;
	vec4 hit = INV_PROJECTION_MATRIX * vec4(uv * 2. - 1.,z,1.);
	vec2 margin = min(uv,1.-uv);
	float valid = smoothstep(0.,.01,VERTEX.z - hit.z / max(hit.w,.00001))
		* smoothstep(0.,.018,min(margin.x,margin.y));
	vec3 scene = textureLod(backdrop, mix(SCREEN_UV,uv,valid), 0.).rgb;

	// Keep the arched window tied to the room and the operating shutters.
	vec3 world = (INV_VIEW_MATRIX * vec4(VERTEX,1.)).xyz;
	vec3 r = mat3(INV_VIEW_MATRIX) * reflect(-VIEW,n);
	float t = (-2.21 - world.z) / min(-.001,r.z);
	vec2 st = (world.xy + t * r.xy - vec2(0.,1.855)) / vec2(2.88,-2.4) + .5;
	float window = texture(window_mask,st,.85).r * step(r.z,-.001) * step(0.,t)
		* step(max(abs(st.x-.5),abs(st.y-.5)),.5) * glass_source_visibility;
	vec2 cap = glass_capture_uv(VIEW,n);
	vec3 m = glass_capture_sample(matcap,cap,5.);
	float edge = 1.-smoothstep(.03,.39,nv);
	float mass = max(thick,edge*.55);
	vec3 bent = glass_capture_sample(matcap,cap + .34 * mass,3.5);
	vec3 glass = mix(scene, vec3(.035,.044,.042) + .52*bent, mass*.67);
	// The moving window remains the main reflection, with a softer studio fill.
	glass += m * (.155 + .67 * thick) * mix(.16,1.,glass_source_visibility);
	glass += vec3(1.,.97,.91) * window * .74;

	// Each convex bead has a shadowed shoulder, a lower caustic and a pin highlight.
	float pin = exp(-dot(slope-vec2(-.31,.43),slope-vec2(-.31,.43))*24.);
	float crescent = smoothstep(.18,.83,-slope.y) * (.35+.65*dew.b);
	vec3 bead = glass * (.44 + .42*dew.b) + vec3(.81,.93,1.) * (.18*crescent + .98*pin);
	ALBEDO = mix(glass,bead,wet);
	ALPHA = 1.;
}
