class_name FogOfWar
extends Node2D
## Mgła wojny: wrogie pułki widać tylko wtedy, gdy dostrzega je któryś z pułków gracza (albo jego miasto).
## Teren jest odkryty cały, ale to, czego wojska gracza teraz nie widzą, jest lekko przyciemnione.
## Liczone lokalnie, tylko do rysowania - symulacja i AI się nie zmieniają (w grze sieciowej każdy gracz
## ma własną mgłę, bo u każdego jego strona to drużyna 0).
##
## Zasięg wzroku: piechota SIGHT_INF, jazda dalej, oficerowie na koniach w każdym pułku - wzgórze dodaje,
## las ukrywa: pułk stojący w lesie widać z dużo mniejszej odległości, chyba że właśnie strzelał (dym).

const SIGHT_INF := 1300.0
const SIGHT_CAV := 1650.0
const SIGHT_ART := 1350.0
const SIGHT_CITY := 1000.0
const SIGHT_VILLAGE := 700.0
const HILL_BONUS := 2400.0      # za każdą jednostkę wysokości ponad równinę (0.5)
const HILL_MAX := 700.0
const FOREST_OBS := 0.8         # obserwator w lesie widzi gorzej
const FOREST_HIDE := 0.5        # pułk w lesie widać z połowy odległości
const ALWAYS_SEEN := 320.0      # tak blisko widać każdego
const SMOKE_TIME := 4.0         # tyle sekund po salwie dym zdradza pułk nawet w lesie
const MEMORY := 1.2             # pułk znika dopiero po tylu sekundach od utraty z oczu (bez migania na granicy)
const SOFT := 260.0             # miękki brzeg przyciemnienia
const DARK := 0.42              # krycie przyciemnienia poza wzrokiem
const INTERVAL := 0.25

var battle
var cell := 100.0
var gw := 0
var gh := 0
var _vis := PackedFloat32Array()
var _img: Image
var _tex: ImageTexture
var _acc := 0.0
var _seen_t := {}               # pułk -> czas (sim) ostatniego dostrzeżenia
var _col := Color(0.05, 0.06, 0.08)


static func enabled_for(b) -> bool:
	## Czy w tej bitwie mgła działa: wybór z menu, poza samouczkiem, ujęciem filmowym i serwerem bez ekranu.
	## Testy automatyczne mają ją wyłączoną (zrzuty ekranu wrogów), chyba że dostaną -- --fog.
	if not Battle.fog_of_war or b.tutorial != null or b._cinematic or Net.dedicated_args:
		return false
	if b._autotest and not OS.get_cmdline_user_args().has("--fog"):
		return false
	return true


func setup(b) -> void:
	battle = b
	z_index = 3   # nad dymem (2) i koronami drzew (1), pod mgłą krawędzi mapy (50)
	cell = maxf(100.0, battle.map_size.x / 150.0)
	gw = int(ceil(battle.map_size.x / cell))
	gh = int(ceil(battle.map_size.y / cell))
	_vis.resize(gw * gh)
	_img = Image.create(gw, gh, false, Image.FORMAT_LA8)
	_img.fill(Color(0, 0, 0, 0))
	_tex = ImageTexture.create_from_image(_img)
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	if float(Terrain.tv("snow")) > 0.5:
		_col = Color(0.16, 0.18, 0.24)
	_acc = INTERVAL   # pierwsze przeliczenie od razu


func active() -> bool:
	return battle != null and enabled_for(battle)


func _process(delta: float) -> void:
	if battle == null:
		return
	if not active():
		visible = false
		for r in battle.regiments:
			r.spotted = true
		return
	visible = true
	_acc += delta
	if _acc >= INTERVAL:
		_acc = 0.0
		_update()


static func sight_of(r) -> float:
	var s: float = SIGHT_CAV if r.kind == "cav" else (SIGHT_ART if r.kind == "art" else SIGHT_INF)
	var t: Terrain = r.battle.terrain
	var c: Vector2 = r.center
	s += clampf((t.height_at(c) - 0.5) * HILL_BONUS, -200.0, HILL_MAX)
	if t.is_forest(c):
		s *= FOREST_OBS
	return s


func _update() -> void:
	# --- obserwatorzy: pułki gracza i jego osady
	var obs_p := PackedVector2Array()
	var obs_r := PackedFloat32Array()
	for r in battle.regiments:
		if r.team == 0 and not r.dead and not r.s_pos.is_empty():
			obs_p.append(r.centroid())
			obs_r.append(sight_of(r))
	for s in battle.settlements:
		if s.faction == 0:
			obs_p.append(s.position)
			obs_r.append(SIGHT_CITY if s.is_city else SIGHT_VILLAGE)
	# --- które wrogie pułki widać
	var now: float = battle.sim_time
	var t: Terrain = battle.terrain
	for e in battle.regiments:
		if e.team == 0:
			e.spotted = true
			continue
		if e.dead or e.s_pos.is_empty():
			continue
		var ep: Vector2 = e.centroid()
		var hide := 1.0
		if t.is_forest(ep) and now - e.last_fire_time > SMOKE_TIME:
			hide = FOREST_HIDE
		var seen := false
		for i in obs_p.size():
			var d := obs_p[i].distance_to(ep)
			if d < ALWAYS_SEEN or d < obs_r[i] * hide:
				seen = true
				break
		if seen:
			_seen_t[e] = now
		e.spotted = seen or now - float(_seen_t.get(e, -100.0)) < MEMORY
	# --- przyciemnienie terenu poza zasięgiem wzroku
	_vis.fill(0.0)
	for i in obs_p.size():
		var p := obs_p[i]
		var rad := obs_r[i]
		var x0 := maxi(0, int((p.x - rad) / cell))
		var x1 := mini(gw - 1, int((p.x + rad) / cell))
		var y0 := maxi(0, int((p.y - rad) / cell))
		var y1 := mini(gh - 1, int((p.y + rad) / cell))
		var inner := rad - SOFT
		for y in range(y0, y1 + 1):
			var cy := (y + 0.5) * cell - p.y
			var row := y * gw
			for x in range(x0, x1 + 1):
				var cx := (x + 0.5) * cell - p.x
				var d := sqrt(cx * cx + cy * cy)
				if d >= rad:
					continue
				var v := 1.0 if d <= inner else (rad - d) / SOFT
				if v > _vis[row + x]:
					_vis[row + x] = v
	var data := PackedByteArray()
	data.resize(gw * gh * 2)
	for k in gw * gh:
		data[k * 2] = 255   # jasność 1: barwę daje modulacja w _draw
		data[k * 2 + 1] = int((1.0 - _vis[k]) * 255.0)
	_img.set_data(gw, gh, false, Image.FORMAT_LA8, data)
	_tex.update(_img)
	queue_redraw()


func _draw() -> void:
	if _tex == null:
		return
	var a := DARK * (0.6 if Terrain.paper > 0.5 else 1.0)   # na mapie sztabowej (oddalenie) delikatniej
	draw_texture_rect(_tex, Rect2(Vector2.ZERO, Vector2(gw, gh) * cell), false, Color(_col, a))
