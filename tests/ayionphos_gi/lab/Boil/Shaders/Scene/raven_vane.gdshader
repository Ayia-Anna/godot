shader_type spatial;
render_mode cull_disabled;
void fragment(){
	float w=abs(UV.x);
	float t=UV.y;
	float strand=186.*t+.52*sin(t*19.+w);
	float barbs=sin(6.28318*strand)*(1.-smoothstep(.22,.7,fwidth(strand)));
	float tufts=sin(124.*t+sin(t*38.)+w)*.55+.45*sin(329.*t+w*2.);
	vec3 ivory=mix(vec3(.26,.186,.108),vec3(.55,.472,.34),smoothstep(.02,.56,t));
	float vein=smoothstep(.0,.18,w);
	ALBEDO=ivory*(.58+.14*tufts+.14*barbs+.17*vein+.09*w);
	ROUGHNESS=.81;
	SPECULAR=.16;
	BACKLIGHT=ivory*.14;
}
