class_name Effects
extends Node2D
## Efekty: smugi strzałów, błyski z luf, dym prochowy, iskry walki wręcz, kule armatnie, plusk wody.
## Dym, kurz i mgła bitewna to bufory pierścieniowe rysowane MultiMeshem: pozycję, wielkość, barwę i krycie
## każdego kłębu liczy shader z danych zapisanych raz przy wystrzale (czas startu, życie, wyrzut, dryf),
## więc co klatkę zmienia się tylko jeden parametr - bieżący czas efektów.

const SHOT_LIFE := 0.14
const MAX_SMOKE := 1400
const MAX_DUST := 700
const MAX_HAZE := 320
const MAX_GLOW := 384

var shots: Array = []   # [from, to, age]
const WIND := Vector2(3.5, -1.2)   # wspólny powiew: dym całej bitwy odpływa w jedną stronę
const JET_DECAY := 5.0             # jak szybko gaśnie wyrzut dymu z lufy
var _puffs: Array[ImageTexture] = []
var sparks: Array = []  # [pos, age]
var gore: Array = []    # [pos, vel, age, size] - krople krwi lecące po trafieniu
const GORE_LIFE := 0.45
var splashes: Array = []  # [pos, age]
var blasts: Array = []  # [pos, age, size]          - wybuch: błysk, kula ognia, fala uderzeniowa
var debris: Array = []  # [pos, vel, z, vz, age, size, col] - grudy ziemi wyrzucone w powietrze
var leaves: Array = []  # [pos, vel, z, age, col, phase] - liście opadające z trafionego drzewa
var fires: Array = []   # [pos, dir, age, seed] - ogień z lufy muszkietu
const FIRE_LIFE := 0.11
const LEAF_LIFE := 2.6
const BLAST_LIFE := 0.55
const GRAVITY := 260.0
var pellets: Array = [] # [from, to, age, life] - kule kartacza: jasne smugi rozchodzące się wachlarzem
var blazes: Array = []  # [pos, dir, age, size, wide, seed] - płomień wylotowy działa: wąski jęzor ognia w osi lufy
const BLAZE_LIFE := 0.2

# --- mgła bitewna: długo wiszący, szaroniebieski opar nad liniami, które długo strzelają
const HAZE_CELL := 160.0
# [kolor, krycie jednego płatu, co ile wystrzałów w komórce nowy płat, najkrótszy odstęp płatów w komórce (s)]
const HAZE_PRESETS := [
	[Color(0.72, 0.76, 0.82), 0.0, 12.0, 10.0],      # 0: bez mgły (dawny wygląd)
	[Color(0.72, 0.76, 0.82), 0.075, 10.0, 8.0],     # 1: domyślnie - lekka szaroniebieska
	[Color(0.66, 0.71, 0.79), 0.09, 8.0, 7.0],       # 2: gęsta, chłodniejsza
	[Color(0.74, 0.73, 0.70), 0.07, 10.0, 9.0],      # 3: szarobrązowa (prochowa)
]
var haze_style := 1
var underside := 0.55   # przyciemnienie spodu kłębów dymu (szarobrązowy cień od dołu)
var _haze_acc := {}     # Vector2i -> [liczba wystrzałów, suma pozycji, czas ostatniego płatu]
var _glow_acc := {}     # Vector2i -> [liczba wystrzałów, suma pozycji] - błyski salwy łączone w komórkach co klatkę

var _now := 0.0         # zegar efektów (czas symulacji; stoi w pauzie)
var _smoke_ring: PuffRing
var _dust_ring: PuffRing
var _haze_ring: PuffRing
var _glow_ring: PuffRing
var _puff_mat: ShaderMaterial
var _glow_mat: ShaderMaterial
var _atlas: ImageTexture


class PuffRing:
	## Bufor pierścieniowy instancji MultiMesh (16 liczb na instancję: transformacja-dane, kolor, dane własne).
	## Nowy kłąb nadpisuje najstarszy - bez przesuwania tablic.
	var mm: MultiMesh
	var buf := PackedFloat32Array()
	var head := 0
	var count := 0
	var cap := 0
	var dirty := false

	func _init(n: int) -> void:
		cap = n
		mm = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_2D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = Effects._quad()
		mm.instance_count = n
		mm.visible_instance_count = 0
		# dane w transformacji to nie prawdziwe położenie - wyłączamy liczenie granic (i odrzucanie) z instancji
		mm.custom_aabb = AABB(Vector3(-100000, -100000, -1), Vector3(200000, 200000, 2))
		buf.resize(n * 16)

	func put(p: Vector2, jet: Vector2, drift: Vector2, col: Color, t0: float, life: float, rad: float, code: float) -> void:
		var o := head * 16
		buf[o] = jet.x
		buf[o + 1] = drift.x
		buf[o + 2] = 0.0
		buf[o + 3] = p.x
		buf[o + 4] = jet.y
		buf[o + 5] = drift.y
		buf[o + 6] = 0.0
		buf[o + 7] = p.y
		buf[o + 8] = col.r
		buf[o + 9] = col.g
		buf[o + 10] = col.b
		buf[o + 11] = col.a
		buf[o + 12] = t0
		buf[o + 13] = life
		buf[o + 14] = rad
		buf[o + 15] = code
		head = (head + 1) % cap
		count = mini(count + 1, cap)
		dirty = true

	func flush() -> void:
		if dirty:
			dirty = false
			mm.visible_instance_count = count
			mm.buffer = buf


class PuffLayer extends Node2D:
	## Węzeł rysujący gotowe MultiMeshe (polecenia rysowania nagrane raz - dalej zmienia się tylko bufor i czas).
	var rings: Array = []
	var tex: Texture2D

	func _draw() -> void:
		for r in rings:
			draw_multimesh((r as PuffRing).mm, tex)


static var _qm: QuadMesh


static func _quad() -> QuadMesh:
	if _qm == null:
		_qm = QuadMesh.new()
		_qm.size = Vector2(1, 1)
	return _qm


const PUFF_SHADER := """
shader_type canvas_item;
render_mode skip_vertex_transform;
// Kłąb dymu / kurzu / mgły liczony w całości z danych instancji (bez aktualizacji z CPU co klatkę):
// transformacja instancji niesie dane - początek (origin), wyrzut z lufy (oś x) i dryf z wiatrem (oś y).
uniform float now = 0.0;
uniform float underside = 0.5;
varying float v_kind;
varying vec2 v_ofs;

void vertex() {
	vec2 p0 = vec2(MODEL_MATRIX[3][0], MODEL_MATRIX[3][1]);
	vec2 jet = vec2(MODEL_MATRIX[0][0], MODEL_MATRIX[0][1]);
	vec2 drift = vec2(MODEL_MATRIX[1][0], MODEL_MATRIX[1][1]);
	float t0 = INSTANCE_CUSTOM.x;
	float life = INSTANCE_CUSTOM.y;
	float rad = INSTANCE_CUSTOM.z;
	float code = floor(INSTANCE_CUSTOM.w / 10.0);
	float rot0 = INSTANCE_CUSTOM.w - code * 10.0;
	float kind = floor(code / 4.0);
	float vi = code - kind * 4.0;
	float age = now - t0;
	v_kind = kind;
	if (life <= 0.0 || age < 0.0 || age >= life) {
		VERTEX = vec2(-1.0e7);
		COLOR = vec4(0.0);
		v_ofs = vec2(0.0);
	} else {
		float t = age / life;
		vec2 pos;
		float r;
		float a;
		vec3 col;
		vec2 sc = vec2(1.0);
		float spin = fract(rot0 * 7.13) - 0.5;
		if (kind < 0.5) {
			// dym prochowy: wyrzut z lufy wygasa wykładniczo, potem tylko wiatr; szybko puchnie, potem wolno
			pos = p0 + jet * ((1.0 - exp(-age * 5.0)) / 5.0) + drift * age;
			float g = 1.0 - min(t * 1.6, 1.0);
			r = rad * (1.0 + 2.8 * (1.0 - g * g));
			a = 0.68 * min(age / 0.04, 1.0) * pow(1.0 - t, 1.4);
			col = mix(vec3(1.0, 0.86, 0.62), vec3(0.95, 0.95, 0.92), clamp(age / 0.18, 0.0, 1.0));
			col = mix(col, vec3(0.78, 0.78, 0.76), t);
			col *= COLOR.rgb;
		} else if (kind < 1.5) {
			// kurz: ciężki - szybko traci rozpęd, ściele się nisko (spłaszczony), krócej
			pos = p0 + jet * ((1.0 - exp(-age * 3.5)) / 3.5) + drift * age;
			r = rad * (1.0 + 1.8 * (1.0 - exp(-age * 3.0)) + 0.9 * t);
			a = min(age / 0.06, 1.0) * pow(1.0 - t, 1.6);
			col = COLOR.rgb;
			sc = vec2(1.0, 0.8);
			spin *= 0.8;
		} else {
			// mgła bitewna: wielki, miękki płat - narasta kilka sekund, wisi, powoli rzednie i rozpływa się
			pos = p0 + drift * age;
			r = rad * (1.0 + 0.6 * t);
			a = smoothstep(0.0, 0.08, t) * (1.0 - smoothstep(0.5, 1.0, t));
			col = COLOR.rgb;
			spin *= 0.05;
		}
		float ang = rot0 + spin * age;
		vec2 cs = vec2(cos(ang), sin(ang));
		vec2 l = (UV - 0.5) * 2.5 * r * sc;
		vec2 o = vec2(l.x * cs.x - l.y * cs.y, l.x * cs.y + l.y * cs.x);
		v_ofs = o / (1.25 * r);
		VERTEX = pos + o;
		UV = vec2((vi + UV.x) * 0.25, UV.y);
		COLOR = vec4(col, a * COLOR.a);
	}
}

void fragment() {
	vec4 tx = texture(TEXTURE, UV);
	vec3 c = COLOR.rgb * tx.rgb;
	float a = COLOR.a * tx.a;
	if (v_kind < 0.5) {
		// spód kłębu w cieniu: szarobrązowy od dołu (ekranu), jaśniejszy wierzch
		float under = smoothstep(-0.25, 0.85, v_ofs.y);
		c = mix(c, c * vec3(0.64, 0.59, 0.52), under * underside);
		c *= 1.0 + 0.05 * underside * smoothstep(0.1, -0.8, v_ofs.y);
	} else if (v_kind > 1.5) {
		float d2 = dot(v_ofs, v_ofs);
		a = COLOR.a * exp(-d2 * 2.4) * (0.55 + 0.45 * tx.a);
		c = COLOR.rgb * (0.94 + 0.08 * smoothstep(0.4, -0.6, v_ofs.y));
	}
	COLOR = vec4(c, a);
}
"""

const GLOW_SHADER := """
shader_type canvas_item;
render_mode skip_vertex_transform, blend_add;
// Łuna wystrzału na ziemi: krótki, ciepły, addytywny błysk (salwa rozświetla grunt i dym przed linią).
uniform float now = 0.0;
varying vec2 v_q;

void vertex() {
	vec2 p0 = vec2(MODEL_MATRIX[3][0], MODEL_MATRIX[3][1]);
	float t0 = INSTANCE_CUSTOM.x;
	float life = INSTANCE_CUSTOM.y;
	float rad = INSTANCE_CUSTOM.z;
	float strength = INSTANCE_CUSTOM.w;
	float age = now - t0;
	v_q = (UV - 0.5) * 2.0;
	if (life <= 0.0 || age < 0.0 || age >= life) {
		VERTEX = vec2(-1.0e7);
		COLOR = vec4(0.0);
	} else {
		float t = age / life;
		float k = min(age / 0.02, 1.0) * (1.0 - t) * (1.0 - t);
		VERTEX = p0 + v_q * rad * (0.85 + 0.3 * t);
		COLOR = vec4(COLOR.rgb, strength * k * COLOR.a);
	}
}

void fragment() {
	float d2 = dot(v_q, v_q);
	float g = exp(-d2 * 3.2) * (1.0 - smoothstep(0.75, 1.0, d2));
	COLOR = vec4(COLOR.rgb * mix(0.85, 1.15, exp(-d2 * 12.0)), COLOR.a * g);
}
"""


func _ready() -> void:
	_build_puffs()
	_puff_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = PUFF_SHADER
	_puff_mat.shader = sh
	_glow_mat = ShaderMaterial.new()
	var gs := Shader.new()
	gs.code = GLOW_SHADER
	_glow_mat.shader = gs
	_dust_ring = PuffRing.new(MAX_DUST)
	_smoke_ring = PuffRing.new(MAX_SMOKE)
	_haze_ring = PuffRing.new(MAX_HAZE)
	_glow_ring = PuffRing.new(MAX_GLOW)
	# kolejność rysowania: kurz pod wszystkim, nad nim mgła i dym (pod płomieniami i iskrami rysowanymi przez ten węzeł),
	# na wierzchu addytywne łuny wystrzałów
	var dust_layer := PuffLayer.new()
	dust_layer.rings = [_dust_ring]
	dust_layer.tex = _atlas
	dust_layer.material = _puff_mat
	dust_layer.show_behind_parent = true
	add_child(dust_layer)
	var smoke_layer := PuffLayer.new()
	smoke_layer.rings = [_haze_ring, _smoke_ring]
	smoke_layer.tex = _atlas
	smoke_layer.material = _puff_mat
	smoke_layer.show_behind_parent = true
	add_child(smoke_layer)
	var glow_layer := PuffLayer.new()
	glow_layer.rings = [_glow_ring]
	glow_layer.tex = _atlas
	glow_layer.material = _glow_mat
	add_child(glow_layer)
	var ua := OS.get_cmdline_user_args()
	var hi := ua.find("--hazevar")
	if hi >= 0 and hi + 1 < ua.size():
		haze_style = clampi(int(ua[hi + 1]), 0, HAZE_PRESETS.size() - 1)
		underside = 0.0 if haze_style == 0 else underside
	_puff_mat.set_shader_parameter("underside", underside)
	set_process(ua.has("--smokeshot") or ua.has("--gputime"))
	if ua.has("--gputime"):
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)


func _build_puffs() -> void:
	## Miękkie, poszarpane kłęby dymu (kilka wariantów): suma przesuniętych gaussów + szum na brzegu.
	## Warianty leżą obok siebie w jednym atlasie 256x64 (jedna tekstura dla wszystkich MultiMeshy).
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var n := 64
	var atlas := Image.create(n * 4, n, false, Image.FORMAT_RGBA8)
	for v in 4:
		var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
		var blobs := []
		for k in 5:
			blobs.append([Vector2(rng.randf_range(-0.22, 0.22), rng.randf_range(-0.22, 0.22)), rng.randf_range(0.18, 0.3)])
		for y in n:
			for x in n:
				var q := Vector2((x + 0.5) / n - 0.5, (y + 0.5) / n - 0.5)
				var a := 0.0
				for b in blobs:
					var d: float = (q - b[0]).length() / b[1]
					a = maxf(a, exp(-d * d * 1.6))
				a *= clampf(1.0 - (q.length() - 0.38) / 0.12, 0.0, 1.0)
				var shade := 0.88 + 0.12 * clampf(0.5 - q.y, 0.0, 1.0)   # jaśniejszy od góry
				var c := Color(shade, shade, shade * 0.98, a)
				img.set_pixel(x, y, c)
				atlas.set_pixel(v * n + x, y, c)
		_puffs.append(ImageTexture.create_from_image(img))
	_atlas = ImageTexture.create_from_image(atlas)


func _code(kind: int) -> float:
	## Rodzaj kłębu, wariant tekstury i obrót spakowane w jedną liczbę (shader rozpakowuje).
	return float((kind * 4 + randi() % 4) * 10) + randf() * TAU


func add_shot(from: Vector2, to: Vector2) -> void:
	Net.record([0, from, to])
	shots.append([from, to, 0.0])
	fires.append([from, (to - from).normalized(), 0.0, randf()])
	# wystrzał muszkietu: 3 kłęby wyrzucone z lufy do przodu, potem puchną i odpływają z wiatrem
	var dir := (to - from).normalized()
	for k in 3:
		var jet := dir.rotated(randf_range(-0.35, 0.35)) * randf_range(18.0, 46.0) * (1.0 - k * 0.25)
		_add_smoke(from + Vector2(randf_range(-1, 1), randf_range(-1, 1)), randf_range(3.5, 6.0), randf_range(2.2, 3.4),
			WIND * randf_range(0.6, 1.2) + Vector2(randf_range(-1.0, 1.0), randf_range(-1.5, 0.5)), jet)
	_feed_haze(from + dir * 18.0, 1.0)
	_feed_glow(from + dir * 6.0)


func add_cannon_smoke(p: Vector2, dir: Vector2) -> void:
	if Regiment.battle != null and Regiment.battle.cam != null:
		Regiment.battle.cam.shake(p, 1.6)
	Net.record([1, p, dir])
	blazes.append([p, dir, 0.0, 1.0, 1.0, randf()])
	# zapał: krótki jęzor ognia i kłąb dymu z otworu zapałowego, tam gdzie kanonier przyłożył lont
	var vent := p - dir * 20.0
	blazes.append([vent, dir.rotated(-2.0), 0.0, 0.2, 1.0, randf()])
	sparks.append([vent, 0.0])
	_add_smoke(vent, randf_range(2.5, 4.0), randf_range(2.0, 3.5), WIND * 0.7 + Vector2(randf_range(-2, 2), randf_range(-3, -1)), dir.rotated(-2.0) * 14.0)
	for k in 11:
		var jet := dir.rotated(randf_range(-0.4, 0.4)) * randf_range(30.0, 110.0)
		_add_smoke(p + dir * randf_range(0, 10) + Vector2(randf_range(-4, 4), randf_range(-4, 4)),
			randf_range(6.0, 11.0), randf_range(5.0, 9.0), WIND * randf_range(0.6, 1.1) + Vector2(randf_range(-2, 2), randf_range(-2, 0)), jet)
	_feed_haze(p + dir * 30.0, 5.0)
	flash(p + dir * 14.0, 80.0, 0.4, 0.22)


func add_canister(p: Vector2, dir: Vector2, cone: float, reach: float) -> void:
	## Kartacz = strzelba wielkości działa: szeroki jęzor ognia, kilkadziesiąt kul lecących wachlarzem,
	## pas wzbitej ziemi tam, gdzie spadają, i dym rozlany na cały stożek.
	add_cannon_smoke(p, dir)
	if Regiment.battle != null and Regiment.battle.cam != null:
		Regiment.battle.cam.shake(p, 3.2)
	# kartacz: płomień krótszy i szerszy niż przy kuli (ładunek rozchodzi się od razu za wylotem)
	blazes[blazes.size() - 1][3] = 1.05
	blazes[blazes.size() - 1][4] = 1.3
	var base := dir.angle()
	for k in 46:
		# gęściej w osi, rzadziej na skrajach - jak rozrzut śrutu
		var a := base + (randf() + randf() - 1.0) * cone * 1.15
		var d := reach * randf_range(0.55, 1.08)
		var to := p + Vector2.from_angle(a) * d
		pellets.append([p + Vector2.from_angle(a) * randf_range(0.0, 6.0), to, -randf() * 0.03, 0.2 + d / 1500.0])
		if k % 3 == 0:
			# kule ryją ziemię: fontanny kurzu w pasie upadku
			add_dust(to, randf_range(1.6, 2.8), randf_range(2.0, 3.6), Vector2.from_angle(a) * randf_range(10.0, 34.0), 0.6)
		if k % 9 == 0:
			_throw_earth(to, 2, 2, 0.3, Vector2.from_angle(a))
	for k in 14:
		var a2 := base + randf_range(-cone, cone) * 1.3
		_add_smoke(p + Vector2.from_angle(a2) * randf_range(4.0, 22.0), randf_range(5.0, 9.0), randf_range(4.5, 8.0),
			WIND * randf_range(0.6, 1.1), Vector2.from_angle(a2) * randf_range(60.0, 170.0))
	flash(p + dir * 30.0, 110.0, 0.4, 0.25)


func add_impact(p: Vector2) -> void:
	Net.record([2, p])
	## Kula odbija się / sunie po ziemi: kilka grud i źdźbeł trawy, niski obłok kurzu.
	_throw_earth(p, 4, 3, 0.45)
	for k in 2:
		add_dust(p + Vector2(randf_range(-3, 3), randf_range(-3, 3)), randf_range(3.5, 5.5), randf_range(3.2, 4.8),
			Vector2.from_angle(randf() * TAU) * randf_range(6.0, 18.0), 0.65)


static func ground_dust_col() -> Color:
	## Kolor kurzu dla bieżącego teatru: pył drogi / piasek / pył śnieżny.
	if float(Terrain.tv("snow")) > 0.5:
		return Color(0.93, 0.95, 0.99)
	if float(Terrain.tv("desert")) > 0.5:
		return (Terrain.tv("sand") as Color).lightened(0.12)
	var rc: Array = Terrain.tv("road")
	return (rc[1] as Color).lerp(Color(0.72, 0.66, 0.54), 0.35)


func add_dust(p: Vector2, life: float, radius: float, jet: Vector2, alpha := 0.5, col := Color(0, 0, 0, 0)) -> void:
	## Kłąb kurzu: jak dym (miękka tekstura, puchnie, odpływa z wiatrem), ale ciężki - nisko, wolniej i krócej.
	var c := col if col.a > 0.0 else ground_dust_col()
	c = c.lerp(c.darkened(0.15), randf() * 0.5)
	c.a = alpha
	if _dust_ring == null:
		return
	_dust_ring.put(p, jet, WIND * randf_range(0.3, 0.7) + Vector2(randf_range(-1.5, 1.5), randf_range(-1.0, 0.3)),
		c, _now, life, radius, _code(1))


func _throw_earth(p: Vector2, clods: int, blades: int, size: float, dir := Vector2.ZERO) -> void:
	## Grudy ziemi (kwadratowe piksele, z cieniem) i wyrwane kępki trawy (źdźbła wirujące w locie).
	var snow := float(Terrain.tv("snow")) > 0.5
	var desert := float(Terrain.tv("desert")) > 0.5
	var dirt: Color = Terrain.tv("dirt")
	var gc: Array = Terrain.tv("grass")
	for k in clods:
		var a := randf() * TAU
		var v := Vector2.from_angle(a) * randf_range(20.0, 70.0) * (0.6 + size)
		if dir != Vector2.ZERO:
			v = (v + dir * randf_range(20.0, 60.0))
		var c := dirt.darkened(randf_range(0.0, 0.35))
		if snow and randf() < 0.6:
			c = Color(0.90, 0.92, 0.96).darkened(randf() * 0.1)
		debris.append([p, v, 0.0, randf_range(50.0, 120.0) * (0.6 + size), 0.0, randf_range(0.7, 1.6) * (0.7 + size * 0.6), c, 0, randf() * TAU])
	if desert:
		return
	for k in blades:
		var v2 := Vector2.from_angle(randf() * TAU) * randf_range(15.0, 55.0) * (0.6 + size)
		var g := (gc[randi() % gc.size()] as Color).lightened(randf_range(0.0, 0.25))
		if snow:
			g = Color(0.40, 0.42, 0.30)
		debris.append([p, v2, 0.0, randf_range(40.0, 100.0) * (0.6 + size), 0.0, randf_range(1.6, 2.8), g, 1, randf() * TAU])


func add_explosion(p: Vector2, size := 1.0) -> void:
	if Regiment.battle != null and Regiment.battle.cam != null:
		Regiment.battle.cam.shake(p, 3.0 * size)
	Net.record([3, p, size])
	## Wybuch przy uderzeniu kuli: błysk, kula ognia, fala uderzeniowa, grudy ziemi, kłęby dymu, lej.
	blasts.append([p, 0.0, size])
	_throw_earth(p, int(14 * size), int(9 * size), size)
	# słup kurzu i ziemi: kilka kłębów wyrzuconych na boki + gęsty środek, osiada powoli
	for k in int(4 + 5 * size):
		var jd := Vector2.from_angle(randf() * TAU) * randf_range(8.0, 34.0) * size
		add_dust(p + Vector2(randf_range(-3, 3), randf_range(-3, 3)) * size, randf_range(4.5, 8.0), randf_range(5.0, 8.5) * maxf(size, 0.8), jd, 0.75)
	for k in (5 if size > 0.9 else 0):
		var jet := Vector2.from_angle(randf() * TAU) * randf_range(10.0, 40.0) * size
		_add_smoke(p + Vector2(randf_range(-3, 3), randf_range(-3, 3)), randf_range(3.5, 6.0), randf_range(4.0, 7.0) * size,
			WIND * randf_range(0.6, 1.1) + Vector2(0, randf_range(-3.0, -1.0)), jet)
	if debris.size() > 900:
		debris = debris.slice(debris.size() - 900)
	flash(p, 70.0 * size, 0.45, 0.3)
	Regiment.battle.corpses.add_crater(p, size)


func _add_smoke(p: Vector2, life: float, radius: float, drift: Vector2, jet := Vector2.ZERO) -> void:
	if _smoke_ring != null:
		_smoke_ring.put(p, jet, drift, Color.WHITE, _now, life, radius, _code(0))


func flash(pos: Vector2, radius: float, strength: float, life := 0.15) -> void:
	## Krótka, ciepła łuna na ziemi (addytywna): błysk salwy, wystrzał działa, wybuch.
	if _glow_ring != null and strength > 0.0:
		_glow_ring.put(pos, Vector2.ZERO, Vector2.ZERO, Color(1.0, 0.74, 0.42), _now, life, radius, strength)


func _feed_glow(p: Vector2) -> void:
	## Pojedynczy strzał tylko dopisuje się do komórki; w update() każda komórka daje jedną łunę,
	## tym jaśniejszą, im więcej muszkietów w niej wypaliło (salwa nie prześwietla się do bieli).
	var key := Vector2i(floori(p.x / 40.0), floori(p.y / 40.0))
	var e: Array = _glow_acc.get(key, [])
	if e.is_empty():
		_glow_acc[key] = [1, p]
	else:
		e[0] += 1
		e[1] += p


func _feed_haze(p: Vector2, weight: float) -> void:
	## Mgła bitewna gęstnieje tam, gdzie się długo strzela: wystrzały zliczane w komórkach, co kilkanaście
	## (nie częściej niż co kilka sekund w jednej komórce) - nowy wielki, blady płat żyjący 30-90 s.
	var ps: Array = HAZE_PRESETS[haze_style]
	if float(ps[1]) <= 0.0 or _haze_ring == null:
		return
	var key := Vector2i(floori(p.x / HAZE_CELL), floori(p.y / HAZE_CELL))
	var e: Array = _haze_acc.get(key, [])
	if e.is_empty():
		e = [0.0, Vector2.ZERO, -1000.0]
		_haze_acc[key] = e
	e[0] += weight
	e[1] += p * weight
	if e[0] >= float(ps[2]) and _now - float(e[2]) >= float(ps[3]):
		var c: Vector2 = e[1] / e[0]
		var col: Color = ps[0]
		col = col.lerp(col.darkened(0.08), randf())
		col.a = float(ps[1]) * randf_range(0.8, 1.2)
		_haze_ring.put(c + Vector2(randf_range(-30, 30), randf_range(-30, 30)), Vector2.ZERO,
			WIND * randf_range(0.35, 0.7) + Vector2(randf_range(-0.6, 0.6), randf_range(-0.6, 0.6)),
			col, _now, randf_range(30.0, 90.0), randf_range(95.0, 140.0), _code(2))
		_haze_acc.erase(key)
		_haze_acc[key] = [0.0, Vector2.ZERO, _now]


func add_tree_hit(p: Vector2, dir: Vector2, fell: bool, leaf_col: Color) -> void:
	## Kula w drzewie: drzazgi wyrzucone w kierunku lotu (spadają z grawitacją) i opadające, kołyszące się liście.
	var d := dir.normalized()
	for k in (10 if fell else 6):
		var v := d.rotated(randf_range(-0.9, 0.9)) * randf_range(35.0, 95.0)
		var wood := Color(0.55, 0.40, 0.24) if randf() < 0.6 else Color(0.80, 0.68, 0.48)   # kora / jasne drewno
		debris.append([p + Vector2(randf_range(-2, 2), randf_range(-2, 2)), v, randf_range(6.0, 14.0), randf_range(40.0, 95.0), 0.0, randf_range(0.5, 0.9), wood])
	for k in (26 if fell else 12):
		var c := leaf_col.lerp(Color(0.62, 0.58, 0.22), randf() * 0.35)
		leaves.append([p + Vector2(randf_range(-7, 7), randf_range(-7, 7)), d.rotated(randf_range(-1.6, 1.6)) * randf_range(4.0, 16.0),
			randf_range(10.0, 22.0), 0.0, c, randf() * TAU])


func add_spark(p: Vector2) -> void:
	Net.record([4, p])
	sparks.append([p, 0.0])


func add_splash(p: Vector2) -> void:
	Net.record([5, p])
	splashes.append([p, 0.0])


func add_blood(p: Vector2, size := 1.0) -> void:
	Regiment.battle.corpses.add_blood(p, size)


func add_hit_blood(p: Vector2, fatal: bool, big := false) -> void:
	Net.record([6, p, fatal, big])
	## Trafienie: rozprysk kropli krwi + plama na ziemi (przy śmierci większa kałuża).
	var drops := randi_range(5, 9) if fatal else randi_range(2, 5)
	for k in drops:
		var v := Vector2.from_angle(randf() * TAU) * randf_range(12.0, 45.0)
		gore.append([p + Vector2(randf_range(-1, 1), randf_range(-1, 1)), v, 0.0, randf_range(0.5, 1.2)])
	if gore.size() > 1500:
		gore = gore.slice(gore.size() - 1500)
	var sz := (1.5 if big else 1.2) if fatal else 0.55
	if fatal or randf() < 0.6:
		add_blood(p + Vector2(randf_range(-2, 2), randf_range(-2, 2)), sz)
	if fatal:
		for k in 2:
			add_blood(p + Vector2.from_angle(randf() * TAU) * randf_range(3.0, 7.0), randf_range(0.3, 0.6))


func update(dt: float) -> void:
	## Starzenie efektów w miejscu (bez nowych tablic co krok symulacji); dym, kurz i mgła starzeją się same w shaderze.
	_now += dt
	if not _glow_acc.is_empty():
		for key in _glow_acc:
			var e: Array = _glow_acc[key]
			var n: int = e[0]
			flash(e[1] / float(n), 22.0 + 3.5 * minf(n, 8.0), minf(0.10 + 0.05 * n, 0.42), 0.13)
		_glow_acc.clear()
	_age(shots, 2, dt, SHOT_LIFE)
	_age(sparks, 1, dt, 0.25)
	var w := 0
	for g in gore:
		g[2] += dt
		if g[2] < GORE_LIFE:
			g[0] += g[1] * dt
			g[1] *= 0.86
			gore[w] = g
			w += 1
	gore.resize(w)
	_age(splashes, 1, dt, 1.2)
	_age(fires, 2, dt, FIRE_LIFE)
	_age(blazes, 2, dt, BLAZE_LIFE)
	w = 0
	for s in pellets:
		s[2] += dt
		if s[2] < s[3]:
			pellets[w] = s
			w += 1
	pellets.resize(w)
	w = 0
	for l in leaves:
		l[3] += dt
		if l[2] > 0.0:
			l[0] += (l[1] + Vector2(sin(l[3] * 5.0 + l[5]) * 7.0, 0.0)) * dt + WIND * dt   # kołysanie i wiatr
			l[1] *= 0.97
			l[2] = maxf(0.0, l[2] - dt * randf_range(6.0, 10.0))
		if l[3] < LEAF_LIFE:
			leaves[w] = l
			w += 1
	leaves.resize(w)
	_age(blasts, 1, dt, BLAST_LIFE)
	w = 0
	for d in debris:
		d[4] += dt
		if d[2] > 0.0 or d[3] > 0.0:
			d[0] += d[1] * dt
			d[3] -= GRAVITY * dt
			d[2] = maxf(0.0, d[2] + d[3] * dt)
			if d[2] <= 0.0:
				d[3] = 0.0
				d[1] *= 0.0
		if d.size() > 8 and d[2] > 0.0:
			d[8] += dt * 12.0   # źdźbło / gruda wiruje w locie
		if d[4] < 2.2:
			debris[w] = d
			w += 1
	debris.resize(w)


func _age(arr: Array, idx: int, dt: float, life: float) -> void:
	## Postarza wpisy i usuwa martwe, zagęszczając tablicę w miejscu (kolejność zachowana).
	var w := 0
	for s in arr:
		s[idx] += dt
		if s[idx] < life:
			arr[w] = s
			w += 1
	arr.resize(w)


func _draw() -> void:
	var _pt := Time.get_ticks_usec() if Battle.PROF else 0
	_draw_impl()
	if Battle.PROF:
		Battle.pf("d_effects", _pt)


func _draw_impl() -> void:
	# dym/kurz/mgła/łuny: tylko podanie nowych instancji i bieżącego czasu - resztę liczy GPU
	if _smoke_ring != null:
		_dust_ring.flush()
		_smoke_ring.flush()
		_haze_ring.flush()
		_glow_ring.flush()
		_puff_mat.set_shader_parameter("now", _now)
		_glow_mat.set_shader_parameter("now", _now)
	# reszta efektów: tylko to, co w kadrze (z zapasem na długość płomieni i rozrzut grud)
	var view := (get_viewport().get_canvas_transform().affine_inverse() * get_viewport_rect()).grow(90.0)
	for s in splashes:
		if not view.has_point(s[0]):
			continue
		var t: float = s[1] / 1.2
		draw_arc(s[0], 3.0 + t * 10.0, 0, TAU, 16, Color(0.85, 0.92, 1.0, 0.8 * (1.0 - t)), 0.8)
		draw_arc(s[0], 1.0 + t * 5.0, 0, TAU, 12, Color(0.85, 0.92, 1.0, 0.6 * (1.0 - t)), 0.6)
	for s in shots:
		var t: float = s[2] / SHOT_LIFE
		# realistycznie: krótki płomień z lufy + ledwo widoczna kulka w locie (bez "lasera" przez całe pole)
		var a: Vector2 = s[0]
		var e: Vector2 = s[1]
		var bp := a.lerp(e, t)
		if not view.has_point(a) and not view.has_point(bp):
			continue
		var dir := (e - a).normalized()
		var nrm := dir.orthogonal()
		if t < 0.35:
			var k := 1.0 - t / 0.35
			var tip := a + dir * (4.0 + 5.0 * k)
			if k > 0.03 and dir.is_finite() and dir.length_squared() > 0.5 and a.is_finite():   # zdegenerowany trójkąt psuje triangulację
				# trójkąt rysowany wprost (bez triangulacji - przy wąskim płomieniu potrafiła zawieść)
				var fc := Color(1.0, 0.75, 0.25, 0.85 * k)
				draw_primitive(PackedVector2Array([a + nrm * 1.3 * k, tip, a - nrm * 1.3 * k]), PackedColorArray([fc, fc, fc]), PackedVector2Array())
			draw_circle(a, 1.6 * k + 0.4, Color(1.0, 0.95, 0.75, 0.9 * k))
		draw_line(bp - dir * 5.0, bp, Color(0.85, 0.82, 0.72, 0.28 * (1.0 - t * 0.5)), 0.7)
	for s in blazes:
		# Płomień wylotowy czarnego prochu: jęzor ognia w osi lufy - biało-żółty rdzeń, pomarańczowa otoczka,
		# ciemnoczerwone, postrzępione brzegi. Wyskakuje w ułamku sekundy i gaśnie w dymie; nie jest kulą.
		var t: float = s[2] / BLAZE_LIFE
		var o: Vector2 = s[0]
		var d: Vector2 = s[1]
		if not d.is_finite() or d.length_squared() < 0.5 or not view.has_point(o):
			continue
		var nrm := d.orthogonal()
		var sz: float = s[3]
		var wide: float = s[4]
		var sd: float = s[5]
		var k := pow(1.0 - t, 1.3)
		var reach := (0.55 + 0.45 * minf(t / 0.22, 1.0)) * (0.85 + 0.3 * sd)   # wyskakuje, potem kurczy się
		# łuna: błysk rozświetla ziemię i dym wokół wylotu
		draw_circle(o + d * 9.0 * sz, 30.0 * sz * (0.6 + 0.4 * k), Color(1.0, 0.72, 0.32, 0.10 * k))
		draw_circle(o + d * 7.0 * sz, 18.0 * sz * (0.6 + 0.4 * k), Color(1.0, 0.82, 0.45, 0.16 * k))
		var layers := [
			[44.0, 4.0, Color(0.62, 0.16, 0.06, 0.45 * k)],
			[35.0, 2.9, Color(0.95, 0.42, 0.10, 0.70 * k)],
			[25.0, 1.9, Color(1.0, 0.74, 0.30, 0.85 * k)],
			[15.0, 1.0, Color(1.0, 0.97, 0.88, 0.95 * k)],
		]
		for li in layers.size():
			var ln: float = float(layers[li][0]) * sz * reach / sqrt(wide)
			var hw: float = float(layers[li][1]) * sz * wide * (0.75 + 0.25 * k)
			if ln < 3.0 or hw < 0.6:
				continue
			# kształt płomienia: wąski przy wylocie, najszerszy w 1/3, ostro zakończony; brzeg lekko postrzępiony
			var prof := [[0.0, 0.28], [0.14, 0.82], [0.36, 1.0], [0.62, 0.62], [0.84, 0.26], [1.0, 0.0]]
			var left := PackedVector2Array()
			var right := PackedVector2Array()
			for q in prof.size():
				var u: float = prof[q][0]
				var jag := 1.0 + 0.22 * sin(sd * 40.0 + q * 2.4 + li * 1.3)
				var w2: float = hw * float(prof[q][1]) * (jag if li < 2 else 1.0)
				var c := o + d * (ln * u)
				left.append(c + nrm * w2)
				if q > 0 and q < prof.size() - 1:
					right.append(c - nrm * w2)
			right.reverse()
			var pts := left
			pts.append_array(right)
			pts.append(o - nrm * hw * 0.28)
			draw_colored_polygon(pts, layers[li][2])
		# poświata przy samym wylocie i iskry niedopalonego prochu wzdłuż płomienia
		draw_circle(o + d * 1.5 * sz, 1.2 * sz * k, Color(1.0, 0.95, 0.8, 0.7 * k))
		for q in 14:
			var u2 := fposmod(sd * 7.0 + q * 0.37, 1.0)
			var sp := o + d * (8.0 + 34.0 * u2 + 70.0 * t * (0.5 + u2)) * sz + nrm * (fposmod(sd * 13.0 + q * 0.61, 1.0) - 0.5) * (9.0 + 26.0 * t) * wide * sz
			draw_circle(sp, 0.3 + 0.35 * fposmod(sd * 5.0 + q * 0.23, 1.0), Color(1.0, 0.62 + 0.3 * u2, 0.22, 0.85 * k))
	for s in pellets:
		# kul kartacza prawie nie widać w locie - tylko blade, krótkie smugi; widać za to, gdzie ryją ziemię
		if s[2] < 0.0:
			continue
		var t: float = s[2] / s[3]
		var a: Vector2 = s[0]
		var e: Vector2 = s[1]
		var head := a.lerp(e, t)
		if not view.has_point(head):
			continue
		var tail := a.lerp(e, maxf(0.0, t - 0.1))
		draw_line(tail, head, Color(0.88, 0.86, 0.80, 0.42 * (1.0 - t * 0.6)), 0.55)
	for g in gore:
		if not view.has_point(g[0]):
			continue
		var t: float = g[2] / GORE_LIFE
		draw_circle(g[0], g[3] * (1.0 - t * 0.4), Color(0.55, 0.02, 0.02, 0.9 * (1.0 - t)))
	for s in blasts:
		var t: float = s[1] / BLAST_LIFE
		var p: Vector2 = s[0]
		var sz: float = s[2]
		if not view.grow(60.0 * sz).has_point(p):
			continue
		# fala uderzeniowa
		draw_arc(p, (6.0 + 46.0 * sqrt(t)) * sz, 0, TAU, 32, Color(1.0, 0.95, 0.85, 0.5 * (1.0 - t)), 1.6 * (1.0 - t) + 0.4)
		# kula ognia: biały środek -> żółty -> pomarańczowy -> ciemnoczerwony, kurczy się i gaśnie
		if t < 0.6:
			var ft := t / 0.6
			var r := (7.0 + 9.0 * sqrt(ft)) * sz
			var fire := Color(1.0, 0.75, 0.25).lerp(Color(0.55, 0.12, 0.05), ft)
			fire.a = 0.85 * (1.0 - ft)
			var tex: ImageTexture = _puffs[0] if not _puffs.is_empty() else null
			if tex != null:
				draw_texture_rect(tex, Rect2(p - Vector2(r, r) * 1.3, Vector2(r, r) * 2.6), false, fire)
			else:
				draw_circle(p, r, fire)
			draw_circle(p, r * 0.55 * (1.0 - ft), Color(1.0, 0.95, 0.7, 0.9 * (1.0 - ft)))
		# pierwszy błysk
		if t < 0.15:
			draw_circle(p, 16.0 * sz * (1.0 - t / 0.15 * 0.6), Color(1.0, 1.0, 0.85, 0.75 * (1.0 - t / 0.15)))
	for d in debris:
		var pos: Vector2 = d[0]
		if not view.has_point(pos):
			continue
		var a := clampf((2.2 - d[4]) / 0.6, 0.0, 1.0)
		var z: float = d[2]
		var sz: float = d[5]
		if d.size() > 8 and d[7] == 1:
			# źdźbła trawy: krótka kreska obracająca się w locie; na ziemi leży
			var bd := Vector2.from_angle(d[8]) * sz * 0.5
			var bp := pos - Vector2(0, z * 0.5)
			if z > 0.5:
				draw_line(pos + Vector2(z * 0.25, z * 0.35) - bd, pos + Vector2(z * 0.25, z * 0.35) + bd, Color(0, 0, 0, 0.18 * a), 0.6)
			draw_line(bp - bd, bp + bd, Color(d[6], a), 0.7)
			draw_rect(Rect2(bp + bd - Vector2(0.4, 0.4), Vector2(0.8, 0.8)), Color((d[6] as Color).darkened(0.3), a))   # grudka korzeni
			continue
		if z > 0.5:
			draw_rect(Rect2(pos + Vector2(z * 0.25, z * 0.35) - Vector2(sz, sz) * 0.45, Vector2(sz, sz) * 0.9), Color(0, 0, 0, 0.25 * a))   # cień
		var q := pos - Vector2(0, z * 0.5)
		var w := sz * (1.0 + z * 0.006) * 1.5
		draw_rect(Rect2(q - Vector2(w, w) * 0.5, Vector2(w, w)), Color(d[6], a))
		draw_rect(Rect2(q - Vector2(w, w) * 0.5, Vector2(w * 0.5, w * 0.5)), Color((d[6] as Color).lightened(0.18), a))   # oświetlona krawędź
	for l in leaves:
		if not view.has_point(l[0]):
			continue
		var la := clampf((LEAF_LIFE - l[3]) / 0.6, 0.0, 1.0)
		var lz: float = l[2]
		var lp: Vector2 = l[0] - Vector2(0, lz * 0.5)
		var flip := absf(sin(l[3] * 9.0 + l[5]))   # liść obraca się w locie - migocze
		if lz > 0.5:
			draw_rect(Rect2(l[0] + Vector2(lz * 0.25, lz * 0.35), Vector2(0.9, 0.6)), Color(0, 0, 0, 0.2 * la))
		draw_rect(Rect2(lp, Vector2(1.1, 0.4 + 0.6 * flip)), Color((l[4] as Color) * (0.8 + 0.3 * flip), la))
	for fr in fires:
		# język ognia z lufy: jasny rdzeń i pomarańczowe kratki wzdłuż strzału, kilka iskier
		var fp: Vector2 = fr[0]
		if not view.has_point(fp):
			continue
		var ft: float = fr[2] / FIRE_LIFE
		var fa := 1.0 - ft
		var fd: Vector2 = fr[1]
		var fs := fd.orthogonal()
		draw_rect(Rect2(fp + fd * 0.6 - Vector2(0.9, 0.9), Vector2(1.8, 1.8)), Color(1.0, 0.97, 0.75, fa))
		for k in 5:
			var along := 1.6 + k * 1.15 * (1.0 + 0.4 * ft)
			var wob := sin(float(k) * 2.3 + float(fr[3]) * 9.0) * 0.5
			var sz := (1.5 - k * 0.22) * (1.0 - ft * 0.5)
			var fc := Color(1.0, 0.82, 0.30).lerp(Color(0.95, 0.30, 0.08), float(k) / 4.0)
			draw_rect(Rect2(fp + fd * along + fs * wob - Vector2(sz, sz) * 0.5, Vector2(sz, sz)), Color(fc, fa * (1.0 - k * 0.12)))
		for k in 3:
			var sp := fp + fd.rotated((float(k) - 1.0) * 0.5 + float(fr[3])) * (3.0 + ft * 6.0 + k)
			draw_rect(Rect2(sp, Vector2(0.5, 0.5)), Color(1.0, 0.75, 0.3, fa))
	for s in sparks:
		var p: Vector2 = s[0]
		if not view.has_point(p):
			continue
		var t: float = s[1] / 0.25
		var c := Color(1, 1, 0.85, 1.0 - t)
		draw_line(p + Vector2(-2, -2), p + Vector2(2, 2), c, 0.6)
		draw_line(p + Vector2(-2, 2), p + Vector2(2, -2), c, 0.6)
	# kule armatnie
	for b in Regiment.battle.balls:
		var p: Vector2 = b["pos"]
		var lift: float = b["lift"]
		draw_circle(p + Vector2(2, 3), 2.2, Color(0, 0, 0, 0.35))
		draw_circle(p - Vector2(0, lift), 2.4, Color(0.12, 0.12, 0.12))


# ------------------------------------------------------------------ test wyglądu dymu (-- --autotest --shots --smokeshot)

var _ss_t := 0.0
var _ss_shots := {}


var _gpu_acc := 0.0
var _gpu_n := 0
var _gpu_t := 0.0


func _process(delta: float) -> void:
	if OS.get_cmdline_user_args().has("--gputime"):
		# pomiar czasu GPU klatki (średnia co sekundę) - porównania wydajności shaderów
		_gpu_acc += RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid())
		_gpu_n += 1
		_gpu_t += delta
		if _gpu_t >= 1.0:
			print("gputime %.2f ms (%d frames)" % [_gpu_acc / maxf(_gpu_n, 1), _gpu_n])
			_gpu_acc = 0.0
			_gpu_n = 0
			_gpu_t = 0.0
		return
	_smokeshot(delta)


func _smokeshot(delta: float) -> void:
	## Test: dwie linie piechoty strzelające salwami i bateria przez ~50 s w środku mapy; zrzuty świeżego dymu
	## i narastającej mgły bitewnej (smoke_<s>.png). Wariant mgły: --hazevar 0..3.
	var b := Regiment.battle
	if b == null or b.cam == null:
		return
	for r in b.regiments:
		r.visible = false
	_ss_t += minf(delta, 0.1)
	var c: Vector2 = b.map_size * 0.5
	b.cam.position = c
	b.cam.set_zoom_instant(1.3)
	var t := _ss_t
	# salwa co 2,5 s, na przemian dwie linie (po 60 muszkietów), działo co 3 s
	var vol := int(t / 2.5)
	if t > 1.0 and t < 48.0 and not _ss_shots.has("v%d" % vol):
		_ss_shots["v%d" % vol] = true
		var y := -90.0 if vol % 2 == 0 else -60.0
		for k in 60:
			var from := c + Vector2(-260.0 + k * 6.0 + randf_range(-1, 1), y + 140.0 + randf_range(-2, 2))
			add_shot(from, from + Vector2(randf_range(-20, 20), -400.0))
	var gun := int(t / 3.0)
	if t > 1.5 and t < 48.0 and not _ss_shots.has("g%d" % gun):
		_ss_shots["g%d" % gun] = true
		add_cannon_smoke(c + Vector2(180.0, 60.0), Vector2(0.2, -1.0).normalized())
	for ts in [3.0, 3.6, 12.0, 30.0, 47.0, 60.0]:
		if t >= ts and t - delta < ts:
			get_viewport().get_texture().get_image().save_png("user://smoke_%d.png" % int(ts * 10.0))
			print("smokeshot ", ts, " haze=", _haze_ring.count, " smoke=", _smoke_ring.count, " glow=", _glow_ring.count)
