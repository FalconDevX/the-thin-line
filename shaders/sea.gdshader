shader_type canvas_item;
// Morze widziane z góry: spokojna toń w kilku odcieniach, długie grzbiety fal biegnące z wiatrem
// (jasne kreski na grzbietach, ciemniejsze doliny), drobna zmarszczka i rzadkie grzywacze.
// Liczone na kratce px_size, żeby pasowało do pikselowego stylu gry.

uniform vec2 world_size = vec2(16000.0, 10000.0);
uniform vec2 world_origin = vec2(0.0, 0.0);
uniform vec2 wind_dir = vec2(1.0, 0.0);
uniform float wind_force = 1.0;
uniform float px_size = 3.0;
uniform float sea_time = 0.0;

float hash(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x), mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x), f.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		v += a * vnoise(p);
		p = p * 2.03 + vec2(17.0, 9.0);
		a *= 0.5;
	}
	return v;
}

// grzbiety fal: wąskie linie tam, gdzie szum przechodzi przez środek; q.x = wzdłuż wiatru
float crests(vec2 q, float scale, float speed, float width) {
	vec2 p = vec2((q.x - sea_time * speed) / scale, q.y / (scale * 3.2));
	float n = fbm(p + vec2(0.0, fbm(p * 0.5) * 1.5));
	float phase = fract(n * 5.0);
	return smoothstep(width, 0.0, abs(phase - 0.5)) * smoothstep(0.25, 0.6, vnoise(p * 0.8 + 7.0));
}

void fragment() {
	vec2 w = world_origin + UV * world_size;
	w = floor(w / px_size) * px_size;
	vec2 wd = normalize(wind_dir);
	vec2 wp = vec2(-wd.y, wd.x);
	vec2 q = vec2(dot(w, wd), dot(w, wp));
	float t = sea_time;
	// toń: duże, łagodne plamy głębi + powolna martwa fala
	float big = fbm(w * 0.00045 + vec2(t * 0.003, 0.0));
	float swell = 0.5 + 0.5 * sin(q.x * 0.011 - t * 0.7 + fbm(q * vec2(0.0015, 0.004)) * 5.0);
	vec3 deep = vec3(0.050, 0.165, 0.255);
	vec3 mid = vec3(0.070, 0.225, 0.320);
	vec3 high = vec3(0.095, 0.285, 0.375);
	vec3 col = mix(deep, mid, smoothstep(0.3, 0.7, big));
	col = mix(col, high, swell * 0.45);
	// drobna zmarszczka
	float rip = fbm(vec2(q.x * 0.035 - t * 0.9, q.y * 0.012));
	col *= 0.94 + 0.12 * rip;
	// grzbiety: dwie skale
	float c1 = crests(q, 260.0, 26.0, 0.045);
	float c2 = crests(q + vec2(900.0, 400.0), 110.0, 40.0, 0.05) * 0.6;
	float crest = clamp(c1 + c2, 0.0, 1.0);
	col = mix(col, vec3(0.20, 0.44, 0.52), crest * 0.55);
	// grzywacze: tylko na najwyższych grzbietach, rzadko, mocniej przy silnym wietrze
	float cap = c1 * smoothstep(0.62, 0.9, swell) * step(1.0 - 0.3 * wind_force, hash(floor(w / px_size / 2.0) + floor(t * 1.2)));
	col = mix(col, vec3(0.84, 0.92, 0.93), cap * 0.8);
	col = floor(col * 48.0 + 0.5) / 48.0;
	COLOR = vec4(col, 1.0);
}
