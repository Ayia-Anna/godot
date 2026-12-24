shader_type spatial;
uniform float shell;
uniform sampler2D fibres : filter_linear_mipmap, repeat_enable;
varying float layer;
void vertex(){
 layer=shell;
 VERTEX+=NORMAL*.00135*shell;
}
void fragment(){
 vec4 patch=texture(fibres,UV);
 float tufts=texture(fibres,UV*1.34,-1.2).b;
 vec2 p=UV-.5;
 float islands=min(min(length((p-vec2(-.217,.115))*vec2(.83,1.27)),length((p-vec2(.234,.081))*vec2(1.,.84))),min(length((p-vec2(-.11,-.225))*vec2(.64,1.)),length((p-vec2(.046,.202))*vec2(1.32,1.))));
 float moss=smoothstep(.11,.17,.265-islands+.14*(patch.r-.5)+.055*(tufts-.5));
 if(layer>0. && (moss<.25 || tufts*.63+patch.r*.37<.31+.16*layer))discard;
 vec3 body=mix(vec3(.021,.013,.006),vec3(.056,.086,.012),smoothstep(.24,.56,patch.r));
 vec3 tip=mix(vec3(.091,.145,.023),vec3(.21,.235,.096),smoothstep(.53,.83,patch.g));
 vec3 soil=mix(vec3(.014,.008,.005),vec3(.085,.047,.025),patch.g*tufts);
 ALBEDO=mix(soil,mix(body,tip,clamp(layer*.26+patch.r*.56,0.,1.)),moss)*(.28+tufts*1.34);
 NORMAL_MAP=vec3(.5+(tufts-.5)*.68,.5+(texture(fibres,UV*1.1,-1.).b-.5)*.68,1.);
 ROUGHNESS=.84;
}
