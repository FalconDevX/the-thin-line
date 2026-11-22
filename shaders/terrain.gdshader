shader_type canvas_item;
// Teren rysowany w całości na GPU: niskorozdzielcze mapy danych + kafelkowany szum detalu.
// Pola: działki (Voronoi z zawirowanymi granicami) dzielone na zagony, gęste przy osadach i drogach,
// rzadkie daleko od ludzi (tam dzikie łąki/wrzosowiska). Haszowanie pcg2d jest lustrzane w terrain.gd,
// więc CPU zna te same granice działek (drzewa w żywopłotach).

uniform sampler2D ground_tex : filter_linear;
uniform sampler2D forest_tex : filter_linear;
uniform sampler2D lake_tex : filter_linear;
uniform sampler2D lake_style_tex : filter_nearest;   // styl jeziora * 40/255: 1 trzciny, 2 plaża, 3 skały, 4 bagno, 5 wyspa (0 = rzeka)
uniform sampler2D mount_tex : filter_linear;
uniform sampler2D swamp_tex : filter_linear;
uniform sampler2D ravine_tex : filter_linear;
uniform sampler2D feat_tex : filter_linear;        // R = rzeka, G = droga, B = brzeg
uniform sampler2D ford_tex : filter_linear;        // płycizna (bród) przy mostach
uniform sampler2D farm_tex : filter_nearest;       // R = uprawy, G = kierunek zagonów (kąt/2π), B = rdzeń osady
uniform sampler2D farm_lin : filter_linear;        // ta sama mapa, wygładzona (przejścia pikseli)
uniform sampler2D detail_tex : repeat_enable, filter_linear_mipmap;
uniform sampler2D height_tex : filter_linear;      // rzeźba terenu 0..1 (siatka co 32 jednostki, węzły w rogach)
uniform vec2 height_scale = vec2(0.0000833, 0.000125);
uniform vec2 height_texel = vec2(0.0027, 0.004);
uniform float relief_k = 1.0;                      // siła cieniowania rzeźby
uniform float contrast = 1.06;                     // kontrast końcowy
uniform float cloud_k = 0.15;                      // głębokość cieni chmur
uniform float road_t = 0.36;                       // próg maski drogi: wyższy = węższa droga na obrazie
uniform float row_k = 1.0;                         // widoczność rzędów i bruzd na polach (0 = gładkie pola)
uniform float field_whole = 0.16;                  // udział bloków będących jednym dużym polem
uniform float water_dull = 0.0;                    // 0 = błękitna woda z palety, 1 = woda "z lotu ptaka": stalowa toń, odbicie nieba, smugi nurtu, łachy
uniform float paper = 0.0;                         // 0 = teren, 1 = stara mapa sztabowa (kamera daleko)
uniform float field_scale = 1.0;                   // skala zagonów i pól w bloku
uniform vec2 map_size = vec2(12000.0, 8000.0);
uniform vec2 data_texel = vec2(0.00133, 0.002);
uniform vec2 farm_scale = vec2(0.0000833, 0.000125);
uniform float forest_t = 0.64;
uniform float lake_t = 0.82;
uniform float mount_t = 0.74;
uniform float swamp_t = 0.80;
uniform int field_seed = 0;
uniform float field_cell = 470.0;
uniform vec4 warp_ph = vec4(0.0);
// Styl lekko pikselowy: teren próbkowany na siatce "pikseli" zakotwiczonej w świecie (nie pływa przy przesuwaniu).
// pix = rozmiar piksela w jednostkach świata - ustawiany z kamery (potęga dwójki ~2 piksele ekranu).
uniform float pix = 2.0;
uniform float color_levels = 72.0;   // posteryzacja kolorów (mniej = bardziej "retro")

// --- paleta motywu (teatr wojny / pora roku)
uniform vec3 grass_dark = vec3(0.25, 0.38, 0.16);
uniform vec3 grass_light = vec3(0.37, 0.48, 0.21);
uniform vec3 grass_dry = vec3(0.53, 0.56, 0.29);
uniform vec3 grass_wet = vec3(0.20, 0.36, 0.15);
uniform vec3 heath_c = vec3(0.38, 0.38, 0.21);
uniform float flowers = 1.0;
uniform int grass_style = 0;   // faktura trawy z bliska: 0 kępki, 1 źdźbła, 2 kępy z cieniem, 3 dither, 4 koszone pasy, 5 gęsta łąka
uniform vec3 flower_a = vec3(0.95, 0.88, 0.45);
uniform vec3 flower_b = vec3(0.88, 0.86, 0.95);
uniform vec3 crop_wheat = vec3(0.77, 0.66, 0.33);
uniform vec3 crop_plough = vec3(0.45, 0.34, 0.22);
uniform vec3 crop_veg = vec3(0.28, 0.45, 0.17);
uniform vec3 crop_hay = vec3(0.63, 0.62, 0.35);
uniform vec3 crop_pasture = vec3(0.33, 0.47, 0.19);
uniform vec4 crop_cum = vec4(0.32, 0.54, 0.68, 0.84);   // skumulowane udziały: pszenica, orka, warzywa, siano (reszta pastwisko)
uniform vec3 hedge_c = vec3(0.16, 0.29, 0.11);
uniform vec3 floor_a = vec3(0.12, 0.21, 0.08);
uniform vec3 floor_b = vec3(0.22, 0.20, 0.11);
uniform vec3 water_a = vec3(0.36, 0.55, 0.50);
uniform vec3 water_b = vec3(0.17, 0.38, 0.43);
uniform vec3 water_c = vec3(0.08, 0.22, 0.31);
uniform vec3 road_a = vec3(0.52, 0.43, 0.30);
uniform vec3 road_b = vec3(0.62, 0.53, 0.38);
uniform vec3 sand_c = vec3(0.63, 0.58, 0.42);
uniform float snow = 0.0;
uniform float desert = 0.0;
uniform float mud = 0.0;
uniform vec3 grade = vec3(1.0);
uniform float sat = 0.96;
// --- pora dnia (Terrain.set_time_of_day): wartości domyślne = dawny wygląd (południe, światło z lewej-góry)
uniform vec3 tint = vec3(1.0);            // barwa światła (mnoży gotowy kolor terenu)
uniform vec2 sun_dir = vec2(1.0, 1.0);    // wagi spadku (x, y) w cieniowaniu rzeźby: (1,1) = słońce z lewej-góry
uniform float light_k = 1.0;              // siła światłocienia rzeźby (nisko stojące słońce = dłuższe cienie)

float dlod(float scale) {
	// jawny poziom mipmapy: próbkowanie ze skokami (siatka pikseli) psuje automatyczny wybór → szwy
	return max(0.0, log2(pix * 512.0 / scale));
}

float detail(vec2 wp, float scale) {
	return textureLod(detail_tex, wp / scale, dlod(scale)).r;
}

// wygładzona wersja (wyższy poziom mipmapy): duże płaty bez postrzępionego "pieprzu" na krawędziach
float detail_s(vec2 wp, float scale) {
	return textureLod(detail_tex, wp / scale, dlod(scale) + 2.5).r;
}
// czas animacji terenu; time_freeze >= 0 zamraża go (testy porównawcze zrzutów: ten sam obraz w każdym uruchomieniu)
uniform float time_freeze = -1.0;
float tm() { return time_freeze >= 0.0 ? time_freeze : TIME; }
uniform float wind = 1.0;            // siła wiatru: kołysanie kłosów zboża (0 = wyłączone)
const vec2 WIND_DIR = vec2(0.91, 0.41);
float gust(vec2 wp) {
	// podmuchy: szerokie fronty sunące z wiatrem po polach + drobniejsze zmarszczki na ich grzbietach
	vec2 wd = WIND_DIR;
	float gl = log2(max(pix, 1.0));       // z daleka gładsza mipmapa: bez migotania szumu na grubej siatce pikseli
	float front = textureLod(detail_tex, (wp - wd * tm() * 42.0) / 620.0, gl).r;
	float ripple = textureLod(detail_tex, (wp - wd * tm() * 64.0 + vec2(77.0, 13.0)) / 170.0, gl).r;
	return smoothstep(0.40, 0.72, front) * (0.5 + 0.5 * ripple) * wind;
}

float ridges_at(vec2 p) {
	return detail(p, 220.0) * 0.7 + detail(p, 80.0) * 0.3;
}

float bayer4(vec2 cell) {
	// macierz Bayera 4x4 → próg ditheringu 0..1
	ivec2 c = ivec2(mod(cell, 4.0));
	int i = c.x + c.y * 4;
	float m[16] = float[16](0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0, 3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0);
	return (m[i] + 0.5) / 16.0;
}

uvec2 pcg2d(uvec2 v) {
	v = v * 1664525u + 1013904223u;
	v.x += v.y * 1664525u;
	v.y += v.x * 1664525u;
	v = v ^ (v >> uvec2(16u));
	v.x += v.y * 1664525u;
	v.y += v.x * 1664525u;
	v = v ^ (v >> uvec2(16u));
	return v;
}

vec2 hcell(ivec2 c, int salt) {
	uvec2 h = pcg2d(uvec2(c + ivec2(field_seed, salt)));
	return vec2(h) * (1.0 / 4294967296.0);
}

vec2 fwarp(vec2 p) {
	return vec2(sin(p.y * 0.0041 + warp_ph.x) * 40.0 + sin(p.x * 0.0107 + warp_ph.y) * 14.0,
	            sin(p.x * 0.0037 + warp_ph.z) * 40.0 + sin(p.y * 0.0113 + warp_ph.w) * 14.0);
}

// Voronoi działek: zwraca odległość do granicy (w jednostkach świata), id komórki i jej środek.
float fvor(vec2 q, out ivec2 cid, out vec2 seed) {
	vec2 p = q / field_cell;
	vec2 n = floor(p);
	vec2 f = p - n;
	ivec2 ni = ivec2(n) + ivec2(1000);
	vec2 mr = vec2(0.0);
	ivec2 mg = ivec2(0);
	vec2 mo = vec2(0.5);
	float md = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			ivec2 g = ivec2(i, j);
			vec2 o = hcell(ni + g, 0) * 0.9 + 0.05;
			vec2 r = vec2(g) + o - f;
			float d = dot(r, r);
			if (d < md) { md = d; mr = r; mg = g; mo = o; }
		}
	}
	float edge = 8.0;
	for (int j = -2; j <= 2; j++) {
		for (int i = -2; i <= 2; i++) {
			ivec2 g = mg + ivec2(i, j);
			vec2 o = hcell(ni + g, 0) * 0.9 + 0.05;
			vec2 r = vec2(g) + o - f;
			vec2 dd = r - mr;
			if (dot(dd, dd) > 0.00001) {
				edge = min(edge, dot(0.5 * (mr + r), normalize(dd)));
			}
		}
	}
	cid = ni + mg;
	seed = (n + vec2(mg) + mo) * field_cell;
	return edge * field_cell;
}

float lum3(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }

float hgt(vec2 wp) {
	return texture(height_tex, wp * height_scale + height_texel * 0.5).r;
}

// mapa sztabowa: pęczek kresek po spadku w komórce o boku cs (zwraca krycie atramentu)
float hill_hatch(vec2 pw, float cs, float lw) {
	vec2 hc = floor(pw / cs);
	vec2 hj = hcell(ivec2(hc), 22);
	vec2 cc = (hc + 0.4 + 0.2 * hj) * cs;
	vec2 g = vec2(hgt(cc + vec2(110.0, 0.0)) - hgt(cc - vec2(110.0, 0.0)), hgt(cc + vec2(0.0, 110.0)) - hgt(cc - vec2(0.0, 110.0)));
	float m = length(g);
	vec2 d = g / max(m, 0.0001);
	vec2 l = pw - cc;
	float u = dot(l, vec2(-d.y, d.x));
	float v = dot(l, d);
	float sp = cs / 5.0;
	float steep = smoothstep(0.05, 0.16, m);
	float stroke = (1.0 - smoothstep(lw * 0.55, lw * 0.9, abs(fract(u / sp + 0.5) - 0.5) * sp))
		* step(abs(v), cs * (0.12 + 0.28 * steep)) * step(abs(u), cs * 0.40) * step(0.12, steep);
	return stroke * (0.30 + 0.45 * steep);
}

// mapa sztabowa: znak drzewa w komórce o boku fs → (wypełnienie, cieniowany brzeg)
vec2 tree_mark(vec2 pw, float fs, float lw) {
	vec2 fc = floor(pw / fs);
	vec2 fj = hcell(ivec2(fc), 21);
	vec2 tp = (fc + 0.25 + 0.5 * fj) * fs;
	float tr = fs * (0.17 + 0.10 * fj.x);
	float td = length(pw - tp);
	float fill = 1.0 - smoothstep(tr, tr + lw * 0.6, td);
	float rim = (1.0 - smoothstep(lw * 0.5, lw, abs(td - tr))) * step(0.0, (pw.x - tp.x) + (pw.y - tp.y));
	return vec2(fill, rim);
}

void fragment() {
	vec2 wp_raw = UV * map_size;
	vec2 cell = floor(wp_raw / pix);
	vec2 wp = (cell + 0.5) * pix;          // środek "piksela" w świecie
	vec2 uv = wp / map_size;
	float d_big = detail(wp, 1400.0);
	float d_mid = detail(wp, 160.0);
	float d_fine = detail(wp, 24.0);
	float d_grain = detail(wp, 6.0);
	// ile jednostek świata przypada na piksel: drobne detale (kwiaty, trzciny, iskry) gasną z daleka
	float px = max(fwidth(wp_raw.x), pix * 0.5);
	float ppx = max(fwidth(wp_raw.x), 0.25);          // jednostki świata na piksel ekranu (dla rysunku mapy sztabowej)
	float near = 1.0 - smoothstep(0.8, 2.5, px);
	float aa = smoothstep(2.5, 6.0, pix);    // wygaszenie drobnych wzorów z daleka (bez moiré)

	vec4 ft = texture(feat_tex, uv);
	float lake = texture(lake_tex, uv).r + (d_mid - 0.5) * 0.012;
	float sw = texture(swamp_tex, uv).r + (d_mid - 0.5) * 0.04;
	float mh = texture(mount_tex, uv).r + (d_mid - 0.5) * 0.03 + (d_fine - 0.5) * 0.015;
	vec4 farm_px = texture(farm_lin, uv * map_size * farm_scale);

	// --- dzika trawa: wilgotne niziny przy wodzie, suchsze płaty na wzniesieniach, wrzosowiska z dala od wsi
	float g = texture(ground_tex, uv).r;
	float wet = clamp(smoothstep(lake_t - 0.24, lake_t - 0.03, lake) + smoothstep(0.05, 0.6, ft.b) * 0.8
		+ smoothstep(swamp_t - 0.22, swamp_t, sw) * 0.6, 0.0, 1.0);
	float dry = smoothstep(0.42, mount_t - 0.03, mh);
	vec2 wq = wp + vec2(d_mid - 0.5, detail(wp + vec2(700.0, 300.0), 190.0) - 0.5) * 110.0;                 // zawirowanie → nieregularne płaty
	float pn = detail_s(wq + vec2(5000.0, 2100.0), 3200.0);
	float dryp = smoothstep(0.60, 0.66, pn);
	float lushp = smoothstep(0.40, 0.34, pn);
	vec3 col = mix(grass_dark, grass_light, clamp(g * 0.75 + d_big * 0.35 - 0.05, 0.0, 1.0));
	float elev = hgt(wp) + (d_mid - 0.5) * 0.03;
	float high = smoothstep(0.58, 0.80, elev);
	float lowland = 1.0 - smoothstep(0.24, 0.42, elev);
	col = mix(col, grass_dry, max(max(dryp * 0.5, dry * 0.55), high * 0.38));
	col = mix(col, grass_wet, clamp(wet * 0.75 + lushp * 0.4 + lowland * 0.32, 0.0, 1.0));
	float heath = (1.0 - smoothstep(0.02, 0.3, farm_px.r)) * smoothstep(0.54, 0.60, detail_s(wq + vec2(1300.0, 90.0), 2200.0));
	col = mix(col, heath_c * (0.85 + 0.3 * step(0.55, detail(wp + vec2(7.0, 3.0), 5.0))), heath * 0.6);
	col *= 0.90 + 0.20 * d_mid;
	col *= 0.93 + 0.14 * d_fine;
	// kępy trawy: ostre ciemne kępki i jasne źdźbła (z bliska)
	float tuft = step(0.63, detail(wp + vec2(71.0, 13.0), 9.0));
	col *= mix(1.0, 1.0 - 0.12 * tuft, near * 0.9 + 0.1);
	col *= mix(1.0, 0.94 + 0.12 * d_grain, near);
	if (grass_style == 1) {
		// źdźbła: szum rozciągnięty w pionie → krótkie kreski, ciemna podstawa i jasny czubek
		vec2 bq = vec2(wp.x, wp.y * 0.28) + vec2(17.0, 41.0);
		float blade = step(0.60, detail(bq, 5.0));
		float tip = blade * (1.0 - step(0.60, detail(bq + vec2(0.0, -0.9), 5.0)));
		col *= mix(1.0, 0.86, blade * near);
		col = mix(col, col * 1.22 + vec3(0.02, 0.03, 0.0), tip * near * 0.8);
	} else if (grass_style == 2) {
		// kępy: zaokrąglone plamy, jasne od góry-lewej, cień rzucony w prawo-dół
		float k0 = detail(wp + vec2(5.0, 9.0), 16.0);
		float clump = step(0.62, k0);
		float sh = step(0.62, detail(wp + vec2(5.0, 9.0) - vec2(2.5, 3.0), 16.0)) * (1.0 - clump);
		float lit = clump * (1.0 - step(0.62, detail(wp + vec2(5.0, 9.0) + vec2(1.5, 1.5), 16.0)));
		col *= 1.0 - 0.16 * sh * near;
		col *= 1.0 + 0.06 * clump * near;
		col = mix(col, col * 1.25 + vec3(0.03, 0.03, 0.0), lit * near * 0.7);
	} else if (grass_style == 3) {
		// retro dither: dwa tony trawy przeplatane macierzą Bayera
		float th = bayer4(cell);
		col *= mix(1.0, step(th, d_fine * 0.9 + d_grain * 0.2) > 0.5 ? 1.07 : 0.90, near);
	} else if (grass_style == 4) {
		// koszona łąka: szerokie, łagodne pasy w dwóch tonach + rzadsze kępki
		float stripe = sin(dot(wp + fwarp(wp) * 0.3, vec2(0.80, 0.60)) * 0.045);
		col *= 1.0 + 0.055 * sign(stripe) * smoothstep(0.0, 0.15, abs(stripe));
	} else if (grass_style == 5) {
		// gęsta, wysoka łąka: dwie warstwy źdźbeł (ciemna i jasna) + więcej kwiatów
		float b1 = step(0.58, detail(vec2(wp.x, wp.y * 0.35) + vec2(3.0, 8.0), 4.0));
		float b2 = step(0.66, detail(vec2(wp.x * 1.1, wp.y * 0.3) + vec2(91.0, 2.0), 6.0));
		col *= mix(1.0, 0.82, b1 * near);
		col = mix(col, col * 1.18 + vec3(0.03, 0.035, 0.0), b2 * near * 0.85);
	}
	// pustynia: zmarszczki wydm i rzadkie kępki suchych krzewinek
	float dune = sin(dot(wp, vec2(0.6, 0.8)) * 0.07 + d_mid * 16.0 + d_big * 9.0);
	col *= 1.0 + desert * 0.07 * dune * (1.0 - wet);
	float scrub = step(0.80, detail(wp + vec2(11.0, 500.0), 7.0)) * desert * (1.0 - aa * 0.5);
	col = mix(col, mix(vec3(0.40, 0.40, 0.22), vec3(0.30, 0.30, 0.17), d_grain), scrub * 0.75);
	// polne kwiaty w skupiskach
	float fl = detail(wp + vec2(333.0, 777.0), 2.4);
	float fpatch = smoothstep(0.58, 0.66, detail_s(wp + vec2(900.0), 900.0));
	float flower = step(0.78, fl) * fpatch * near * flowers;
	vec3 flower_c = mix(flower_a, flower_b, step(0.5, fract(fl * 37.0)));
	col = mix(col, flower_c, flower * 0.6);

	// maski lasu i wody liczone wcześniej: tam, gdzie las albo woda w całości zakrywa grunt, nie liczymy pól
	float f = texture(forest_tex, uv).r + (d_mid - 0.5) * 0.05 + (d_fine - 0.5) * 0.03;
	float fm = smoothstep(forest_t - 0.004, forest_t + 0.05, f);   // ściółka narasta w głąb lasu: pojedyncze kępy drzew stoją na trawie
	float rv_f = ft.r + (d_mid - 0.5) * 0.05 + (d_fine - 0.5) * 0.03;
	float river = smoothstep(0.44, 0.50, rv_f);
	float lake_w = smoothstep(lake_t - 0.004, lake_t + 0.004, lake);
	float w = max(river, lake_w);
	bool fields_on = paper > 0.001 || (fm < 1.0 && w < 1.0);

	// --- działki rolne. Trzy poziomy podziału, jak w prawdziwym krajobrazie rolniczym:
	//   blok (komórka Voronoi o zawirowanych granicach, obwiedziona żywopłotem) - ma jeden kierunek zagonów,
	//   zgodny z okolicą (promieniście od wsi, w poprzek drogi, po warstwicy na stoku);
	//   zagon - pas przez cały blok, różnej szerokości;
	//   pole - odcinek zagonu o własnej długości, uprawie i odcieniu. Sąsiednie pola dzieli miedza, czasem
	//   polna dróżka albo szpaler krzewów. Część bloków to jedno duże pole albo pastwisko.
	vec2 q = wp;
	float ed = 10000.0;
	float cultiv = 0.0;
	float enclosed = 0.0;
	vec3 fcol = col;
	float hedge_mask = 0.0;
	if (fields_on) {
	q = wp + fwarp(wp);
	ivec2 cid;
	vec2 seed;
	ed = fvor(q, cid, seed) + (d_fine - 0.5) * 3.0;
	vec2 hs = hcell(cid, 1);
	vec2 hs2 = hcell(cid, 2);
	vec4 fmc = texture(farm_tex, seed * farm_scale);
	float farm = fmc.r;
	cultiv = step(hs.y, farm * 1.15 - 0.14);
	enclosed = max(cultiv, step(hs.y, farm * 1.3 + 0.03));
	float in_core = smoothstep(0.4, 0.6, farm_px.b + (detail(wp + vec2(222.0, 0.0), 420.0) - 0.5) * 1.1 + (d_mid - 0.5) * 0.4 + (d_fine - 0.5) * 0.2);       // w obrębie zabudowy bez pól (zagrody rysuje osada)
	enclosed *= 1.0 - in_core;
	cultiv *= 1.0 - in_core;
	if (enclosed > 0.0) {      // poza działkami (enclosed = 0) kolor pola i tak nie wchodzi do obrazu
	float ang = fmc.g * 6.2831853 + (hs.x - 0.5) * 0.5;
	vec2 fdir = vec2(cos(ang), sin(ang));                     // długa oś zagonów
	vec2 fnrm = vec2(-fdir.y, fdir.x);
	bool whole = hs2.y < field_whole;                                // cały blok jednym polem
	float pad = cultiv > 0.5 ? 1.0 : 2.0;                     // pastwiska dzielą się na większe kwatery
	float strip_w = mix(78.0, 168.0, hs2.x) * pad * field_scale;
	float s = dot(q - seed, fnrm);
	float k = whole ? 0.0 : floor(s / strip_w);
	float fs = whole ? 10000.0 : s - k * strip_w;             // odległość od dolnej krawędzi zagonu
	ivec2 kid = cid + ivec2(int(k) * 17, int(k) * 31);
	vec2 hk = hcell(kid, 3);
	float plen = mix(180.0, 470.0, hk.x) * pad * field_scale;
	float tl = dot(q - seed, fdir) + hk.y * plen;
	float m = whole ? 0.0 : floor(tl / plen);
	float flen = whole ? 10000.0 : tl - m * plen;
	ivec2 pid = kid + ivec2(int(m) * 101, int(m) * 57);
	vec2 hp = hcell(pid, 4);
	vec2 hp2 = hcell(pid, 5);
	float pd = min(min(fs, strip_w - fs), min(flen, plen - flen));   // odległość od granicy pola
	// uprawy: 0 zboże dojrzewające, 1 orka, 2 warzywa, 3 łąka kośna, 4 pastwisko, 5 ściernisko, 6 ugór, 7 zielone zboże
	int crop = 4;
	if (cultiv > 0.5) {
		crop = hp.x < crop_cum.x ? 0 : (hp.x < crop_cum.y ? 1 : (hp.x < crop_cum.z ? 2 : (hp.x < crop_cum.w ? 3 : 4)));
		if (crop == 0 && hp2.x < 0.30) { crop = 5; }
		else if (crop == 1 && hp2.x < 0.36) { crop = 6; }
		else if (crop == 2 && hp2.x < 0.55) { crop = 7; }
	} else {
		crop = hp.x < 0.24 ? 3 : 4;
	}
	// większość pól orze się wzdłuż zagonu, niektóre w poprzek
	bool across = hp2.y < 0.22;
	vec2 rdir = across ? fnrm : fdir;
	vec2 rnrm = across ? fdir : fnrm;
	float t_across = dot(q, rnrm);
	float t_along = dot(q, rdir);
	float tone = 0.88 + 0.22 * hp.y;                          // każde pole ma własny odcień
	vec3 ptint = mix(vec3(1.05, 1.0, 0.92), vec3(0.95, 1.0, 1.04), hp2.y);
	if (crop == 0) {          // zboże: złote rzędy
		float gst = gust(wp);
		// łan faluje: rzędy kłosów wyginają się w podmuchu, a położone zboże łapie światło
		// kołysanie rzędów tylko z bliska: na grubszej siatce pikseli ułamkowe przesunięcie przeskakiwało całym wzorem pola
		float sway = sin(t_along * 0.11 + tm() * 2.6 + gst * 5.0) * gst * 1.6 * (1.0 - smoothstep(1.0, 2.0, pix));
		float rows = mix(step(0.5, fract((t_across + sway) / 5.0)), 0.5, aa);
		rows = mix(0.5, rows, row_k);
		fcol = crop_wheat * tone * (0.88 + 0.16 * rows) * (0.94 + 0.12 * d_fine);
		fcol = mix(fcol, crop_wheat * 1.12, step(0.86, d_grain) * near * 0.5);
		fcol = mix(fcol, crop_wheat * vec3(1.26, 1.24, 1.12), gst * 0.42) * (1.0 - 0.07 * wind * (1.0 - gst));
		if (near > 0.01) {
			// z bliska: pojedyncze kłosy. Źdźbło stoi w miejscu (podstawa), a kłos na jego końcu pochyla się
			// z wiatrem - mocniej w podmuchu - i kołysze we własnym rytmie; sąsiednie kłosy zachodzą na siebie.
			vec2 qr = q + (wp_raw - wp);          // kłosy w pełnej rozdzielczości, nie w siatce pikseli terenu
			vec2 gcell = vec2(dot(qr, rnrm) / 2.5, dot(qr, rdir) / 2.2);
			vec2 gi = floor(gcell);
			vec2 wperp = vec2(-WIND_DIR.y, WIND_DIR.x);
			float stalk = 0.0;
			float ear = 0.0;
			float ear_tone = 0.0;
			for (int oy = -1; oy <= 1; oy++) {
				for (int ox = -1; ox <= 1; ox++) {
					vec2 ci = gi + vec2(float(ox), float(oy));
					vec2 hh = hcell(ivec2(ci), 7);
					vec2 bg = ci + 0.5 + (hh - 0.5) * 0.7;
					vec2 base = rnrm * bg.x * 2.5 + rdir * bg.y * 2.2;
					float ph = hh.x * 6.2831853;
					float sw = sin(tm() * (2.3 + hh.y * 1.2) + ph - dot(base, WIND_DIR) * 0.25);
					vec2 lean = WIND_DIR * (0.45 + (1.7 * gst + 0.38 * sw * (0.35 + gst)) * wind)
						+ wperp * 0.28 * sin(tm() * 1.6 + ph * 1.7) * wind;
					vec2 head = base + lean;
					vec2 pa = qr - base;
					float hseg = clamp(dot(pa, lean) / max(dot(lean, lean), 0.0001), 0.0, 1.0);
					stalk = max(stalk, step(length(pa - lean * hseg), 0.2));
					vec2 ld = normalize(lean);
					vec2 pe = qr - head;
					float ea = dot(pe, ld) / 0.95;
					float eb = (pe.x * ld.y - pe.y * ld.x) / 0.44;
					float inside = step(ea * ea + eb * eb, 1.0);
					if (inside > ear) {
						ear = inside;
						ear_tone = 0.5 + 0.5 * ea + (hh.y - 0.5) * 0.3;     // jaśniejszy czubek, każdy kłos trochę inny
					}
				}
			}
			vec3 straw = crop_wheat * tone;
			vec3 ecol = straw * 0.60;                                    // cień między źdźbłami
			ecol = mix(ecol, straw * 0.86, stalk);
			ecol = mix(ecol, straw * mix(1.02, 1.32, clamp(ear_tone, 0.0, 1.0)), ear);
			ecol = mix(ecol, straw * vec3(1.30, 1.28, 1.16), ear * gst * 0.35);   // położone w podmuchu łapią światło
			fcol = mix(fcol, ecol, near);
		}
	} else if (crop == 1) {   // orka: ciemne i jasne bruzdy
		float rows = mix(step(0.5, fract(t_across / 6.0)), 0.5, aa);
		rows = mix(0.5, rows, row_k);
		fcol = crop_plough * tone * (0.78 + 0.30 * rows) * (0.92 + 0.16 * d_fine);
		float puddle = smoothstep(0.70, 0.74, detail(wp + vec2(400.0, 60.0), 40.0)) * mud;
		fcol = mix(fcol, water_a * 0.8, puddle * 0.7);
	} else if (crop == 2) {   // warzywa: zielone rzędy kępek na ciemnej ziemi
		vec2 rc = vec2(fract(t_across / 9.0), fract(t_along / 7.0 + hp.y * 3.0));
		float plant = step(length((rc - 0.5) * vec2(1.0, 1.2)), 0.36);
		plant = mix(0.6, mix(plant, 0.6, aa), row_k);
		vec3 soil = crop_plough * 0.95;
		fcol = mix(soil, crop_veg * (0.9 + 0.25 * d_fine) * tone, plant);
	} else if (crop == 3) {   // łąka kośna / siano: szerokie pasy pokosów
		float swath = mix(step(0.5, fract(t_across / 22.0 + hp.y)), 0.5, aa);
		swath = mix(0.5, swath, row_k);
		fcol = crop_hay * tone * (0.96 + 0.06 * swath) * (0.92 + 0.16 * d_fine);
		fcol = mix(fcol, crop_hay * 0.8, step(0.82, detail(wp + vec2(3.0, 9.0), 4.0)) * near * 0.4);
	} else if (crop == 5) {   // ściernisko po żniwach: blade złoto, ledwie widoczne rzędy, snopki ustawione w mendle
		float rows = mix(step(0.6, fract(t_across / 4.0)), 0.4, aa);
		rows = mix(0.5, rows, row_k);
		vec3 stub = mix(crop_wheat, crop_hay, 0.35) * vec3(1.08, 1.03, 0.86);
		fcol = stub * tone * (0.93 + 0.08 * rows) * (0.93 + 0.14 * d_fine);
		fcol = mix(fcol, crop_plough * 1.15, smoothstep(0.62, 0.72, detail(wp + vec2(210.0, 35.0), 70.0)) * 0.22);   // prześwitująca ziemia
		vec2 sc = vec2(t_across / 30.0, t_along / 24.0 + floor(t_across / 30.0) * 0.5);
		vec2 sh2 = hcell(ivec2(floor(sc)) + pid, 9);
		vec2 sp = (fract(sc) - 0.5) * vec2(30.0, 24.0);
		float stook = step(length(sp), 2.6) * step(sh2.x, 0.7) * near;
		float stook_sh = step(length(sp - vec2(1.6, 1.8)), 2.8) * step(sh2.x, 0.7) * near;
		fcol = mix(fcol, fcol * 0.66, stook_sh * (1.0 - stook) * 0.7);
		fcol = mix(fcol, crop_wheat * vec3(1.10, 1.02, 0.80) * (0.85 + 0.3 * step(sp.x + sp.y, 0.0)), stook);
	} else if (crop == 6) {   // ugór: odłogowana ziemia zarastająca chwastami i trawą, bez rzędów
		float weeds = smoothstep(0.42, 0.60, detail(wp + vec2(64.0, 310.0), 52.0) * 0.7 + d_mid * 0.3);
		vec3 bare = mix(crop_plough * 1.12, grass_dry, 0.35);
		fcol = mix(bare, mix(crop_pasture, grass_dry, 0.45), weeds) * tone * (0.90 + 0.18 * d_fine);
		fcol *= 1.0 - 0.10 * step(0.70, detail(wp + vec2(19.0, 3.0), 7.0)) * near;
	} else if (crop == 7) {   // zielone zboże: gęsty, równy łan, jeszcze niedojrzały - lekko faluje
		float gst = gust(wp);
		float sway = sin(t_along * 0.11 + tm() * 2.6 + gst * 5.0) * gst * 1.2 * (1.0 - smoothstep(1.0, 2.0, pix));
		float rows = mix(step(0.5, fract((t_across + sway) / 5.0)), 0.5, aa);
		rows = mix(0.5, rows, row_k);
		vec3 green = mix(crop_veg, crop_wheat, 0.30) * vec3(0.98, 1.04, 0.88);
		fcol = green * tone * (0.90 + 0.13 * rows) * (0.94 + 0.12 * d_fine);
		fcol = mix(fcol, green * vec3(1.20, 1.20, 1.05), gst * 0.30);
	} else {                  // pastwisko: zielone, z ciemniejszymi kępami
		fcol = crop_pasture * tone * (0.88 + 0.22 * d_mid) * (0.92 + 0.14 * d_fine);
		fcol *= 1.0 - 0.12 * step(0.66, detail(wp + vec2(9.0, 51.0), 8.0));
		fcol = mix(fcol, flower_c, flower * 0.5);
	}
	fcol *= ptint;
	// pole nie jest plamą jednej farby: lepsza i gorsza ziemia, podmokłe zaniżenia, przerzedzony łan
	float patchy = detail_s(wp + vec2(610.0, 140.0), 420.0);
	fcol *= 0.93 + 0.14 * patchy;
	fcol = mix(fcol, fcol * vec3(0.90, 0.95, 0.86), smoothstep(0.60, 0.72, detail_s(wp + vec2(45.0, 870.0), 260.0)) * 0.5);
	// granice pól: miedza z trawy (z daleka zostaje cienką kreską - podział pól czyta się z każdej wysokości),
	// przy niektórych zagonach polna dróżka z koleinami, przy innych pas krzewów
	float bw = max(2.4, pix * 0.75);
	float baulk = (1.0 - smoothstep(bw * 0.7, bw, pd)) * mix(0.6, 1.0, cultiv);
	fcol = mix(fcol, mix(grass_light, crop_pasture, 0.5) * 0.86, baulk * 0.85);
	float lane = (1.0 - smoothstep(max(4.5, pix * 0.9), max(6.0, pix * 1.2), fs)) * step(hk.y, 0.20) * cultiv * (whole ? 0.0 : 1.0);
	vec3 lane_c = road_a * (0.92 + 0.16 * d_fine) * (1.0 - 0.14 * step(abs(fs - 3.0), 0.9) * near);
	fcol = mix(fcol, lane_c, lane * (0.55 + 0.3 * d_mid));
	float shrub = (1.0 - smoothstep(3.0 + 5.0 * d_fine, 4.5 + 5.0 * d_fine, fs)) * step(0.72, hk.y) * cultiv * (whole ? 0.0 : 1.0);
	shrub *= step(0.38, detail(wp + vec2(130.0, 71.0), 90.0));            // z przerwami
	fcol = mix(fcol, hedge_c * (0.80 + 0.45 * d_fine), shrub);
	// skraj pola przy granicy bloku: pas niekoszonej trawy
	fcol = mix(fcol, mix(col, grass_light, 0.3), (1.0 - smoothstep(5.0, 9.0, ed)) * 0.7);
	// prześwituje ton ziemi i wilgotność okolicy, a duże płaty (zacienione niecki, wypalone słońcem garby)
	// przechodzą przez miedze
	fcol = mix(fcol, col, 0.20);
	fcol *= 0.90 + 0.20 * d_big;
	col = mix(col, fcol, enclosed);
	}

	// --- żywopłoty z pojedynczych krzewów (ciemny obrys, światło z lewej-góry); w lukach płot z żerdzi
	if (enclosed > 0.0) {
	float bn = detail(wp + vec2(41.0, 7.0), 11.0);
	float bn_l = detail(wp + vec2(38.0, 4.0), 11.0);
	float gap = step(detail(wp + vec2(300.0, 120.0), 170.0), 0.36);
	float hr = max(3.5 + 8.0 * bn, pix * 0.7) * (1.0 - gap);
	float outline_w = max(pix, 1.2) * (1.0 - aa);
	float hedge_in = step(ed, hr) * enclosed;
	float hedge_ol = step(ed, hr + outline_w) * enclosed * (1.0 - gap);
	float lit = clamp((bn - bn_l) * 9.0 + 0.5, 0.0, 1.0);
	float round_t = clamp((hr - ed) / max(hr, 0.1), 0.0, 1.0);
	vec3 hcol = hedge_c * (0.70 + 0.55 * lit) * (0.85 + 0.3 * round_t);
	hcol = mix(hcol, hedge_c * 1.5 + vec3(0.04, 0.04, 0.0), step(0.8, d_grain) * near * 0.4 * lit);
	col = mix(col, hedge_c * 0.55, hedge_ol * (1.0 - hedge_in) * 0.6);
	col = mix(col, hcol, hedge_in * (1.0 - step(hr, 0.01)));
	// płot w lukach żywopłotu: cienka żerdź i słupki
	float fence = gap * enclosed * (1.0 - step(1.1, ed)) * near;
	float post = gap * enclosed * (1.0 - step(2.0, ed)) * step(0.85, fract((q.x - q.y) / 15.0)) * near;
	col = mix(col, vec3(0.36, 0.27, 0.17), max(fence * 0.8, post));
	hedge_mask = max(hedge_ol, fence);
	}
	}

	// --- poszycie lasu: mech i ściółka; trawa przy skraju lasu w cieniu koron
	float edge_shade = smoothstep(forest_t - 0.07, forest_t - 0.005, f) * (1.0 - fm);
	col *= 1.0 - 0.22 * edge_shade;
	vec3 floor_c = mix(floor_a, floor_b, smoothstep(0.45, 0.7, d_fine));
	floor_c *= 0.75 + 0.45 * d_mid;
	col = mix(col, floor_c, fm);

	// --- bagna: oliwkowa ziemia, zielonkawe zastoiska (nie niebieskie), kępy trzcin z jasnymi kitami
	float swm = smoothstep(swamp_t - 0.015, swamp_t + 0.015, sw);
	if (swm > 0.0) {
	vec3 swamp_c = mix(grass_wet * vec3(1.1, 0.9, 1.0), grass_wet * vec3(1.4, 1.1, 1.2), d_fine);
	float puddle = smoothstep(0.60, 0.65, d_mid * 0.6 + d_fine * 0.5);
	vec3 pud_c = mix(water_b * vec3(1.0, 0.75, 0.55), water_a * vec3(0.8, 0.7, 0.6), detail(wp + vec2(tm() * 2.0), 40.0));
	swamp_c = mix(swamp_c, pud_c, puddle * 0.9);
	float reedn = detail(wp + vec2(57.0, 3.0), 7.0);
	swamp_c = mix(swamp_c, grass_wet * 0.8, smoothstep(0.58, 0.68, reedn) * (1.0 - puddle) * 0.75);
	swamp_c = mix(swamp_c, vec3(0.62, 0.58, 0.34), step(0.80, d_grain) * (1.0 - puddle) * 0.45 * near);
	col = mix(col, swamp_c, swm);
	}

	// --- drogi: piaszczysty trakt - jasna nawierzchnia (najjaśniejsza w środku), poszarpany brzeg z kępami trawy,
	// ciemniejsza obwódka i cień w trawie tuż przy drodze, wydeptane pobocze, dwie koleiny, kamyki, trawa na środku
	float rd_n = detail(wp + vec2(31.0, 7.0), 9.0);
	// oś drogi wije się: profil drogi czytany z przesuniętego miejsca (szerokie zakola + drobniejsze wygięcia),
	// więc trakt nie jest równym pasem, tylko meandruje i raz się rozlewa, raz zwęża
	vec2 rd_w = (vec2(detail_s(wp + vec2(57.0, 900.0), 520.0), detail_s(wp + vec2(700.0, 11.0), 520.0)) - 0.5) * 48.0
		+ (vec2(detail_s(wp + vec2(5.0, 500.0), 180.0), detail_s(wp + vec2(300.0, 9.0), 180.0)) - 0.5) * 14.0;
	float rg = texture(feat_tex, (wp + rd_w) / map_size).g;
	float rd_big = detail_s(wp + vec2(410.0, 77.0), 300.0);
	float rd_mid = detail(wp + vec2(66.0, 240.0), 120.0);
	// bardzo nierówny brzeg: zmienna szerokość, jednostronne wybrzuszenia i wcięcia trawy, poszarpana krawędź
	float roadv = rg + (d_fine - 0.5) * 0.14 + (rd_n - 0.5) * 0.16 + (rd_big - 0.5) * 0.42 + (rd_mid - 0.5) * 0.3;
	roadv -= road_t - 0.36;
	float road = smoothstep(0.36, 0.41, roadv);
	// kępy trawy porastające środek drogi - leżą NA piasku: własna faktura źdźbeł, jasny brzeg od światła,
	// ciemny od cienia i cień rzucony na piasek (nie "dziury" z trawą tła)
	float isl_on = smoothstep(0.3, 0.6, rg);
	float rd_isl = detail(wp + vec2(140.0, 33.0), 170.0) * 0.85 + rd_n * 0.15;
	float grass_in = step(0.605, rd_isl) * isl_on * road;
	float isl_ul = step(0.605, detail(wp + vec2(137.0, 30.0), 170.0) * 0.85 + detail(wp + vec2(28.0, 4.0), 9.0) * 0.15) * isl_on;   // kępa w górę-lewo
	float isl_dr = step(0.605, detail(wp + vec2(143.0, 36.0), 170.0) * 0.85 + detail(wp + vec2(34.0, 10.0), 9.0) * 0.15) * isl_on;  // kępa w dół-prawo
	float isl_sh = step(0.605, detail(wp + vec2(135.0, 28.0), 170.0) * 0.85 + detail(wp + vec2(26.0, 2.0), 9.0) * 0.15) * isl_on;   // cień kępy
	// piasek wylewający się poza drogę: łachy i placki w trawie przy poboczu
	float rd_sp = detail(wp + vec2(9.0, 211.0), 150.0) * 0.85 + rd_n * 0.15;
	float spill = step(0.58, rd_sp) * smoothstep(0.06, 0.24, rg) * (1.0 - road);
	float verge = smoothstep(0.14, 0.34, roadv) * (1.0 - road);
	col = mix(col, col * vec3(1.06, 1.03, 0.84) + vec3(0.03, 0.03, 0.0), verge * 0.55);      // wydeptana, wyschnięta trawa
	col = mix(col, col * 0.74, smoothstep(0.27, 0.34, roadv) * (1.0 - road) * (1.0 - spill) * 0.65);   // cień kępy przy krawędzi
	vec3 road_c = mix(road_a * 1.2, road_b * vec3(1.42, 1.38, 1.22), smoothstep(0.42, 0.95, roadv) * (0.7 + 0.3 * d_fine));
	road_c = min(road_c, vec3(0.95));
	road_c *= 0.94 + 0.1 * d_grain;
	float rd_edge = road * (1.0 - smoothstep(0.41, 0.50, roadv));
	rd_edge = max(rd_edge, spill * (1.0 - step(0.6, rd_sp)));   // obwódka łach piasku
	road_c = mix(road_c, road_a * 0.78, rd_edge * 0.65);                                       // ciemniejszy skraj nawierzchni
	road_c *= 1.0 - 0.28 * isl_sh * (1.0 - grass_in);                                          // cień kępy na piasku
	float rut = smoothstep(0.68, 0.71, roadv) * (1.0 - smoothstep(0.75, 0.78, roadv));
	road_c *= 1.0 - 0.18 * rut;                                                                // koleiny
	road_c = mix(road_c, road_a * 0.75, step(0.93, d_grain) * 0.35);                           // kamyki
	road_c = mix(road_c, road_a * 0.85, smoothstep(0.62, 0.7, detail(wp + vec2(17.0, 90.0), 30.0)) * 0.25);
	float rpud = smoothstep(0.70, 0.74, detail(wp + vec2(800.0, 3.0), 26.0)) * mud * step(0.6, roadv);
	road_c = mix(road_c, mix(water_a, vec3(0.62, 0.66, 0.66), 0.4), rpud * 0.75);
	// kępa trawy na drodze: źdźbła (ciemne/jasne piksele), jasny brzeg od góry-lewej, ciemny od dołu-prawej
	vec3 isl_c = mix(grass_wet * 1.1, grass_wet * 1.42 + vec3(0.03, 0.03, 0.0), step(0.5, detail(wp + vec2(3.0, 77.0), 6.0)));
	isl_c = mix(isl_c, grass_wet * 1.7 + vec3(0.06, 0.06, 0.0), grass_in * (1.0 - isl_ul) * 0.75);
	isl_c = mix(isl_c, grass_wet * 0.85, grass_in * (1.0 - isl_dr) * 0.7);
	road_c = mix(road_c, isl_c, grass_in);
	road = max(road, spill);
	col = mix(col, road_c, road * 0.95);

	// --- śnieg: przykrywa łąki i pola (wzór bruzd prześwituje), żywopłoty i drogi zostają ciemniejsze
	if (snow > 0.0) {
		float l0 = lum3(col);
		// cień zasp: łagodne fałdy z szumu + wzór bruzd pól (bez drobnego "pieprzu" z kępek trawy)
		float drift = clamp(0.62 + (d_mid - 0.5) * 0.7 + (d_big - 0.5) * 0.4, 0.0, 1.0);
		float furrow = enclosed * clamp((lum3(fcol) - lum3(crop_pasture)) * 1.2, -0.25, 0.25);
		vec3 snow_c = mix(vec3(0.70, 0.76, 0.87), vec3(0.95, 0.96, 0.99), clamp(drift + furrow, 0.0, 1.0));
		float bare = smoothstep(0.66, 0.70, detail_s(wq + vec2(77.0, 4410.0), 2600.0));
		float cover = snow * (1.0 - bare * 0.45) * (1.0 - hedge_mask * mix(0.5, 0.15, aa)) * (1.0 - road * 0.45) * (1.0 - fm);
		col = mix(col, snow_c, cover);
	}


	// --- wąwozy (styl pikselowy): ostre progi zamiast rozmytej plamy; oświetlony dolny-prawy stok
	// (zwrócony ku światłu z lewej-góry), zacieniony górny-lewy stok z odsłoniętą skałą/ziemią,
	// ciemniejsze dno z kamykami, krawędź z kamieniami i krzakami. Szerokość meandruje (szum).
	float rv = texture(ravine_tex, uv).r;
	if (rv > 0.03) {
		// Wąwóz jak w terenie, nie jak równy rów: szerokość się zmienia, krawędź jest poszarpana rynnami spływu,
		// stoki u góry porasta darń, niżej osuwa się goła ziemia i wychodzi skała; jeden stok w słońcu, drugi w cieniu;
		// dnem idzie żwirowe łożysko z wąską strugą i pasem wilgotnej zieleni.
		// nachylenie liczone z szerszego otoczenia (dwie pary próbek): bez pasów od nierówności maski wąwozu
		float rv_l = (texture(ravine_tex, uv + vec2(-14.0, -14.0) / map_size).r + texture(ravine_tex, uv + vec2(-30.0, -30.0) / map_size).r) * 0.5;
		float rv_r = (texture(ravine_tex, uv + vec2(14.0, 14.0) / map_size).r + texture(ravine_tex, uv + vec2(30.0, 30.0) / map_size).r) * 0.5;
		float wvar = 0.78 + 0.5 * detail_s(wp + vec2(31.0, 7.0), 620.0);
		float rvn = rv * wvar + (detail(wp + vec2(11.0, 3.0), 55.0) - 0.5) * 0.13 + (d_mid - 0.5) * 0.06 + (d_fine - 0.5) * 0.04;
		float rsl = (rv_r - rv_l) * 3.0;
		float light = clamp(0.5 - rsl * 1.3, 0.0, 1.0);                 // 1 = stok zwrócony do światła
		float inside = smoothstep(0.07, 0.11, rvn);
		float slope_t = smoothstep(0.10, 0.84, rvn);                    // 0 przy krawędzi, 1 przy dnie
		float floor_m = smoothstep(0.84, 0.90, rvn);
		vec3 earth = mix(road_a * 0.85, sand_c * 0.8, desert);
		vec3 rockc = mix(vec3(0.47, 0.45, 0.41), vec3(0.62, 0.52, 0.38), desert);
		// stok
		vec3 turf = col * vec3(0.84, 0.92, 0.78);
		float gully = smoothstep(0.50, 0.72, detail(wp + vec2(70.0, 9.0), 14.0));
		float bare = smoothstep(0.30, 0.80, slope_t + (gully - 0.5) * 0.6 + (d_grain - 0.5) * 0.2);
		float rocky = step(0.60, detail(wp + vec2(5.0, 80.0), 7.0));
		vec3 bank_c = mix(turf, mix(earth, rockc, rocky * 0.7), bare);
		bank_c *= mix(0.62, 1.16, light) * (1.0 - 0.16 * slope_t);
		bank_c *= 1.0 - 0.10 * step(0.5, fract(rvn * 11.0)) * bare;      // warstwy osuwającej się ziemi
		// dno
		vec3 floor_c2 = mix(earth * 0.62, sand_c * 0.70, step(0.55, d_grain)) * (0.9 + 0.2 * d_fine);
		floor_c2 = mix(floor_c2, rockc * 0.85, step(0.84, detail(wp + vec2(3.0, 41.0), 6.0)) * near);
		// dno w większości zarośnięte: płaty trawy i zielska między żwirem
		floor_c2 = mix(floor_c2, turf * 0.78, smoothstep(0.42, 0.52, detail(wp + vec2(44.0, 12.0), 34.0)) * 0.75 * (1.0 - desert));
		float damp = smoothstep(0.93, 0.97, rvn);
		floor_c2 = mix(floor_c2, vec3(0.24, 0.36, 0.17) * (0.85 + 0.3 * d_grain),
			damp * step(0.45, detail(wp + vec2(17.0, 5.0), 9.0)) * (1.0 - desert) * (1.0 - snow));
		// struga: cienka, kręta nitka wody i pojedyncze kałuże, nie pas na całą szerokość dna
		float meander = abs(detail_s(wp + vec2(9.0, 3.0), 240.0) - 0.5);
		float brook = smoothstep(0.95, 0.98, rvn) * (1.0 - smoothstep(0.010, 0.020, meander)) * (1.0 - desert);
		vec3 brook_c = mix(vec3(0.20, 0.34, 0.38), vec3(0.55, 0.68, 0.72), step(0.80, detail(wp + vec2(tm() * 6.0, 0.0), 12.0)));
		floor_c2 = mix(floor_c2, brook_c, brook);
		// krawędź: przydeptana darń, kamienie, krzaki
		float rim_m = smoothstep(0.03, 0.06, rvn) * (1.0 - inside);
		vec3 rim_c = col * 0.90;
		rim_c = mix(rim_c, rockc * (0.8 + 0.4 * step(0.5, d_grain)), step(0.78, detail(wp + vec2(60.0, 2.0), 5.0)));
		rim_c = mix(rim_c, hedge_c * 1.1, step(0.70, detail(wp + vec2(9.0, 33.0), 10.0)) * (1.0 - desert * 0.6));
		if (snow > 0.0) {
			vec3 sn = vec3(0.90, 0.93, 0.98);
			bank_c = mix(bank_c, sn * mix(0.70, 1.03, light), snow * 0.85 * (1.0 - bare * 0.35));
			floor_c2 = mix(floor_c2, sn * 0.80 * (0.95 + 0.08 * d_fine), snow * 0.9 * (1.0 - brook * 0.6));
			rim_c = mix(rim_c, sn * 0.95, snow * 0.6);
		}
		vec3 rcol = mix(col, rim_c, rim_m);
		rcol = mix(rcol, bank_c, inside);
		rcol = mix(rcol, floor_c2, floor_m);
		// załom po zacienionej stronie: głęboki cień tuż pod krawędzią
		float edge_l = inside * (1.0 - smoothstep(0.11, 0.17, rvn)) * (1.0 - light);
		rcol = mix(rcol, earth * 0.32, edge_l * 0.75);
		col = rcol;
	}

	// --- góry: cieniowanie rzeźby z mapy wysokości, skały, śnieg na szczytach (tylko w pobliżu masywów:
	// poniżej podnóża foot = 0 i rock = 0, więc kolor się nie zmienia)
	float foot = smoothstep(mount_t - 0.12, mount_t, mh);
	float rock = 0.0;
	if (foot > 0.0) {
	float hx = texture(mount_tex, uv + vec2(data_texel.x, 0.0)).r - texture(mount_tex, uv - vec2(data_texel.x, 0.0)).r;
	float hy = texture(mount_tex, uv + vec2(0.0, data_texel.y)).r - texture(mount_tex, uv - vec2(0.0, data_texel.y)).r;
	// rzeźba: duże zbocza z mapy wysokości + drobne żebra skalne z szumu (pochodne w przestrzeni świata)
	float ridges = ridges_at(wp);
	float gstep = max(pix, 2.0);
	vec2 wgrad = vec2(ridges_at(wp + vec2(gstep, 0.0)) - ridges, ridges_at(wp + vec2(0.0, gstep)) - ridges) / gstep;
	float fine_relief = clamp(-dot(wgrad, sun_dir) * 22.0 * light_k, -0.35, 0.35);
	float relief = clamp(0.55 - dot(vec2(hx, hy), sun_dir) * 22.0 * light_k, 0.05, 1.3);
	relief = clamp(relief + fine_relief * smoothstep(mount_t - 0.03, mount_t + 0.05, mh), 0.0, 1.4);
	float m_alt = clamp((mh - mount_t) / 0.22, 0.0, 1.0);                 // 0 podnóże .. 1 szczyty
	// duże formy: stok całego masywu (szeroka próbka); drobne żleby i żebra są już w `relief`
	vec2 m_dt4 = data_texel * 4.0;
	float m_bx = texture(mount_tex, uv + vec2(m_dt4.x, 0.0)).r - texture(mount_tex, uv - vec2(m_dt4.x, 0.0)).r;
	float m_by = texture(mount_tex, uv + vec2(0.0, m_dt4.y)).r - texture(mount_tex, uv - vec2(0.0, m_dt4.y)).r;
	float m_big = clamp(0.5 - dot(vec2(m_bx, m_by), sun_dir) * 7.0 * light_k, 0.0, 1.0);
	float mlit = clamp(relief / 1.1, 0.0, 1.2) * 0.62 + m_big * 0.5;      // 0 głęboki cień .. ~1.1 pełne słońce
	float m_steep = clamp(length(vec2(hx, hy)) * 40.0, 0.0, 1.0);
	// granica skał postrzępiona szumem (bez twardej obwódki): piarg wchodzi językami w trawę
	rock = smoothstep(mount_t - 0.012, mount_t + 0.02, mh + (d_fine - 0.5) * 0.03);
	vec3 hill_c = col * (0.72 + 0.5 * relief);
	col = mix(col, hill_c, foot);
	// cień masywu kładzie się na ziemi po stronie odwróconej od światła
	col *= 1.0 - 0.30 * foot * (1.0 - rock) * (1.0 - m_big);
	// warstwy skalne: poziomice wysokości zaburzone szumem - widoczne na stromych ścianach
	float m_strata = 0.5 + 0.5 * sin(mh * 520.0 + d_grain * 5.0 + ridges * 9.0);
	vec3 m_rock_lo = mix(vec3(0.40, 0.36, 0.29), vec3(0.50, 0.46, 0.38), 0.35 + 0.3 * d_fine);      // brunatna skała i piarg u podnóża
	vec3 m_rock_hi = mix(vec3(0.46, 0.46, 0.47), vec3(0.62, 0.61, 0.60), 0.35 + 0.3 * d_fine);      // szary granit wyżej
	vec3 rock_c = mix(m_rock_lo, m_rock_hi, smoothstep(0.15, 0.6, m_alt));
	rock_c *= 0.90 + 0.24 * m_strata * m_steep + 0.06 * d_grain;
	rock_c = mix(rock_c, rock_c * vec3(1.25, 1.1, 0.85), desert * 0.6);     // piaskowiec na pustyni
	// trawa i kosodrzewina wchodzą na łagodne dolne stoki
	float m_scrub = (1.0 - smoothstep(0.05, 0.40, m_alt)) * (1.0 - m_steep) * smoothstep(0.40, 0.60, detail(wp + vec2(31.0, 77.0), 26.0))
		* (1.0 - desert) * (1.0 - snow);
	rock_c = mix(rock_c, mix(vec3(0.24, 0.31, 0.16), vec3(0.34, 0.38, 0.20), d_fine), m_scrub * 0.85);
	// światło: ciepłe na stokach do słońca, chłodny niebieskawy cień po drugiej stronie
	rock_c = mix(rock_c * vec3(0.50, 0.54, 0.63), rock_c * vec3(1.32, 1.26, 1.12), smoothstep(0.22, 0.95, mlit));
	// śnieg tylko wysoko i na łagodniejszych miejscach, z postrzępioną granicą; zimą schodzi prawie do podnóża
	float m_snow_line = mix(0.60, 0.10, snow);
	float m_snowcap = smoothstep(m_snow_line, m_snow_line + 0.10, m_alt + (d_fine - 0.5) * 0.22 - m_steep * 0.18 + (mlit - 0.5) * 0.10);
	vec3 m_snow_c = mix(vec3(0.60, 0.67, 0.82), vec3(0.97, 0.97, 0.99), smoothstep(0.2, 0.9, mlit));
	rock_c = mix(rock_c, m_snow_c, m_snowcap);
	col = mix(col, rock_c, rock);
	}

	// --- rzeźba terenu: stoki zwrócone ku światłu (z lewej-góry) jaśniejsze i cieplejsze, odwrócone - w chłodnym cieniu;
	// dna dolin lekko przyciemnione. Dwie skale różnic: duże formy i pagórki. Skały mają własne cieniowanie.
	vec2 he1 = vec2(72.0, 0.0);
	vec2 he2 = vec2(200.0, 0.0);
	float sl1 = dot(vec2(hgt(wp + he1.xy) - hgt(wp - he1.xy), hgt(wp + he1.yx) - hgt(wp - he1.yx)), sun_dir);
	float sl2 = dot(vec2(hgt(wp + he2.xy) - hgt(wp - he2.xy), hgt(wp + he2.yx) - hgt(wp - he2.yx)), sun_dir);
	float hsh = clamp((sl1 * 2.6 + sl2 * 1.0) * relief_k * light_k, -0.11 - 0.07 * relief_k, 0.09 + 0.06 * relief_k) * (1.0 - rock);
	col *= 1.0 + hsh;
	col = mix(col, col * vec3(1.05, 1.01, 0.90), clamp(hsh * 3.0, 0.0, 1.0) * 0.5);
	col = mix(col, col * vec3(0.90, 0.96, 1.06), clamp(-hsh * 3.0, 0.0, 1.0) * 0.5);
	col *= 1.0 - 0.06 * relief_k * (1.0 - smoothstep(0.20, 0.46, elev)) * (1.0 - rock);

	// --- brzegi: bujniejsza trawa i trzciny nad wodą, wąski pas mokrego piasku/mułu tuż przy linii wody
	float bankb = max(smoothstep(0.2, 0.7, ft.b), smoothstep(lake_t - 0.07, lake_t - 0.03, lake)) * (1.0 - road);
	col = mix(col, col * vec3(0.82, 1.0, 0.78), bankb * 0.45 * (1.0 - snow));
	int ls = int(floor(texture(lake_style_tex, uv).r * 6.375 + 0.5));
	float f_reed = float(ls == 1 || ls == 4);
	f_reed = max(f_reed, water_dull * 0.75 * float(ls == 0) * smoothstep(0.42, 0.56, detail_s(wp + vec2(260.0, 31.0), 240.0)));   // łany trzcin odcinkami wzdłuż rzek
	float f_bare = float(ls == 2 || ls == 3 || ls == 5);
	// trzcinowiska: szeroki, gęsty pas wokół jezior zarośniętych i bagiennych; plaże i skały prawie gołe
	bankb = max(bankb, f_reed * smoothstep(lake_t - 0.10, lake_t - 0.04, lake) * (1.0 - smoothstep(lake_t + 0.012, lake_t + 0.03, lake)) * (1.0 - road));
	float reed = 0.0;
	if (bankb > 0.0) {
		reed = smoothstep(0.60 - 0.24 * f_reed, 0.70 - 0.24 * f_reed, detail(wp + vec2(91.0, 17.0), 6.0)) * bankb * (1.0 - snow * 0.85) * (1.0 - 0.85 * f_bare);
	}
	vec3 reed_c = mix(vec3(0.30, 0.40, 0.16), vec3(0.62, 0.56, 0.36), snow * 0.7);
	col = mix(col, reed_c * (0.85 + 0.3 * d_grain), reed * 0.6);
	col = mix(col, vec3(0.66, 0.62, 0.38), reed * step(0.78, d_grain) * near * 0.5);
	// pas brzegu wg stylu jeziora: szeroka jasna plaża, żwir pod skałami, ciemny muł w trzcinach i na bagnie
	float shore_w = ls == 2 ? 0.085 : (ls == 5 ? 0.05 : 0.03);
	float sand = max(smoothstep(0.22, 0.44, rv_f), smoothstep(lake_t - shore_w, lake_t - shore_w * 0.2, lake)) * (1.0 - road);
	vec3 shore_c = sand_c;
	if (ls == 2 || ls == 5) { shore_c = vec3(0.86, 0.80, 0.60); }
	else if (ls == 3) { shore_c = vec3(0.46, 0.47, 0.44); }
	else if (ls == 1) { shore_c = vec3(0.36, 0.38, 0.25); }
	else if (ls == 4) { shore_c = vec3(0.30, 0.33, 0.21); }
	shore_c = mix(shore_c, shore_c * vec3(0.9, 0.95, 1.05) + 0.25, snow * 0.6);
	vec3 sand_col = mix(shore_c, shore_c * 0.72, smoothstep(0.55, 1.0, sand) * ((ls == 2 || ls == 5) ? 0.35 : 1.0)) * (0.9 + 0.2 * d_fine);
	col = mix(col, sand_col, sand * 0.85);
	col = mix(col, reed_c * (0.85 + 0.3 * d_grain), reed * 0.55 * f_reed);                     // trzciny wchodzą na muł

	// --- woda: płycizna (widać dno), głębia ciemna; fale z cieniowaniem, odbicie nieba, iskry słońca
	if (w > 0.0) {
	float ford = smoothstep(0.05, 0.9, texture(ford_tex, uv).r) * river;
	float depth = max(smoothstep(0.48, 0.95, ft.r) * (1.0 - ford * 0.85), smoothstep(lake_t, lake_t + 0.07, lake));
	// barwa wody wg stylu jeziora (rzeki: spokojny, niebieskozielony nurt); w jeziorach głębia schodzi pasami
	vec3 wa = vec3(0.31, 0.49, 0.50);
	vec3 wb = vec3(0.19, 0.37, 0.46);
	vec3 wc = vec3(0.11, 0.25, 0.38);
	float bed_k = 0.38;
	if (ls == 1) { wa = vec3(0.29, 0.46, 0.43); wb = vec3(0.17, 0.35, 0.42); wc = vec3(0.11, 0.24, 0.35); bed_k = 0.25; }
	else if (ls == 2) { wa = vec3(0.58, 0.82, 0.77); wb = vec3(0.26, 0.60, 0.70); wc = vec3(0.11, 0.32, 0.52); bed_k = 0.5; }
	else if (ls == 3) { wa = vec3(0.20, 0.34, 0.38); wb = vec3(0.11, 0.22, 0.31); wc = vec3(0.06, 0.14, 0.22); bed_k = 0.12; }
	else if (ls == 4) { wa = vec3(0.34, 0.38, 0.28); wb = vec3(0.25, 0.33, 0.28); wc = vec3(0.18, 0.27, 0.26); bed_k = 0.15; }
	else if (ls == 5) { wa = vec3(0.43, 0.69, 0.69); wb = vec3(0.20, 0.46, 0.59); wc = vec3(0.11, 0.29, 0.45); bed_k = 0.42; }
	// motyw mapy (zima, pustynia) nadal lekko barwi wodę
	vec3 theme_w = (water_a + water_b + water_c) / (vec3(0.36, 0.55, 0.50) + vec3(0.17, 0.38, 0.43) + vec3(0.08, 0.22, 0.31));
	wa *= mix(vec3(1.0), theme_w, 0.6);
	wb *= mix(vec3(1.0), theme_w, 0.6);
	wc *= mix(vec3(1.0), theme_w, 0.6);
	float dband = mix(depth, floor(depth * 5.0 + 0.5) / 5.0, 0.75 * lake_w * (1.0 - river));
	vec3 water = mix(wa, wb, smoothstep(0.0, 0.4, dband));
	water = mix(water, wc, smoothstep(0.4, 1.0, dband));
	// dno w płyciźnie: piasek i kamyki prześwitujące przez wodę
	float bottom = 1.0 - smoothstep(0.0, 0.4, depth);
	vec3 bed = mix(shore_c * 0.9, shore_c * 0.72, smoothstep(0.4, 0.7, d_mid)) * (0.92 + 0.16 * d_fine);
	water = mix(water, bed, bottom * bed_k);
	if (water_dull > 0.0) {
		// Woda widziana z góry pod niskim słońcem: toń prawie czarna, na niej szerokie płaty odbitego nieba,
		// jasne smugi nurtu wyciągnięte wzdłuż biegu rzeki, a w płyciźnie prześwituje dno - ciemny muł i jasne łachy piasku.
		float sky1 = detail_s(wp + vec2(tm() * 5.0, tm() * 2.0), 620.0);
		float sky2 = detail_s(wp * vec2(1.0, 0.6) + vec2(-tm() * 3.0, 40.0), 260.0);
		vec3 aw = mix(vec3(0.10, 0.15, 0.20), vec3(0.19, 0.27, 0.34), smoothstep(0.25, 0.75, sky1));
		aw = mix(aw, vec3(0.44, 0.53, 0.61), smoothstep(0.50, 0.80, sky1 * 0.55 + sky2 * 0.45) * 0.5);
		aw = mix(aw, vec3(0.07, 0.11, 0.15), smoothstep(0.55, 1.0, depth) * 0.3);          // głębia środkiem nurtu
		// zmarszczki nurtu: drobne, miękkie błyski w skupiskach (wcześniejsze długie smugi zwijały się w "warstwice")
		float streak = textureLod(detail_tex, wp / 30.0 + vec2(tm() * 0.035, tm() * 0.02), dlod(30.0)).r;
		float streak_p = smoothstep(0.48, 0.66, detail_s(wp + vec2(31.0 - tm() * 4.0, 5.0), 300.0));
		aw = mix(aw, vec3(0.50, 0.59, 0.66), smoothstep(0.62, 0.74, streak) * streak_p * river * 0.34 * smoothstep(0.15, 0.5, depth));
		float shoal = smoothstep(0.36, 0.74, detail_s(wp + vec2(410.0, 77.0), 260.0));
		vec3 sandbar = vec3(0.76, 0.68, 0.49) * (0.9 + 0.2 * d_fine);
		vec3 bedc = mix(vec3(0.20, 0.22, 0.19), mix(sandbar, aw, 0.35), shoal);          // dno widziane przez wodę
		aw = mix(aw, bedc, (1.0 - smoothstep(0.0, 0.55, depth)) * mix(0.45, 0.80, shoal));
		// łachy na środku nurtu: tylko w rzekach, tam gdzie nie jest głęboko
		float bar = shoal * smoothstep(0.60, 0.74, detail_s(wp + vec2(90.0, 300.0), 330.0)) * (1.0 - smoothstep(0.25, 0.60, depth)) * river * 0.8;
		aw = mix(aw, sandbar, bar);
		aw = mix(aw, sandbar * 0.55, bar * (1.0 - smoothstep(0.72, 0.80, detail_s(wp + vec2(90.0, 300.0), 330.0))) * 0.6);   // mokry brzeg łachy
		water = mix(water, aw, water_dull);
	}
	vec2 flow = vec2(tm() * 0.010, tm() * 0.016);
	float h1 = textureLod(detail_tex, wp / 110.0 + flow, dlod(110.0)).r;
	float h2 = textureLod(detail_tex, wp / 38.0 - flow * 1.7, dlod(38.0)).r;
	float h1o = textureLod(detail_tex, (wp + vec2(3.0)) / 110.0 + flow, dlod(110.0)).r;
	float h2o = textureLod(detail_tex, (wp + vec2(3.0)) / 38.0 - flow * 1.7, dlod(38.0)).r;
	float slope = (h1 - h1o) * 0.65 + (h2 - h2o) * 0.35;
	water *= 1.0 + clamp(slope * 7.0, -0.08, 0.08);                                   // światło z lewej-góry na falach
	water = mix(water, vec3(0.58, 0.70, 0.76), smoothstep(0.55, 0.9, detail(wp + vec2(tm() * 3.0), 900.0)) * 0.13);
	float spark = smoothstep(0.80, 0.88, h1 * h2 * 1.65) * smoothstep(0.15, 0.5, depth);
	water += vec3(0.32, 0.32, 0.28) * spark * mix(0.5, 1.0, near) * (1.0 - snow * 0.6) * (1.0 - 0.75 * water_dull);
	// piana: przy linii brzegu i na kamieniach w brodzie
	float foam_n = smoothstep(0.60, 0.80, textureLod(detail_tex, wp / 20.0 + vec2(tm() * 0.03, -tm() * 0.02), dlod(20.0)).r);
	float rim = w * (1.0 - smoothstep(0.0, 0.07, depth));
	water = mix(water, vec3(0.84, 0.89, 0.86), (rim * ((ls == 2 || ls == 5) ? 0.7 : 0.22) + ford * 0.10) * foam_n * mix(0.4, 1.0, near));
	float lake_only = lake_w * (1.0 - river);
	if (ls == 1) {
		// lilie wodne na płyciźnie: okrągłe liście, na niektórych biały albo różowy kwiat
		vec2 lc = floor(wp / 7.0);
		vec2 lh = hcell(ivec2(lc), 13);
		vec2 lp = (lc + 0.25 + lh * 0.5) * 7.0;
		float pad = step(length(wp - lp), 1.9) * step(0.70, lh.y) * step(0.04, depth) * (1.0 - smoothstep(0.35, 0.6, depth)) * lake_only * (1.0 - snow);
		water = mix(water, vec3(0.34, 0.54, 0.27) * (0.9 + 0.2 * lh.x), pad);
		float bloom = pad * step(length(wp - lp - vec2(0.8, -0.6)), 0.9) * step(0.55, lh.x);
		water = mix(water, mix(vec3(0.94, 0.93, 0.88), vec3(0.90, 0.60, 0.68), step(0.8, lh.x)), bloom * near);
	} else if (ls == 4) {
		// bagno: kępy turzyc wystające z wody, rzęsa i gnijące pnie
		float tn = detail(wp + vec2(13.0, 77.0), 46.0) + (d_mid - 0.5) * 0.08;
		float tuss = smoothstep(0.60, 0.63, tn) * (1.0 - smoothstep(0.45, 0.8, depth)) * lake_only;
		vec3 tuss_c = mix(vec3(0.30, 0.40, 0.17), vec3(0.44, 0.46, 0.22), step(0.6, d_grain)) * (0.85 + 0.3 * d_fine);
		water = mix(water, vec3(0.40, 0.48, 0.26), step(0.80, detail(wp + vec2(5.0, 31.0), 5.0)) * lake_only * 0.6 * (1.0 - snow));
		water = mix(water, mix(tuss_c, vec3(0.9), snow * 0.7), tuss);
	}
	// zima: kra i lód przy brzegach
	float ice = snow * max(rim * 1.4, smoothstep(0.72, 0.75, detail(wp + vec2(tm() * 0.6, tm() * 1.1), 70.0)) * 0.55 * (1.0 - smoothstep(0.3, 0.8, depth)));
	water = mix(water, vec3(0.80, 0.86, 0.92) * (0.9 + 0.15 * d_fine), clamp(ice, 0.0, 0.85));
	col = mix(col, water, w);
	}
	if (ls == 3) {
		// głazy na brzegu i w przybrzeżnej wodzie: rozrzucone nieregularnie (pełny rozrzut w komórce,
		// większość komórek pusta, więc nie widać siatki), w skupiskach, różnej wielkości; jasny wierzch, ciemny bok, cień
		float band = smoothstep(lake_t - 0.08, lake_t - 0.06, lake) * (1.0 - smoothstep(lake_t + 0.05, lake_t + 0.07, lake)) * (1.0 - road);
		if (band > 0.01) {
			vec2 rw = wp;   // bez zawirowania współrzędnych - zniekształcało głazy; siatkę rozbija pełny rozrzut w komórce
			float clump = smoothstep(0.38, 0.62, detail(wp + vec2(140.0, 20.0), 70.0));   // skupiska i puste odcinki brzegu
			vec2 rbase = floor(rw / 15.0);
			float rock = 0.0;
			float shadow = 0.0;
			float lit = 0.0;
			float rim = 0.0;
			for (int oy = -1; oy <= 1; oy++) {
				for (int ox = -1; ox <= 1; ox++) {
					vec2 rc = rbase + vec2(float(ox), float(oy));
					vec2 rh = hcell(ivec2(rc), 11);
					vec2 rh2 = hcell(ivec2(rc), 12);
					if (rh2.x > 0.22 + 0.5 * clump) { continue; }          // większość komórek pusta
					vec2 rp = (rc + rh) * 15.0;
					float rr = 1.6 + rh2.y * rh2.y * 4.4;                  // dużo drobnych, mało wielkich
					// głaz jest albo cały, albo wcale: o jego obecności decyduje położenie środka względem linii brzegu
					float lk = texture(lake_tex, (wp + (rp - rw)) / map_size).r;
					if (lk < lake_t - 0.03 || lk > lake_t + 0.02) { continue; }
					vec2 rv = rw - rp;
					rv.x *= 1.0 + (rh.x - 0.5) * 0.5;                      // lekko spłaszczone, każdy inaczej
					shadow = max(shadow, step(length(rv - vec2(1.3, 1.5)), rr));
					if (length(rv) < rr) {
						rock = 1.0;
						lit = (rv.x + rv.y) / rr;
						rim = step(rr - 0.9, length(rv));
					}
				}
			}
			col = mix(col, col * 0.55, shadow * 0.6 * (1.0 - rock));
			vec3 rock_c = lit < -0.55 ? vec3(0.70, 0.70, 0.67) : (lit < 0.45 ? vec3(0.52, 0.53, 0.52) : vec3(0.33, 0.35, 0.37));
			rock_c = mix(rock_c, vec3(0.92, 0.94, 0.97), snow * step(lit, -0.2) * 0.8);
			col = mix(col, rock_c * (0.92 + 0.16 * d_fine), rock);
			col = mix(col, vec3(0.16, 0.17, 0.19), rock * rim * step(0.3, lit));
		}
	}

	// --- cienie chmur sunące po polu bitwy + łagodne falowanie terenu (duże, miękkie plamy światła)
	float cloud = smoothstep(0.50, 0.72, detail(wp + vec2(tm() * 11.0, tm() * 5.0), 5200.0));
	col *= 1.0 - cloud_k * cloud;
	col *= 0.95 + 0.10 * detail(wp + vec2(1900.0, 400.0), 2600.0);

	// --- grading w stylu ilustracji: nasycone, głębokie kolory, ciepłe światło
	col *= grade;
	col *= tint;
	float lum = lum3(col);
	col = mix(vec3(lum), col, sat);
	col = (col - 0.42) * contrast + 0.42 - 0.014;
	// --- posteryzacja z ditheringiem na siatce pikseli (lekko pikselowy wygląd)
	col = floor(col * color_levels + bayer4(cell)) / color_levels;

	// --- stara mapa sztabowa (przy dużym oddaleniu): pożółkły papier, wzgórza kreskowane po spadku, lasy znaczone
	// kółkami drzew, wody obwiedzione atramentem z liniami brzegowymi, drogi jako brunatne kreski, działki cienkim konturem.
	// Nazwy miejsc i oddziały dorysowuje nakładka (overlay.gd).
	if (paper > 0.001) {
		vec2 pw = wp_raw;                                     // rysunek mapy w pełnej rozdzielczości ekranu (bez siatki pikseli terenu)
		vec3 pc = vec3(0.925, 0.868, 0.725);
		pc *= 0.93 + 0.11 * detail_s(pw + vec2(120.0, 990.0), 4200.0);
		pc += (d_fine - 0.5) * 0.035;
		pc = mix(pc, vec3(0.80, 0.67, 0.46), smoothstep(0.66, 0.76, detail_s(pw + vec2(2100.0, 300.0), 1700.0)) * 0.22);   // zacieki
		float pm_ev = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
		pc *= mix(0.80, 1.0, smoothstep(0.0, 0.07, pm_ev));
		vec3 ink = vec3(0.17, 0.13, 0.10);
		float lw = max(1.3, ppx * 0.8);                       // połowa grubości kreski w jednostkach świata (ok. 1 piksel ekranu)
		pc *= 1.0 + hsh * 0.20;
		// pola: lekki ugier pod uprawami, cienki kontur bloków
		pc = mix(pc, vec3(0.90, 0.80, 0.58), cultiv * enclosed * 0.16);
		pc = mix(pc, ink, (1.0 - smoothstep(lw, lw * 1.8, ed)) * enclosed * 0.20 * (1.0 - fm));
		// lasy: zielonkawy podkład i znaki drzew
		pc = mix(pc, vec3(0.78, 0.80, 0.60), fm * 0.45);
		float pm_flev = log2(max(ppx * 4.5 / 30.0, 1.0));
		float pm_fL = floor(pm_flev);
		float pm_ft = smoothstep(0.25, 0.75, pm_flev - pm_fL);
		float pm_fs0 = 30.0 * exp2(pm_fL);
		vec2 pm_tm = mix(tree_mark(pw, pm_fs0, lw), tree_mark(pw, pm_fs0 * 2.0, lw), pm_ft) * fm;
		pc = mix(pc, mix(ink, vec3(0.20, 0.28, 0.14), 0.5), pm_tm.x * 0.66);
		pc = mix(pc, ink, pm_tm.y * 0.5);
		// wzgórza: pęczki kresek biegnących po spadku; im stromiej, tym dłuższe i ciemniejsze
		// siatka pęczków zakotwiczona w świecie, w poziomach co 2x; przy zmianie zoomu sąsiednie poziomy
		// przenikają się płynnie (wcześniej rozmiar komórki szedł za zoomem i kreski "pływały")
		float pm_lev = log2(max(ppx * 13.0 / 110.0, 1.0));
		float pm_L = floor(pm_lev);
		float pm_t = smoothstep(0.25, 0.75, pm_lev - pm_L);
		float pm_cs0 = 110.0 * exp2(pm_L);
		float pm_stroke = mix(hill_hatch(pw, pm_cs0, lw), hill_hatch(pw, pm_cs0 * 2.0, lw), pm_t);
		pc = mix(pc, ink, pm_stroke * (1.0 - fm * 0.75));
		// skały: przyciemnienie i gęsty punktowany cień
		pc = mix(pc, pc * 0.84, rock);
		pc = mix(pc, ink, step(0.78, hcell(ivec2(floor(pw / (ppx * 2.0))), 23).x) * rock * 0.45);
		// bagna: poziome kreseczki
		vec2 pm_sc = vec2(ppx * 8.0 + 16.0, ppx * 3.0 + 6.0);
		float pm_sw = step(fract(pw.y / pm_sc.y), 0.25) * step(0.5, hcell(ivec2(floor(pw / pm_sc)), 24).x);
		pc = mix(pc, vec3(0.25, 0.33, 0.36), pm_sw * swm * 0.55);
		// wody: bladoniebieski podkład, linie brzegowe, atramentowy kontur
		float pm_hbr = clamp(0.03 * ppx, 0.05, 0.16);
		float pm_re = 1.0 - smoothstep(pm_hbr * 0.6, pm_hbr, abs(rv_f - 0.47));
		float pm_hbl = clamp(0.0016 * ppx, 0.003, 0.012);
		float pm_le = 1.0 - smoothstep(pm_hbl * 0.6, pm_hbl, abs(lake - lake_t));
		pc = mix(pc, vec3(0.80, 0.85, 0.80) * (0.96 + 0.06 * d_fine), w);
		float pm_wl = step(fract((lake - lake_t) * 70.0), 0.22) * (1.0 - smoothstep(0.0, 0.06, lake - lake_t)) * lake_w;
		pc = mix(pc, vec3(0.14, 0.18, 0.28), pm_wl * 0.35);
		pc = mix(pc, vec3(0.12, 0.16, 0.24), max(pm_re, pm_le) * 0.85);
		// drogi: brunatna kreska; szersze trakty z bliska jako podwójna linia
		float pm_rl = smoothstep(0.30, 0.42, ft.g);
		float pm_rc = smoothstep(0.72, 0.86, ft.g) * (1.0 - smoothstep(3.0, 6.0, ppx));
		pc = mix(pc, vec3(0.30, 0.20, 0.13), pm_rl * (1.0 - pm_rc * 0.85) * 0.9);
		col = mix(col, pc, paper);
	}

	COLOR = vec4(clamp(col, 0.0, 1.0), 1.0);
}
