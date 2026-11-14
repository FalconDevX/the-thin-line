class_name MapLandform
extends RefCounted
## Rzeźba terenu i regiony geograficzne pola bitwy.
##
## Mapa wysokości (0..1) składa się z trzech pasm szumu z zawirowaniem dziedziny: wielkie formy (garby i niecki),
## pagórki i doliny, drobne fałdy - plus łagodne grzbiety. Jeziora leżą w zagłębieniach, góry z układu mapy
## podnoszą teren, a rzeki żłobią doliny. Z tej samej mapy korzystają: cieniowanie w shaderze, koszt dróg
## (drogi omijają strome stoki), lasy (chętniej na stokach i wzgórzach) i pola (na płaskim).
## Regiony to dwie maski o bardzo niskiej częstotliwości: "puszcza" (kraina leśna) i "rola" (kraina rolnicza).

const HCELL := 32.0          # oczko siatki wysokości (jednostki świata)

var size := Vector2.ZERO
var hw := 0
var hh := 0
var height := PackedFloat32Array()
var _carve := PackedFloat32Array()
var _wood: FastNoiseLite
var _agri: FastNoiseLite
var _dir: FastNoiseLite


static func _mk(freq: float, octaves: int, warp_amp := 0.0, warp_freq := 0.0) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.seed = randi()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = freq
	n.fractal_octaves = octaves
	if warp_amp > 0.0:
		n.domain_warp_enabled = true
		n.domain_warp_type = FastNoiseLite.DOMAIN_WARP_SIMPLEX
		n.domain_warp_amplitude = warp_amp
		n.domain_warp_frequency = warp_freq
		n.domain_warp_fractal_octaves = 2
	return n


func build(map_size: Vector2, cfg: MapGenConfig, t: Terrain) -> void:
	size = map_size
	hw = ceili(map_size.x / HCELL) + 1
	hh = ceili(map_size.y / HCELL) + 1
	height.resize(hw * hh)
	var rough := cfg.terrain_roughness
	var low := _mk(0.00034, 2, 520.0, 0.0005)             # garby i niecki na ćwierć mapy
	var mid := _mk(0.0011 * rough, 3, 180.0, 0.0016)      # pagórki i doliny
	var fine := _mk(0.0052 * rough, 2)                    # drobne fałdy
	var ridge := _mk(0.00042, 2, 400.0, 0.0006)           # łagodne, wydłużone grzbiety
	ridge.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	_wood = _mk(0.00030, 2, 480.0, 0.0007)
	_agri = _mk(0.00036, 2, 420.0, 0.0006)
	_dir = _mk(0.00022, 1)
	var hill := cfg.hill_intensity
	var lake_t := Terrain.LAKE_T
	var mount_t := Terrain.MOUNT_T
	for y in hh:
		for x in hw:
			var px := x * HCELL
			var py := y * HCELL
			var v := 0.5 + hill * (0.34 * low.get_noise_2d(px, py) + 0.15 * mid.get_noise_2d(px, py)
				+ 0.03 * rough * fine.get_noise_2d(px, py) + 0.10 * (ridge.get_noise_2d(px, py) - 0.2))
			var ci := t._ci(Vector2(px, py))
			var lk := smoothstep(lake_t - 0.14, lake_t, t.lake_d[ci] / 255.0)
			v -= 0.11 * lk                                  # jeziora w zagłębieniach
			var mt := smoothstep(mount_t - 0.16, mount_t + 0.10, t.mount_d[ci] / 255.0)
			v += 0.24 * mt                                  # góry z układu mapy
			height[y * hw + x] = v
	_carve.resize(hw * hh)
	_carve.fill(0.0)


func carve_valley(pts: PackedVector2Array, radius: float) -> void:
	## Dolina wzdłuż rzeki: zapamiętuje, jak mocno obniżyć teren (największa wartość z nakładających się odcinków).
	var rc := int(radius / HCELL) + 1
	for k in range(0, pts.size(), 2):
		var cx := int(pts[k].x / HCELL)
		var cy := int(pts[k].y / HCELL)
		for y in range(maxi(0, cy - rc), mini(hh, cy + rc + 1)):
			for x in range(maxi(0, cx - rc), mini(hw, cx + rc + 1)):
				var d := Vector2(x * HCELL, y * HCELL).distance_to(pts[k]) / radius
				if d < 1.0:
					var f := 1.0 - d * d * (3.0 - 2.0 * d)
					var i := y * hw + x
					if f > _carve[i]:
						_carve[i] = f


func finish(cfg: MapGenConfig) -> void:
	## Nakłada doliny rzek i sprowadza wysokości do 0..1.
	for i in height.size():
		var v := height[i] - 0.16 * cfg.hill_intensity * _carve[i]
		height[i] = clampf(v, 0.0, 1.0)
	_carve = PackedFloat32Array()


func carve_now(pts: PackedVector2Array, radius: float, depth: float) -> void:
	## Wąska dolinka wzdłuż gotowej linii (strumień): obniża teren od razu, każdą komórkę najwyżej raz.
	var done := {}
	var rc := int(radius / HCELL) + 1
	for k in pts.size():
		var cx := int(pts[k].x / HCELL)
		var cy := int(pts[k].y / HCELL)
		for y in range(maxi(0, cy - rc), mini(hh, cy + rc + 1)):
			for x in range(maxi(0, cx - rc), mini(hw, cx + rc + 1)):
				var d := Vector2(x * HCELL, y * HCELL).distance_to(pts[k]) / radius
				if d < 1.0:
					var i := y * hw + x
					var f := 1.0 - d * d * (3.0 - 2.0 * d)
					if f > float(done.get(i, 0.0)):
						height[i] = maxf(0.0, height[i] - depth * (f - float(done.get(i, 0.0))))
						done[i] = f


func height_at(p: Vector2) -> float:
	var fx := clampf(p.x / HCELL, 0.0, hw - 1.001)
	var fy := clampf(p.y / HCELL, 0.0, hh - 1.001)
	var x := int(fx)
	var y := int(fy)
	var tx := fx - x
	var ty := fy - y
	var i := y * hw + x
	return lerpf(lerpf(height[i], height[i + 1], tx), lerpf(height[i + hw], height[i + hw + 1], tx), ty)


func grad_at(p: Vector2) -> Vector2:
	## Gradient wysokości na 100 jednostek świata (wektor wskazuje pod górę).
	var e := HCELL
	return Vector2(height_at(p + Vector2(e, 0)) - height_at(p - Vector2(e, 0)),
		height_at(p + Vector2(0, e)) - height_at(p - Vector2(0, e))) * (50.0 / e)


func slope_at(p: Vector2) -> float:
	## Stromość 0..1 (1 = najbardziej strome stoki, jakie ta mapa ma poza skałami).
	return clampf(grad_at(p).length() / 0.11, 0.0, 1.0)


func wood_bias(p: Vector2) -> float:
	## -1..1: kraina leśna (dodatnie) albo bezleśna (ujemne).
	return clampf(_wood.get_noise_2d(p.x, p.y) * 1.8, -1.0, 1.0)


func agri_at(p: Vector2) -> float:
	## 0..1: kraina rolnicza - płaskie, niezbyt mokre ziemie w "dobrym" regionie.
	var region := smoothstep(-0.28, 0.22, _agri.get_noise_2d(p.x, p.y))
	var flat := 1.0 - smoothstep(0.35, 0.85, slope_at(p))
	var h := height_at(p)
	var dry_enough := smoothstep(0.18, 0.30, h)
	var not_summit := 1.0 - smoothstep(0.74, 0.90, h)
	return region * flat * dry_enough * not_summit


func furrow_angle(p: Vector2) -> float:
	## Kierunek zagonów z dala od wsi i dróg: po warstwicy na stokach, na płaskim według łagodnie
	## zmieniającego się "zwyczaju okolicy" - sąsiednie pola mają więc podobny układ.
	var g := grad_at(p)
	var base := _dir.get_noise_2d(p.x, p.y) * PI
	if g.length() > 0.02:
		return lerp_angle(base, g.orthogonal().angle(), clampf(g.length() / 0.07, 0.0, 0.85))
	return base


func texture() -> ImageTexture:
	var img := Image.create_from_data(hw, hh, false, Image.FORMAT_RF, height.to_byte_array())
	return ImageTexture.create_from_image(img)
