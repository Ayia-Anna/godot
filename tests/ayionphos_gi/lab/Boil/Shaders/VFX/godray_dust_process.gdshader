shader_type particles;
render_mode disable_force;
uniform float radius = 0.4;
uniform float height = 5.0;
uniform float center = 2.5;
uniform float size = 0.002;
uniform float velocity = 0.05;
uniform vec4 tint : source_color = vec4(1.0);

float random_value(inout uint seed) {
	seed = seed * 1664525u + 1013904223u;
	return float(seed >> 8u) / 16777216.0;
}

void start() {
	uint seed = RANDOM_SEED ^ (NUMBER * 2654435761u);
	float angle = TAU * random_value(seed);
	float r = radius * sqrt(random_value(seed));
	float scale = size * mix(0.75, 1.0, random_value(seed));
	TRANSFORM = mat4(mat3(1.0) * scale);
	TRANSFORM[3] = vec4(r * cos(angle), (random_value(seed) - 0.5) * height - center, r * sin(angle), 1.0);
	VELOCITY.x = random_value(seed) - 0.5;
	VELOCITY.y = random_value(seed) - 0.5;
	VELOCITY.z = random_value(seed) - 0.5;
	VELOCITY *= velocity;
	CUSTOM.x = 0.0;
	CUSTOM.y = 4.0 + random_value(seed) * 2.0;
	COLOR = vec4(tint.rgb, 0.0);
}

void process() {
	CUSTOM.x += DELTA;
	float age = CUSTOM.x / CUSTOM.y;
	COLOR.a = max(0.0, 1.0 - abs(age * 2.0 - 1.0));
	if (age >= 1.0) ACTIVE = false;
}
