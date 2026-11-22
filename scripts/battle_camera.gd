class_name BattleCamera
extends Camera2D
## Kamera RTS: kółko = zoom do kursora, WASD/strzałki, kursor przy krawędzi lub środkowy przycisk = przesuwanie.

var min_zoom := 0.12
const MAX_ZOOM := 6.0
const PAN_SPEED := 800.0
const EDGE_PX := 6.0          # pas przy krawędzi okna, w którym kursor przesuwa kamerę
const OVERSCROLL := 200.0     # o ile skraj widoku może wyjść poza mapę (w mgłę) przy oddalonej kamerze

var map_size := Vector2(6000, 4000)
var target_zoom := 0.32
var zoom_anchor := Vector2.ZERO
var mid_drag := false
var _shake := 0.0


func shake(world_pos: Vector2, power: float) -> void:
	## Wstrząs od wystrzału/wybuchu/szarży - tylko gdy dzieje się to w kadrze i z bliska.
	if not GameSettings.cam_shake:
		return
	var vs := get_viewport_rect().size
	var half := vs * 0.5 / zoom.x
	var d := (world_pos - position).abs()
	if d.x > half.x * 1.1 or d.y > half.y * 1.1:
		return
	_shake = minf(maxf(_shake, power * clampf(zoom.x * 1.2, 0.0, 1.6)), 7.0)


func set_zoom_instant(z: float) -> void:
	target_zoom = z
	zoom = Vector2(z, z)


func _overlay() -> Overlay:
	var p := get_parent()
	if p == null:
		return null
	var ov = p.get("overlay")
	return ov as Overlay if ov is Overlay else null


func _menu_open() -> bool:
	var p := get_parent()
	if p == null:
		return false
	return p.get("menu_open") == true


func _typing() -> bool:
	## Pisanie w czacie / polu adresu: klawisze nie przesuwają kamery.
	var f := get_viewport().gui_get_focus_owner()
	return f is LineEdit or f is TextEdit


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and (mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_DOWN):
			var ov := _overlay()
			if ov != null and ov.visible and ov.over_hud(mb.position):
				# kółko nad interfejsem: przewija pasek kart zamiast przybliżać mapę
				ov.hud_wheel(mb.position, -1 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else 1)
				return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			target_zoom = minf(target_zoom * 1.2, MAX_ZOOM)
			zoom_anchor = mb.position
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			target_zoom = maxf(target_zoom / 1.2, min_zoom)
			zoom_anchor = mb.position
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			mid_drag = mb.pressed
	elif event is InputEventMouseMotion and mid_drag:
		position -= (event as InputEventMouseMotion).relative / zoom.x


func _process(delta: float) -> void:
	var vs := get_viewport_rect().size
	if _shake > 0.02:
		offset = Vector2(randf_range(-1.0, 1.0), randf_range(-1.0, 1.0)) * _shake / maxf(zoom.x, 0.05)
		_shake *= exp(-9.0 * delta)
	elif offset != Vector2.ZERO:
		offset = Vector2.ZERO
		_shake = 0.0
	if absf(zoom.x - target_zoom) > 0.0001:
		var before := _screen_to_world(zoom_anchor, vs)
		var nz := exp(lerpf(log(zoom.x), log(target_zoom), 1.0 - exp(-14.0 * delta)))
		zoom = Vector2(nz, nz)
		position += before - _screen_to_world(zoom_anchor, vs)

	var dir := Vector2.ZERO
	if not _typing():
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
			dir.y -= 1
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
			dir.y += 1
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
			dir.x -= 1
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
			dir.x += 1
	if dir == Vector2.ZERO and GameSettings.edge_scroll and not mid_drag and not _menu_open() \
			and DisplayServer.get_name() != "headless" and get_window().has_focus():
		var mp := get_viewport().get_mouse_position()
		if Rect2(Vector2.ZERO, vs).has_point(mp):
			if mp.x <= EDGE_PX:
				dir.x -= 1
			elif mp.x >= vs.x - EDGE_PX:
				dir.x += 1
			if mp.y <= EDGE_PX:
				dir.y -= 1
			elif mp.y >= vs.y - EDGE_PX:
				dir.y += 1
	position += dir.normalized() * PAN_SPEED * GameSettings.pan_speed * delta / zoom.x
	position = clamp_center(position, vs)


func clamp_center(p: Vector2, vs: Vector2) -> Vector2:
	## Środek kamery trzyma się z dala od mgły na brzegu mapy (EdgeFog.EDGE): z bliska nie dalej niż
	## granica, za którą wojsko nie wchodzi (NO_GO), z daleka widok może wyjść w mgłę najwyżej o OVERSCROLL.
	var half := vs * 0.5 / maxf(zoom.x, 0.001)
	var lo := Vector2(maxf(EdgeFog.NO_GO, half.x - OVERSCROLL), maxf(EdgeFog.NO_GO, half.y - OVERSCROLL))
	lo = Vector2(minf(lo.x, map_size.x * 0.5), minf(lo.y, map_size.y * 0.5))
	return Vector2(clampf(p.x, lo.x, map_size.x - lo.x), clampf(p.y, lo.y, map_size.y - lo.y))


func _screen_to_world(sp: Vector2, vs: Vector2) -> Vector2:
	return position + (sp - vs * 0.5) / zoom.x
