shader_type spatial;
render_mode unshaded, depth_draw_never, cull_back;
uniform sampler2D matcap : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform sampler2D window_mask : hint_default_black, filter_linear_mipmap_anisotropic, repeat_disable;
instance uniform float glass_source_visibility : hint_range(0.,1.) = 1.;
uniform bool lining = false;
#include "glass_capture.gdshaderinc"
void fragment(){
	vec3 n=normalize(NORMAL);
	float h=UV.x;
	float foot=exp(-pow(abs(h-3.)/2.3,2.));
	float lip=smoothstep(41.,45.,h);
	float side=cross(VIEW,n).y;
	float gold=exp(-pow(abs(side+.54)*2.1,2.));
	float edge=pow(1.-clamp(dot(n,VIEW),0.,1.),3.);
	vec2 cap_uv=glass_capture_uv(VIEW,n);
	vec3 cap=mix(texture(matcap,cap_uv).rgb,glass_capture_sample(matcap,cap_uv,2.2),lip);
	vec3 r=mat3(INV_VIEW_MATRIX)*reflect(-VIEW,n);
	// Project the arched light onto a room-oriented reflection card.
	float facing=dot(r,vec3(.78,0.,-.626));
	vec2 st=vec2(dot(r,vec3(.626,0.,.78)),-r.y)/max(.08,facing);
	st=st*vec2(1.34,.93)+vec2(.5,.28);
	vec2 margin=min(st,1.-st);
	float aperture=smoothstep(.012,.045,min(margin.x,margin.y));
	float window=texture(window_mask,st,.25).r*aperture*glass_source_visibility;
	window*=1.-.74*lip;
	float gloss=exp(-pow(abs(side-.52)*4.,2.));
	vec3 amber=vec3(.011,.004,.001)+vec3(.82,.24,.012)*(.18+.82*gold)*foot;
	amber+=vec3(.066,.021,.003)*smoothstep(32.,42.,h)*gold;
	vec3 shine=vec3(.025,.023,.02)*gloss+vec3(.08,.066,.05)*edge;
	shine+=vec3(.57,.55,.52)*window;
	ALBEDO=amber+shine+cap*(.56+.12*lip);
	ALPHA=.995;
	if (lining) {
		float glow=exp(-pow(abs(h-56.)/4.,2.));
		ALBEDO=vec3(.023,.006,.001)+vec3(.69,.245,.014)*glow*(.27+.73*gold)+.09*cap;
		ALPHA=.99;
	}
}
