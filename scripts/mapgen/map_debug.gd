class_name MapDebugView
extends Node2D
## Podgląd warstw generatora mapy (narzędzie deweloperskie, poza zwykłym renderem gry).
## F9 przełącza kolejne warstwy, Shift+F9 wyłącza. Z linii poleceń: `-- --debuglayer N`.
## Każda warstwa to obraz danych rozciągnięty na całą mapę; sieć (rzeki, strumienie, drogi wg klas, osady,
## mosty, brody) jest dorysowywana liniami na każdej z nich.

const LAYERS := ["off", "height", "regions (red = woodland, green = farmland)", "forest density", "farmland",
	"wetness (blue = water, teal = wetland)", "network only"]

var terrain: Terrain
var layer := 0
var _sprite: Sprite2D
var _cache := {}


func _ready() -> void:
	z_index = 50
	_sprite = Sprite2D.new()
	_sprite.centered = false
	_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	add_child(_sprite)
	_sprite.show_behind_parent = true
	var args := OS.get_cmdline_user_args()
	var i := args.find("--debuglayer")
	if i >= 0 and i + 1 < args.size():
		set_layer(int(args[i + 1]))
	else:
		set_layer(0)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F9:
		set_layer(0 if event.shift_pressed else (layer + 1) % LAYERS.size())


func set_layer(n: int) -> void:
	layer = clampi(n, 0, LAYERS.size() - 1)
	visible = layer != 0
	if layer == 0:
		return
	print("map debug layer %d: %s" % [layer, LAYERS[layer]])
	if not _cache.has(layer):
		_cache[layer] = ImageTexture.create_from_image(_build(layer))
	_sprite.texture = _cache[layer]
	_sprite.scale = terrain.map_size / Vector2(_sprite.texture.get_size())
	queue_redraw()


func _build(n: int) -> Image:
	var land := terrain.land
	var iw := land.hw - 1
	var ih := land.hh - 1
	var img := Image.create(iw, ih, false, Image.FORMAT_RGBA8)
	for y in ih:
		for x in iw:
			var p := Vector2((x + 0.5) * MapLandform.HCELL, (y + 0.5) * MapLandform.HCELL)
			var c := Color(0.08, 0.08, 0.08, 0.86)
			match n:
				1:
					var hv := land.height_at(p)
					# hipsometria: niziny zielone, wyżyny brunatne, z warstwicami co 0.05
					c = Color(0.25, 0.45, 0.25).lerp(Color(0.80, 0.72, 0.45), smoothstep(0.3, 0.6, hv)).lerp(Color(0.55, 0.36, 0.25), smoothstep(0.6, 0.9, hv))
					if fmod(hv, 0.05) < 0.004:
						c = c.darkened(0.45)
				2:
					c = Color(clampf(land.wood_bias(p) * 0.5 + 0.5, 0.0, 1.0), land.agri_at(p), 0.15)
				3:
					var f := terrain.forest_d[terrain._ci(p)] / 255.0
					c = Color(0.1, f, 0.1)
					if f > terrain.forest_t:
						c = Color(0.75, 1.0, 0.45)
				4:
					var fa := terrain.farm_at(p)
					c = Color(fa, fa * 0.85, 0.2)
				5:
					var cell := terrain.cell_at(p)
					var sw := terrain.swamp_d[terrain._ci(p)] / 255.0
					c = Color(0.1, 0.15 + sw * 0.35, 0.15 + sw * 0.35)
					if cell == Terrain.WATER:
						c = Color(0.15, 0.35, 0.95)
					elif cell == Terrain.FORD:
						c = Color(0.45, 0.70, 1.0)
					elif cell == Terrain.SWAMP:
						c = Color(0.15, 0.85, 0.75)
			c.a = 0.9
			img.set_pixel(x, y, c)
	return img


func _draw() -> void:
	if layer == 0:
		return
	var cam := get_viewport().get_camera_2d()
	var u := 1.0 / (cam.zoom.x if cam else 1.0)      # 1 piksel ekranu w jednostkach świata
	for r in terrain.rivers:
		draw_polyline(r[0], Color(0.2, 0.5, 1.0), 4.0 * u)
	for s in terrain.streams:
		draw_polyline(s[0], Color(0.5, 0.8, 1.0) if s[2] else Color(0.5, 1.0, 0.8), 2.0 * u)
	var road_cols := [Color(1.0, 0.25, 0.2), Color(1.0, 0.75, 0.2), Color(0.95, 0.95, 0.6)]
	for i in terrain.roads.size():
		var cls: int = terrain.road_class[i] if i < terrain.road_class.size() else 1
		draw_polyline(terrain.roads[i], road_cols[cls], [3.0, 2.0, 1.2][cls] * u)
	for b in terrain.bridges:
		draw_circle(b[0], 6.0 * u, Color(1, 1, 1))
	for f in terrain.fords:
		draw_arc(f[0], 9.0 * u, 0, TAU, 16, Color(0.6, 0.9, 1.0), 1.5 * u)
	for s in terrain.sites:
		draw_rect(Rect2((s[0] as Vector2) - Vector2(6, 6) * u * (1.5 if s[1] else 1.0), Vector2(12, 12) * u * (1.5 if s[1] else 1.0)), Color(1, 1, 1) if s[1] else Color(0.9, 0.9, 0.9), false, 2.0 * u)
	var font := ThemeDB.fallback_font
	draw_string(font, Vector2(560, 700), "LAYER %d: %s   (seed %d)" % [layer, LAYERS[layer], Terrain.map_seed], HORIZONTAL_ALIGNMENT_LEFT, -1, int(16 * u), Color(1, 1, 1))


func _process(_dt: float) -> void:
	if layer != 0:
		queue_redraw()
