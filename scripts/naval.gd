extends Node2D
## Bitwa morska (osobny tryb): dwie eskadry żaglowców na otwartym morzu. Wiatr decyduje o prędkości i kursach,
## okręty strzelają salwami burtowymi (kule / łańcuchy / kartacze), tracą kadłub, żagle i załogę, toną albo
## opuszczają banderę. Sterowanie jak w bitwie lądowej: LPM zaznacza, PPM wydaje rozkazy.

const Ship := preload("res://scripts/naval_ship.gd")

const FLEETS := [
	[["first", "Impérial"], ["third", "Redoutable"], ["third", "Algésiras"], ["frigate", "Hermione"], ["frigate", "Cornélie"], ["brig", "Furet"]],
	[["first", "Victory"], ["third", "Bellerophon"], ["third", "Mars"], ["frigate", "Euryalus"], ["frigate", "Sirius"], ["brig", "Pickle"]],
]
const NATION := ["France", "Britain"]
const TEAM_COL := [Color(0.25, 0.42, 0.85), Color(0.82, 0.2, 0.16)]
# barwy kadłubów z epoki: czarne burty z pasami wzdłuż pokładów działowych
const STRIPES := [
	[Color(0.66, 0.2, 0.14), Color(0.86, 0.7, 0.32), Color(0.9, 0.86, 0.74), Color(0.66, 0.2, 0.14), Color(0.86, 0.7, 0.32), Color(0.2, 0.36, 0.3)],
	[Color(0.88, 0.68, 0.24), Color(0.88, 0.68, 0.24), Color(0.92, 0.8, 0.5), Color(0.88, 0.68, 0.24), Color(0.92, 0.8, 0.5), Color(0.88, 0.68, 0.24)],
]
const CARRIAGE := [Color(0.56, 0.15, 0.11), Color(0.72, 0.54, 0.2)]
const BALL_SPEED := 950.0
const FX := 2.2   # skala efektów (dym, błyski, bryzgi) do wielkości okrętów
const GOLD := Color(0.84, 0.69, 0.38)
const CREAM := Color(0.95, 0.92, 0.82)
const DIM := Color(0.64, 0.62, 0.57)
const BG := Color(0.07, 0.075, 0.09, 0.94)
const TOP_H := 44.0
const HELP := "LMB select  -  RMB sail / attack  -  RMB drag: line of battle  -  Z sails  -  1 2 3 shot  -  Q / E fire port / starboard  -  F hold fire  -  H halt  -  Space pause  -  + / - speed  -  Esc menu"

var sea_size := Vector2(16000, 10000)
var wind_angle := PI * 0.5      # kierunek, W KTÓRYM wieje wiatr
var wind_force := 1.0
var sim_time := 0.0
var time_scale := 1.0
var paused := false
var ships: Array = []
var selected: Array = []
var cam: BattleCamera
var result := ""
var stats := [{"sunk": 0, "struck": 0}, {"sunk": 0, "struck": 0}]

var _sea: ColorRect
var _water: Node2D
var _fx: Node2D
var _hud: Control
var _font: Font
var _font_title: Font
var _balls: Array = []      # [pos, dir, przebyta droga, zasięg, strzelec, rodzaj, siła, okręty "przestrzelone"]
var _smoke: Array = []      # [pos, vel, wiek, życie, rozmiar, krycie]
var _splash: Array = []     # [pos, wiek, skala]
var _flash: Array = []      # [pos, dir, wiek]
var _chips: Array = []      # [pos, vel, wiek]
var _msgs: Array = []       # [tekst, czas, kolor]
var _cards: Array = []      # [Rect2, okręt]
var _lmb := false
var _lmb_start := Vector2.ZERO
var _box := false
var _rmb := false
var _rmb_start := Vector2.ZERO
var _rmb_now := Vector2.ZERO
var _snd: Array[AudioStreamPlayer] = []
var _snd_i := 0
var _snd_last := 0.0
var _cannon_wav: Array = []
var _impact_wav: Array = []
var _quiet := false
var _test := false


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	_test = args.has("--navalshot")
	_quiet = args.has("--autotest") or _test
	GameSettings.ensure_loaded()
	_font = load("res://assets/fonts/EBGaramond.ttf")
	_font_title = load("res://assets/fonts/Cinzel.ttf")
	wind_angle = PI * 0.5 + randf_range(-0.45, 0.45)
	wind_force = randf_range(0.85, 1.1)
	# morze
	_sea = ColorRect.new()
	var margin := Vector2(5000, 5000)
	_sea.position = -margin
	_sea.size = sea_size + margin * 2.0
	_sea.z_index = -10
	_sea.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/sea.gdshader")
	mat.set_shader_parameter("world_size", _sea.size)
	mat.set_shader_parameter("world_origin", _sea.position)
	_sea.material = mat
	add_child(_sea)
	_water = Node2D.new()
	_water.z_index = -5
	_water.draw.connect(_draw_water)
	add_child(_water)
	# eskadry: dwie linie naprzeciw siebie, wiatr z boku (obie strony idą półwiatrem)
	for team in 2:
		var fleet: Array = FLEETS[team]
		for i in fleet.size():
			var s: Ship = Ship.new()
			s.setup(self, team, fleet[i][0], fleet[i][1], {"stripe": STRIPES[team][i % 6], "carriage": CARRIAGE[team]})
			s.position = Vector2(sea_size.x * 0.5 + (-2600.0 if team == 0 else 2600.0), sea_size.y * 0.5 + (i - (fleet.size() - 1) * 0.5) * 640.0)
			s.rotation = 0.0 if team == 0 else PI
			s.speed = 35.0
			s.ai = team == 1
			if team == 0:
				s.order_move(s.position + Vector2(1200, 0))
			ships.append(s)
			add_child(s)
	_fx = Node2D.new()
	_fx.z_index = 5
	_fx.draw.connect(_draw_fx)
	add_child(_fx)
	cam = BattleCamera.new()
	cam.map_size = sea_size
	cam.min_zoom = 0.07
	cam.position = sea_size * 0.5 - Vector2(1400, 0)
	add_child(cam)
	cam.make_current()
	cam.set_zoom_instant(0.2)
	var layer := CanvasLayer.new()
	add_child(layer)
	_hud = Control.new()
	_hud.set_anchors_preset(Control.PRESET_FULL_RECT)
	_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.draw.connect(_draw_hud)
	layer.add_child(_hud)
	if not _quiet:
		for i in 4:
			_cannon_wav.append(_wav("res://assets/sfx/cannon_%d.wav" % (i + 1)))
			_impact_wav.append(_wav("res://assets/sfx/impact_%d.wav" % (i + 1)))
		for i in 10:
			var p := AudioStreamPlayer.new()
			add_child(p)
			_snd.append(p)
		var mus := "res://assets/music/battle_crown_and_cannon.mp3"
		if ResourceLoader.exists(mus) and GameSettings.music > 0.01:
			var mp := AudioStreamPlayer.new()
			mp.stream = load(mus)
			mp.volume_db = -15.0 + linear_to_db(maxf(GameSettings.music, 0.001))
			add_child(mp)
			mp.play()
	message("Enemy squadron in sight - beat to quarters!", 0)


func _wav(path: String) -> AudioStream:
	var abs_path := ProjectSettings.globalize_path(path)
	if FileAccess.file_exists(abs_path):
		return AudioStreamWAV.load_from_file(abs_path)
	return load(path) if ResourceLoader.exists(path) else null


func wind_vec() -> Vector2:
	return Vector2.from_angle(wind_angle)


func flag_colors(team: int) -> Array:
	return [Color(0.12, 0.2, 0.55), Color(0.95, 0.95, 0.95), Color(0.8, 0.12, 0.1)] if team == 0 else [Color(0.8, 0.12, 0.1)]


func message(text: String, team := 0) -> void:
	_msgs.append([text, 0.0, CREAM if team == 0 else Color(1.0, 0.8, 0.7)])
	if _msgs.size() > 5:
		_msgs.pop_front()


func on_ship_lost(s: Node2D) -> void:
	stats[s.team]["sunk" if s.state == Ship.State.SINKING else "struck"] += 1
	s.selected = false
	selected.erase(s)


# ------------------------------------------------------------------ symulacja

func _process(delta: float) -> void:
	for m in _msgs:
		m[1] += delta
	while not _msgs.is_empty() and _msgs[0][1] > 7.0:
		_msgs.pop_front()
	(_sea.material as ShaderMaterial).set_shader_parameter("wind_dir", wind_vec())
	(_sea.material as ShaderMaterial).set_shader_parameter("wind_force", wind_force)
	(_sea.material as ShaderMaterial).set_shader_parameter("sea_time", sim_time)
	(_sea.material as ShaderMaterial).set_shader_parameter("px_size", clampf(1.2 / cam.zoom.x, 2.0, 14.0))
	if not paused:
		var left := delta * time_scale
		while left > 0.0001:
			var dt := minf(left, 0.05)
			left -= dt
			_step(dt)
	for s in ships:
		s.queue_redraw()
	_water.queue_redraw()
	_fx.queue_redraw()
	_hud.queue_redraw()
	if _test:
		_autotest(delta)


func _step(dt: float) -> void:
	sim_time += dt
	for s in ships:
		s.step(dt)
	# kule
	var i := 0
	while i < _balls.size():
		var b: Array = _balls[i]
		var move := BALL_SPEED * dt
		var steps := maxi(1, ceili(move / 24.0))
		var dead := false
		for k in steps:
			b[0] += b[1] * (move / steps)
			b[2] += move / steps
			if b[2] >= b[3]:
				add_splash(b[0], 1.0)
				dead = true
				break
			for s in ships:
				if s == b[4] or s.gone or s.state == Ship.State.SINKING or s.team == b[4].team or (b[7] as Array).has(s):
					continue
				if (s.position as Vector2).distance_squared_to(b[0]) > s.wlen * s.wlen * 0.36:
					continue
				var lp: Vector2 = s.to_local(b[0])
				if s.contains_local(lp):
					if randf() < clampf(1.15 - float(b[2]) / float(b[3]) * 0.75, 0.3, 0.95):
						s.take_hit(b[1], lp, b[5], b[6])
						_play(_impact_wav, b[0], 0.7)
						dead = true
					else:
						(b[7] as Array).append(s)   # górą, między masztami
					break
			if dead:
				break
		if dead:
			_balls.remove_at(i)
		else:
			i += 1
	# dym, bryzgi, błyski, drzazgi
	var wv := wind_vec() * 34.0 * wind_force
	for p in _smoke:
		p[0] += p[1] * dt
		p[1] = (p[1] as Vector2).lerp(wv, minf(1.0, 1.3 * dt))
		p[2] += dt
	_smoke = _smoke.filter(func(p: Array) -> bool: return p[2] < p[3])
	for p in _splash:
		p[1] += dt
	_splash = _splash.filter(func(p: Array) -> bool: return p[1] < 0.9)
	for p in _flash:
		p[2] += dt
	_flash = _flash.filter(func(p: Array) -> bool: return p[2] < 0.12)
	for p in _chips:
		p[0] += p[1] * dt
		p[2] += dt
	_chips = _chips.filter(func(p: Array) -> bool: return p[2] < 0.6)
	# wynik
	if result == "":
		var alive := [0, 0]
		for s in ships:
			if s.alive():
				alive[s.team] += 1
		if alive[1] == 0:
			result = "VICTORY"
		elif alive[0] == 0:
			result = "DEFEAT"


func spawn_ball(owner_ship: Node2D, pos: Vector2, ang: float, kind: int, power: float) -> void:
	var dir := Vector2.from_angle(ang)
	_balls.append([pos, dir, 0.0, float(Ship.AMMO_RANGE[kind]) * randf_range(0.9, 1.12), owner_ship, kind, power, []])
	_flash.append([pos, dir, 0.0])
	for q in 2:
		add_smoke(pos + dir * randf_range(4.0, 22.0), dir * randf_range(40.0, 120.0) + owner_ship.forward() * owner_ship.speed * 0.5, randf_range(13.0, 22.0), randf_range(5.0, 9.0), 0.5)
	_play(_cannon_wav, pos, 1.0)
	cam.shake(pos, 0.5 * power)


func add_smoke(pos: Vector2, vel: Vector2, size: float, life: float, shade: float) -> void:
	if _smoke.size() > 1500:
		_smoke.pop_front()
	_smoke.append([pos, vel, 0.0, life, size, shade])


func add_splash(pos: Vector2, k: float) -> void:
	_splash.append([pos, 0.0, k])


func add_splinters(pos: Vector2, dir: Vector2, n: int) -> void:
	for q in n:
		_chips.append([pos, dir.rotated(randf_range(-1.0, 1.0)) * randf_range(45.0, 150.0), 0.0])
	add_smoke(pos, dir * 16.0, 9.0, 1.2, 0.3)


func _play(pool: Array, pos: Vector2, gain: float) -> void:
	if _quiet or pool.is_empty():
		return
	var now := Time.get_ticks_msec() / 1000.0
	if now - _snd_last < 0.045:
		return
	var half := get_viewport_rect().size.length() * 0.5 / cam.zoom.x
	var a := clampf(1.25 - pos.distance_to(cam.position) / (half * 1.5), 0.0, 1.0) * clampf(cam.zoom.x * 1.8, 0.35, 1.0) * gain
	if a < 0.05:
		return
	_snd_last = now
	var p := _snd[_snd_i]
	_snd_i = (_snd_i + 1) % _snd.size()
	p.stream = pool[randi() % pool.size()]
	if p.stream == null:
		return
	p.pitch_scale = randf_range(0.88, 1.08)
	p.volume_db = linear_to_db(a * maxf(GameSettings.sfx, 0.0001)) - 4.0
	p.play()


# ------------------------------------------------------------------ wejście

func screen_to_world(sp: Vector2) -> Vector2:
	return get_viewport().get_canvas_transform().affine_inverse() * sp


func world_to_screen(wp: Vector2) -> Vector2:
	return get_viewport().get_canvas_transform() * wp


func pick_ship(sp: Vector2, team: int) -> Node2D:
	var wp := screen_to_world(sp)
	var grow := 10.0 / cam.zoom.x / Ship.K
	var best: Node2D = null
	var bd := INF
	for s in ships:
		if s.team != team or s.gone or s.state == Ship.State.SINKING:
			continue
		if s.contains_local(s.to_local(wp), grow):
			var d: float = (s.position as Vector2).distance_to(wp)
			if d < bd:
				bd = d
				best = s
	return best


func _set_selection(list: Array) -> void:
	for s in selected:
		s.selected = false
	selected = []
	for s in list:
		if s.team == 0 and s.state == Ship.State.ACTIVE and not s.gone:
			s.selected = true
			selected.append(s)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				for c in _cards:
					if (c[0] as Rect2).has_point(mb.position):
						var list: Array = selected.duplicate() if mb.shift_pressed else []
						if not list.has(c[1]):
							list.append(c[1])
						_set_selection(list)
						if mb.double_click:
							cam.position = c[1].position
						return
				if mb.position.y < TOP_H:
					return
				_lmb = true
				_box = false
				_lmb_start = mb.position
			elif _lmb:
				_lmb = false
				if _box:
					var rect := Rect2(_lmb_start, mb.position - _lmb_start).abs()
					var list: Array = selected.duplicate() if mb.shift_pressed else []
					for s in ships:
						if s.team == 0 and rect.has_point(world_to_screen(s.position)) and not list.has(s):
							list.append(s)
					_set_selection(list)
				else:
					var s := pick_ship(mb.position, 0)
					var list: Array = selected.duplicate() if mb.shift_pressed else []
					if s != null:
						if list.has(s):
							list.erase(s)
						else:
							list.append(s)
					_set_selection(list)
				_box = false
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				if selected.is_empty():
					return
				var foe := pick_ship(mb.position, 1)
				if foe != null:
					for s in selected:
						s.order_attack(foe)
					message("Engage the %s!" % foe.ship_name, 0)
					return
				_rmb = true
				_rmb_start = mb.position
				_rmb_now = mb.position
			elif _rmb:
				_rmb = false
				_order_move(screen_to_world(_rmb_start), screen_to_world(mb.position), mb.position.distance_to(_rmb_start) > 30.0)
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _lmb and not _box and mm.position.distance_to(_lmb_start) > 8.0:
			_box = true
		if _rmb:
			_rmb_now = mm.position
	elif event is InputEventKey and event.pressed and not event.echo:
		var k := event as InputEventKey
		match k.keycode:
			KEY_ESCAPE:
				get_tree().change_scene_to_file("res://scenes/main.tscn")
			KEY_R:
				if result != "" or k.ctrl_pressed:
					get_tree().reload_current_scene()
			KEY_SPACE, KEY_P:
				paused = not paused
			KEY_EQUAL, KEY_KP_ADD:
				time_scale = minf(time_scale * 2.0, 8.0)
			KEY_MINUS, KEY_KP_SUBTRACT:
				time_scale = maxf(time_scale * 0.5, 0.5)
			KEY_Z:
				for s in selected:
					s.sail_set = (s.sail_set + 1) % 3
				if not selected.is_empty():
					message("%s" % Ship.SAIL_NAMES[selected[0].sail_set], 0)
			KEY_1, KEY_2, KEY_3:
				for s in selected:
					s.ammo = int(k.keycode) - int(KEY_1)
				if not selected.is_empty():
					message("Load %s" % String(Ship.AMMO_NAMES[int(k.keycode) - int(KEY_1)]).to_lower(), 0)
			KEY_F:
				for s in selected:
					s.hold_fire = not s.hold_fire
				if not selected.is_empty():
					message("Hold fire" if selected[0].hold_fire else "Fire as you bear", 0)
			KEY_Q, KEY_E:
				for s in selected:
					s.fire_side(0 if k.keycode == KEY_Q else 1, s._find_aim(0 if k.keycode == KEY_Q else 1))
			KEY_H:
				for s in selected:
					s.order_halt()
			KEY_A:
				if k.ctrl_pressed:
					_set_selection(ships.filter(func(s: Node2D) -> bool: return s.team == 0))


func _order_move(p0: Vector2, p1: Vector2, dragged: bool) -> void:
	if selected.is_empty():
		return
	if dragged:
		# linia bojowa: okręty jeden za drugim wzdłuż przeciągniętego kierunku, czoło w punkcie puszczenia
		var dir := (p1 - p0).normalized()
		var order: Array = selected.duplicate()
		order.sort_custom(func(a: Node2D, b: Node2D) -> bool: return (a.position - p1).dot(dir) > (b.position - p1).dot(dir))
		var at := 0.0
		for s in order:
			s.order_move(p1 - dir * at, dir.angle())
			at += s.wlen + 160.0
	else:
		var c := Vector2.ZERO
		for s in selected:
			c += s.position
		c /= selected.size()
		for s in selected:
			s.order_move(p0 + (s.position - c))


# ------------------------------------------------------------------ rysowanie: woda i efekty

func _draw_water() -> void:
	for s in ships:
		if s.gone:
			continue
		var w: Array = s.wake
		for i in range(1, w.size()):
			var age: float = w[i][1]
			var a := (1.0 - age / 6.0) * 0.2 * clampf(s.speed / 50.0, 0.3, 1.0)
			_water.draw_line(w[i - 1][0], w[i][0], Color(0.88, 0.95, 0.96, a), float(w[i][2]) * (0.45 + age * 0.2))
		if s.speed > 8.0 and s.state != Ship.State.SINKING:
			# odkos dziobowy
			var bow: Vector2 = s.to_global(Vector2(s.length * 0.5, 0))
			var f: Vector2 = s.forward()
			var a2 := clampf(s.speed / 100.0, 0.0, 1.0) * 0.55
			for sy in [-1.0, 1.0]:
				_water.draw_line(bow, bow - f.rotated(sy * 0.42) * s.wlen * 0.4, Color(0.92, 0.97, 0.98, a2), 4.0)
	for p in _splash:
		var t: float = p[1] / 0.9
		var r: float = (3.0 + 9.0 * t) * float(p[2]) * FX
		_water.draw_arc(p[0], r, 0.0, TAU, 14, Color(0.9, 0.96, 0.98, (1.0 - t) * 0.8), 2.4)
		if t < 0.4:
			_water.draw_circle(p[0], 2.6 * FX * float(p[2]) * (1.0 - t * 2.0), Color(1, 1, 1, 0.9))


func _arc_points(s: Node2D, side: int, radius: float) -> PackedVector2Array:
	var sy := -1.0 if side == 0 else 1.0
	var pts := PackedVector2Array([s.position])
	var mid: float = s.rotation + sy * PI * 0.5
	for i in 9:
		pts.append(s.position + Vector2.from_angle(mid + lerpf(-Ship.TRAVERSE, Ship.TRAVERSE, i / 8.0)) * radius)
	return pts


func predict_path(s: Node2D) -> PackedVector2Array:
	## Tor, którym okręt dojdzie do celu przy obecnym wietrze (z halsowaniem) - do rysowania rozkazu.
	var pts := PackedVector2Array([s.position])
	if s.dest == Vector2.INF:
		return pts
	var p: Vector2 = s.position
	var h: float = s.rotation
	var v: float = maxf(s.speed, 12.0)
	var tk: float = s.tack
	var upwind := wind_angle + PI
	for i in 90:
		var to: Vector2 = s.dest - p
		if to.length() < 100.0:
			pts.append(s.dest)
			break
		var want := to.angle()
		var diff := angle_difference(upwind, want)
		if absf(diff) < Ship.NOGO:
			if absf(diff) > 0.2:
				tk = signf(diff)
			want = upwind + tk * Ship.NOGO * 1.04
		var top: float = float(s.data["speed"]) * Ship.wind_factor(angle_difference(wind_angle, h)) * wind_force * lerpf(0.2, 1.0, s.sails_frac()) * (1.0 if s.sail_set == 2 else (0.6 if s.sail_set == 1 else 0.0))
		v = move_toward(v, top, 10.0 * 0.6)
		var rate: float = float(s.data["turn"]) * (0.3 + 0.7 * clampf(v / (float(s.data["speed"]) * 0.6), 0.0, 1.0))
		h += clampf(angle_difference(h, want), -rate * 0.6, rate * 0.6)
		p += Vector2.from_angle(h) * maxf(v, 4.0) * 0.6
		pts.append(p)
	return pts


func _draw_fx() -> void:
	var z := cam.zoom.x
	# pola ostrzału i rozkazy zaznaczonych okrętów
	for s in selected:
		if s.gone:
			continue
		for side in 2:
			var rd: float = Ship.AMMO_RANGE[s.ammo]
			var ready: float = s.side_ready(side)
			_fx.draw_colored_polygon(_arc_points(s, side, rd), Color(1.0, 0.9, 0.5, 0.05))
			if ready < 1.0 and ready > 0.05:
				_fx.draw_colored_polygon(_arc_points(s, side, rd * ready), Color(1.0, 0.75, 0.3, 0.07))
			var edge := _arc_points(s, side, rd)
			edge.remove_at(0)
			_fx.draw_polyline(edge, Color(1.0, 0.9, 0.5, 0.5 if ready >= 1.0 else 0.2), 1.5 / z)
		if s.target != null and is_instance_valid(s.target):
			_fx.draw_dashed_line(s.position, s.target.position, Color(1.0, 0.3, 0.2, 0.8), 2.0 / z, 14.0 / z)
		elif s.dest != Vector2.INF:
			var path := predict_path(s)
			if path.size() >= 2:
				var cols := PackedColorArray()
				for i in path.size():
					cols.append(Color(0.6, 0.85, 1.0, 0.85 * clampf(i / 4.0, 0.0, 1.0)))
				_fx.draw_polyline_colors(path, cols, 3.0 / z, true)
				var e := path[path.size() - 1]
				var d := (e - path[path.size() - 2]).normalized()
				var hd := 12.0 / z
				_fx.draw_colored_polygon(PackedVector2Array([e + d * hd, e - d * hd * 0.3 + d.orthogonal() * hd * 0.6, e - d * hd * 0.3 - d.orthogonal() * hd * 0.6]), Color(0.6, 0.85, 1.0, 0.9))
	# podgląd linii bojowej przy przeciąganiu PPM
	if _rmb and _rmb_now.distance_to(_rmb_start) > 30.0:
		var p0 := screen_to_world(_rmb_start)
		var p1 := screen_to_world(_rmb_now)
		var dir := (p1 - p0).normalized()
		var at := 0.0
		for s in selected:
			var c := p1 - dir * at
			var ln: float = s.wlen
			_fx.draw_line(c - dir * ln * 0.5, c + dir * ln * 0.5, Color(0.6, 1.0, 0.6, 0.85), float(s.wbeam) * 0.5)
			_fx.draw_colored_polygon(PackedVector2Array([c + dir * ln * 0.72, c + dir * ln * 0.5 + dir.orthogonal() * s.wbeam * 0.5, c + dir * ln * 0.5 - dir.orthogonal() * s.wbeam * 0.5]), Color(0.6, 1.0, 0.6, 0.85))
			at += ln + 110.0
	# kule
	for b in _balls:
		var col := Color(0.05, 0.05, 0.06) if b[5] != 2 else Color(0.2, 0.2, 0.2, 0.7)
		_fx.draw_line(b[0] - b[1] * 20.0, b[0], Color(0.9, 0.9, 0.85, 0.25), 1.6)
		_fx.draw_circle(b[0], 2.8 if b[5] != 2 else 1.8, col)
	for p in _chips:
		_fx.draw_rect(Rect2(p[0] - Vector2(1.6, 1.6), Vector2(3.2, 3.2)), Color(0.5, 0.34, 0.16, 1.0 - float(p[2]) / 0.6))
	for p in _flash:
		var t: float = p[2] / 0.12
		var d: Vector2 = p[1]
		var l := 15.0 * FX * (1.0 - t * 0.5)
		_fx.draw_colored_polygon(PackedVector2Array([p[0] - d * 1.0 + d.orthogonal() * 5.0, p[0] + d * l, p[0] - d * 1.0 - d.orthogonal() * 5.0]), Color(1.0, 0.85, 0.4, 1.0 - t))
		_fx.draw_circle(p[0] + d * 6.0, 7.0 * (1.0 - t), Color(1.0, 0.97, 0.8, 1.0 - t))
	for p in _smoke:
		var t: float = p[2] / p[3]
		var a: float = float(p[5]) * pow(1.0 - t, 1.3) * minf(1.0, float(p[2]) * 6.0)
		var g := lerpf(0.94, 0.72, t)
		_fx.draw_circle(p[0], float(p[4]) * (1.0 + t * 1.9), Color(g, g, g * 0.98, a))
	if _box:
		var xf := get_viewport().get_canvas_transform().affine_inverse()
		var r := Rect2(xf * _lmb_start, Vector2.ZERO).expand(xf * get_viewport().get_mouse_position())
		_fx.draw_rect(r, Color(1, 1, 1, 0.08))
		_fx.draw_rect(r, Color(1, 1, 1, 0.7), false, 1.0 / z)


# ------------------------------------------------------------------ rysowanie: interfejs

func _tw(s: String, sz: int, title := false) -> float:
	return (_font_title if title else _font).get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x


func _text(s: String, pos: Vector2, sz: int, col: Color, align := 0, title := false, outline := false) -> void:
	var f := _font_title if title else _font
	var p := pos
	if align == 1:
		p.x -= _tw(s, sz, title) * 0.5
	elif align == 2:
		p.x -= _tw(s, sz, title)
	if outline:
		_hud.draw_string_outline(f, p, s, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, 4, Color(0, 0, 0, col.a * 0.75))
	_hud.draw_string(f, p, s, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, col)


func _bar(r: Rect2, frac: float, col: Color) -> void:
	_hud.draw_rect(r, Color(0, 0, 0, 0.55))
	_hud.draw_rect(Rect2(r.position, Vector2(r.size.x * clampf(frac, 0.0, 1.0), r.size.y)), col)
	_hud.draw_rect(r, Color(0, 0, 0, 0.7), false, 1.0)


func _fleet_summary(team: int) -> String:
	var n := 0
	var guns := 0
	for s in ships:
		if s.team == team and s.alive():
			n += 1
			guns += int(s.data["guns"])
	return "%d ships  -  %d guns" % [n, guns]


func _draw_hud() -> void:
	var vs := _hud.size
	var z := cam.zoom.x
	# podpisy nad okrętami
	for s in ships:
		if s.gone or s.state == Ship.State.SINKING:
			continue
		var sp := world_to_screen(s.position) + Vector2(0, -maxf(s.wbeam * z * 0.75, 16.0) - 10.0)
		if sp.x < -100 or sp.x > vs.x + 100 or sp.y < TOP_H or sp.y > vs.y:
			continue
		var tc: Color = TEAM_COL[s.team].lightened(0.45)
		_text(s.ship_name if s.state == Ship.State.ACTIVE else s.ship_name + " (struck)", sp, 13, tc if s.state == Ship.State.ACTIVE else DIM, 1, false, true)
		_bar(Rect2(sp.x - 22, sp.y + 4, 44, 4), s.hull_frac(), Color(0.45, 0.8, 0.4) if s.hull_frac() > 0.4 else Color(0.9, 0.35, 0.2))
	# górny pasek
	_hud.draw_rect(Rect2(0, 0, vs.x, TOP_H), BG)
	_hud.draw_line(Vector2(0, TOP_H), Vector2(vs.x, TOP_H), Color(GOLD, 0.6), 1.0)
	_text("NAVAL BATTLE", Vector2(16, 28), 16, GOLD, 0, true)
	_text("%02d:%02d   x%s%s" % [int(sim_time) / 60, int(sim_time) % 60, str(time_scale), "   PAUSED" if paused else ""], Vector2(180, 28), 14, CREAM)
	var cx := vs.x * 0.5
	_text(NATION[0] + "   " + _fleet_summary(0), Vector2(cx - 24, 28), 14, TEAM_COL[0].lightened(0.5), 2)
	_text("vs", Vector2(cx, 28), 13, DIM, 1)
	_text(_fleet_summary(1) + "   " + NATION[1], Vector2(cx + 24, 28), 14, TEAM_COL[1].lightened(0.45), 0)
	# róża wiatrów
	var wc := Vector2(vs.x - 62, TOP_H + 62)
	_hud.draw_circle(wc, 44.0, BG)
	_hud.draw_arc(wc, 44.0, 0, TAU, 40, Color(GOLD, 0.7), 1.2)
	for q in 8:
		var d := Vector2.from_angle(q * TAU / 8.0)
		_hud.draw_line(wc + d * 38.0, wc + d * 43.0, Color(GOLD, 0.6), 1.0)
	var wv := wind_vec()
	var tip := wc + wv * 30.0
	_hud.draw_line(wc - wv * 28.0, tip, CREAM, 2.5, true)
	_hud.draw_colored_polygon(PackedVector2Array([tip + wv * 9.0, tip + wv.orthogonal() * 7.0, tip - wv.orthogonal() * 7.0]), CREAM)
	_text("WIND", Vector2(wc.x, wc.y + 60), 11, GOLD, 1, true)
	# komunikaty
	var my := TOP_H + 26.0
	for m in _msgs:
		var a := clampf(7.0 - float(m[1]), 0.0, 1.0)
		_text(m[0], Vector2(cx, my), 15, Color(m[2] as Color, a), 1, false, true)
		my += 20.0
	# karty okrętów gracza
	_cards.clear()
	var mine: Array = ships.filter(func(s: Node2D) -> bool: return s.team == 0)
	var cw := minf(168.0, (vs.x - 40.0) / maxf(mine.size(), 1) - 6.0)
	var x := cx - (cw + 6.0) * mine.size() * 0.5
	var y := vs.y - 104.0
	for s in mine:
		var r := Rect2(x, y, cw, 78.0)
		var dead: bool = s.gone or s.state != Ship.State.ACTIVE
		_hud.draw_rect(r, Color(BG, 0.92))
		_hud.draw_rect(r, Color(1.0, 0.86, 0.45) if s.selected else Color(GOLD, 0.45), false, 2.0 if s.selected else 1.0)
		_text(s.ship_name, r.position + Vector2(8, 17), 13, DIM if dead else CREAM, 0, true)
		_text("%s  -  %d guns" % [s.data["label"], s.data["guns"]], r.position + Vector2(8, 31), 11, DIM)
		if s.gone or s.state == Ship.State.SINKING:
			_text("SUNK", r.position + Vector2(8, 58), 14, Color(0.9, 0.35, 0.25), 0, true)
		elif s.state == Ship.State.STRUCK:
			_text("STRUCK HER COLOURS", r.position + Vector2(8, 58), 11, Color(0.9, 0.35, 0.25), 0, true)
		else:
			var bw := cw - 58.0
			var labels := ["Hull", "Sails", "Crew"]
			var fr := [s.hull_frac(), s.sails_frac(), s.crew_frac()]
			var bc := [Color(0.62, 0.42, 0.22), Color(0.88, 0.84, 0.68), Color(0.35, 0.5, 0.85)]
			for q in 3:
				_text(labels[q], r.position + Vector2(8, 45 + q * 11), 10, DIM)
				_bar(Rect2(r.position.x + 40, r.position.y + 38 + q * 11, bw - 22, 7), fr[q], bc[q])
			# gotowość burt: L / P
			for side in 2:
				var rr := Rect2(r.end.x - 34 + side * 15, r.position.y + 38, 11, 29)
				_hud.draw_rect(rr, Color(0, 0, 0, 0.55))
				var rd: float = s.side_ready(side)
				_hud.draw_rect(Rect2(rr.position.x, rr.end.y - rr.size.y * rd, rr.size.x, rr.size.y * rd), Color(0.95, 0.75, 0.3) if rd >= 1.0 else Color(0.6, 0.45, 0.2))
			_text(["RS", "CS", "GS"][s.ammo] + ("  hold" if s.hold_fire else ""), Vector2(r.end.x - 34, r.position.y + 76), 9, GOLD)
			_cards.append([r, s])
		x += cw + 6.0
	# panel zaznaczonego okrętu
	if selected.size() == 1:
		var s: Node2D = selected[0]
		var pr := Rect2(vs.x - 292, vs.y - 262, 276, 148)
		_hud.draw_rect(pr, BG)
		_hud.draw_rect(pr, Color(GOLD, 0.6), false, 1.0)
		_text(s.ship_name.to_upper(), pr.position + Vector2(12, 22), 15, GOLD, 0, true)
		_text("%s, %d guns" % [s.data["label"], s.data["guns"]], pr.position + Vector2(12, 40), 13, CREAM)
		_text("Hull %d / %d" % [int(s.hull), int(s.hull_max)], pr.position + Vector2(12, 60), 13, CREAM)
		_text("Crew %d / %d" % [int(s.crew), int(s.crew_max)], pr.position + Vector2(142, 60), 13, CREAM)
		_text("Speed %.1f kn" % (s.speed / 10.0), pr.position + Vector2(12, 78), 13, CREAM)
		_text("Rigging %d%%" % int(s.sails), pr.position + Vector2(142, 78), 13, CREAM)
		_text("[Z]  %s" % Ship.SAIL_NAMES[s.sail_set], pr.position + Vector2(12, 100), 13, GOLD)
		_text("[1-3]  %s" % Ship.AMMO_NAMES[s.ammo], pr.position + Vector2(142, 100), 13, GOLD)
		_text("[F]  %s" % ("Holding fire" if s.hold_fire else "Fire as you bear"), pr.position + Vector2(12, 118), 13, GOLD)
		_text("[Q] port  [E] starboard", pr.position + Vector2(142, 118), 12, GOLD)
		var wf: float = Ship.wind_factor(angle_difference(wind_angle, s.rotation))
		_text("Point of sail: %s" % ("in irons" if wf < 0.2 else ("close-hauled" if wf < 0.7 else ("running" if wf < 0.9 else "reaching"))), pr.position + Vector2(12, 138), 12, DIM)
	_text(HELP, Vector2(cx, vs.y - 8), 11, Color(CREAM, 0.7), 1, false, true)
	if result != "":
		var br := Rect2(cx - 300, vs.y * 0.3, 600, 150)
		_hud.draw_rect(br, BG)
		_hud.draw_rect(br, GOLD, false, 2.0)
		_text(result, Vector2(cx, br.position.y + 58), 44, GOLD, 1, true)
		_text("Enemy: %d sunk, %d taken   -   Lost: %d sunk, %d struck" % [stats[1]["sunk"], stats[1]["struck"], stats[0]["sunk"], stats[0]["struck"]], Vector2(cx, br.position.y + 92), 15, CREAM, 1)
		_text("R - fight again        Esc - main menu", Vector2(cx, br.position.y + 124), 14, DIM, 1)


# ------------------------------------------------------------------ test

var _shots_done := {}


func _autotest(_delta: float) -> void:
	## --navalshot: zrzuty z kolejnych faz bitwy (zbliżenie na okręt, szyk, walka), potem wyjście.
	var plan := [[1.5, "close"], [3.0, "fleet"], [40.0, "fight1"], [70.0, "fight2"], [110.0, "late"]]
	if sim_time > 3.2 and not _shots_done.has("orders"):
		_shots_done["orders"] = true
		time_scale = 4.0
		var mine: Array = ships.filter(func(s: Node2D) -> bool: return s.team == 0)
		var foes: Array = ships.filter(func(s: Node2D) -> bool: return s.team == 1)
		for i in mine.size():
			mine[i].order_attack(foes[i % foes.size()])
	for p in plan:
		if sim_time >= p[0] and not _shots_done.has(p[1]):
			_shots_done[p[1]] = true
			match p[1]:
				"close":
					cam.position = ships[0].position
					cam.set_zoom_instant(1.5)
					_set_selection([ships[0]])
				"fleet":
					_set_selection(ships.filter(func(s: Node2D) -> bool: return s.team == 0))
					cam.position = ships[2].position
					cam.set_zoom_instant(0.22)
				_:
					var c := Vector2.ZERO
					var n := 0
					for s in ships:
						if s.alive():
							c += s.position
							n += 1
					cam.position = ships[0].position if p[1] == "fight1" else c / maxf(n, 1)
					cam.set_zoom_instant(0.45 if p[1] == "fight1" else 0.25)
					_set_selection([ships[0]])
			var nm: String = p[1]
			var was := paused
			paused = true
			await get_tree().process_frame
			await get_tree().process_frame
			get_viewport().get_texture().get_image().save_png("user://naval_%s.png" % nm)
			paused = was
			var st := ""
			for s in ships:
				st += "%s:%d%%/%d%%/%d%%%s " % [s.ship_name, int(s.hull_frac() * 100), int(s.sails), int(s.crew_frac() * 100), "" if s.alive() else "X"]
			print("navalshot ", nm, " t=", int(sim_time), " balls=", _balls.size(), " smoke=", _smoke.size(), " | ", st)
			if nm == "late":
				get_tree().quit()
