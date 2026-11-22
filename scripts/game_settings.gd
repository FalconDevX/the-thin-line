class_name GameSettings
extends RefCounted
## Ustawienia gracza zapisywane w user://settings.cfg: głośności, dźwięki interfejsu, tryb okna,
## skala interfejsu, kamera, barwy stron (swój/wróg, paleta dla daltonistów).

const PATH := "user://settings.cfg"

static var master := 0.9
static var sfx := 0.8
static var ui := 0.7
static var fullscreen := false        # = window_mode != 0 (zgodność ze starszym kodem / plikiem ustawień)
static var window_mode := 0           # 0 okno, 1 pełny ekran bez ramki, 2 pełny ekran wyłączny
static var music := 0.6
static var vsync := true
static var hold_fire := true          # piechota gracza domyślnie strzela tylko na rozkaz
static var deselect_after := false    # po rozkazie pułki zostają zaznaczone (domyślnie "Keep")
static var men_mult := 2.0            # wielkość pułków (1 / 1.5 / 2) - od następnej bitwy
static var ui_scale := 0.0            # 0 = automatycznie wg rozdzielczości, inaczej 0.75 .. 2.0
static var cam_shake := true
static var pan_speed := 1.0           # mnożnik BattleCamera.PAN_SPEED
static var edge_scroll := true        # przesuwanie kamery kursorem przy krawędzi ekranu
static var friend_foe := false        # barwy stron: swoi niebiescy, wrogowie czerwoni (zamiast barw narodowych)
static var colorblind := false        # paleta Okabe-Ito zamiast barw narodowych
static var _loaded := false

const UI_SCALES := [0.0, 0.75, 0.85, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0]
const PAN_SPEEDS := [0.6, 1.0, 1.5, 2.2]
const PAN_NAMES := ["Slow", "Normal", "Fast", "Very fast"]
const WINDOW_NAMES := ["Windowed", "Borderless", "Fullscreen"]

const FRIEND := Color(0.24, 0.45, 0.92)
const FOE := Color(0.88, 0.22, 0.16)
# paleta dla daltonistów (Okabe-Ito), w kolejności nacji: Francja, Wlk. Brytania, Austria, Rosja, Prusy, Polska
const CB_COLORS := [Color(0.0, 0.45, 0.70), Color(0.84, 0.37, 0.0), Color(0.94, 0.89, 0.26),
	Color(0.0, 0.62, 0.45), Color(0.42, 0.42, 0.46), Color(0.80, 0.47, 0.65)]


static func ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true
	var cf := ConfigFile.new()
	if cf.load(PATH) == OK:
		master = float(cf.get_value("audio", "master", master))
		sfx = float(cf.get_value("audio", "sfx", sfx))
		ui = float(cf.get_value("audio", "ui", ui))
		fullscreen = bool(cf.get_value("video", "fullscreen", fullscreen))
		window_mode = int(cf.get_value("video", "window_mode", 1 if fullscreen else 0))
		music = float(cf.get_value("audio", "music", music))
		vsync = bool(cf.get_value("video", "vsync", vsync))
		ui_scale = float(cf.get_value("video", "ui_scale", ui_scale))
		hold_fire = bool(cf.get_value("game", "hold_fire", hold_fire))
		# v2: domyślnie "Keep" - stary zapis (domyślne "Deselect") nie nadpisuje nowej wartości domyślnej
		if int(cf.get_value("game", "settings_ver", 1)) >= 2:
			deselect_after = bool(cf.get_value("game", "deselect_after", deselect_after))
		men_mult = float(cf.get_value("game", "men_mult", men_mult))
		cam_shake = bool(cf.get_value("camera", "shake", cam_shake))
		pan_speed = float(cf.get_value("camera", "pan_speed", pan_speed))
		edge_scroll = bool(cf.get_value("camera", "edge_scroll", edge_scroll))
		friend_foe = bool(cf.get_value("colors", "friend_foe", friend_foe))
		colorblind = bool(cf.get_value("colors", "colorblind", colorblind))
	window_mode = clampi(window_mode, 0, 2)
	fullscreen = window_mode != 0
	apply()


static func save() -> void:
	var cf := ConfigFile.new()
	cf.set_value("audio", "master", master)
	cf.set_value("audio", "sfx", sfx)
	cf.set_value("audio", "ui", ui)
	cf.set_value("video", "fullscreen", fullscreen)
	cf.set_value("video", "window_mode", window_mode)
	cf.set_value("audio", "music", music)
	cf.set_value("video", "vsync", vsync)
	cf.set_value("video", "ui_scale", ui_scale)
	cf.set_value("game", "settings_ver", 2)
	cf.set_value("game", "hold_fire", hold_fire)
	cf.set_value("game", "deselect_after", deselect_after)
	cf.set_value("game", "men_mult", men_mult)
	cf.set_value("camera", "shake", cam_shake)
	cf.set_value("camera", "pan_speed", pan_speed)
	cf.set_value("camera", "edge_scroll", edge_scroll)
	cf.set_value("colors", "friend_foe", friend_foe)
	cf.set_value("colors", "colorblind", colorblind)
	cf.save(PATH)


static func apply() -> void:
	AudioServer.set_bus_volume_db(0, linear_to_db(maxf(master, 0.0001)))
	AudioServer.set_bus_mute(0, master <= 0.001)
	if DisplayServer.get_name() == "headless":
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if vsync else DisplayServer.VSYNC_DISABLED)
	var want := DisplayServer.WINDOW_MODE_WINDOWED
	if window_mode == 1:
		want = DisplayServer.WINDOW_MODE_FULLSCREEN            # w Godot 4: okno bez ramki na cały ekran
	elif window_mode == 2:
		want = DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN
	var cur := DisplayServer.window_get_mode()
	if cur != want and not (want == DisplayServer.WINDOW_MODE_WINDOWED and cur == DisplayServer.WINDOW_MODE_MAXIMIZED):
		DisplayServer.window_set_mode(want)


static func set_window_mode(m: int) -> void:
	window_mode = posmod(m, 3)
	fullscreen = window_mode != 0
	apply()
	save()


static func get_value(key: String) -> float:
	match key:
		"master": return master
		"sfx": return sfx
		"ui": return ui
		"music": return music
	return 0.0


static func get_option(key: String) -> Variant:
	match key:
		"vsync": return vsync
		"hold_fire": return hold_fire
		"deselect_after": return deselect_after
		"men_mult": return men_mult
		"ui_scale": return ui_scale
		"cam_shake": return cam_shake
		"pan_speed": return pan_speed
		"edge_scroll": return edge_scroll
		"friend_foe": return friend_foe
		"colorblind": return colorblind
		"window_mode": return window_mode
		"fullscreen": return fullscreen
	return null


static func set_option(key: String, v: Variant) -> void:
	## Przełączniki z ustawień (pozostałe pola): zapis od razu.
	match key:
		"vsync": vsync = bool(v)
		"hold_fire": hold_fire = bool(v)
		"deselect_after": deselect_after = bool(v)
		"men_mult": men_mult = float(v)
		"ui_scale": ui_scale = float(v)
		"cam_shake": cam_shake = bool(v)
		"pan_speed": pan_speed = float(v)
		"edge_scroll": edge_scroll = bool(v)
		"friend_foe": friend_foe = bool(v)
		"colorblind": colorblind = bool(v)
		"window_mode":
			window_mode = posmod(int(v), 3)
			fullscreen = window_mode != 0
		"fullscreen":
			fullscreen = bool(v)
			window_mode = 1 if fullscreen else 0
	apply()
	save()


static func set_value(key: String, v: float) -> void:
	v = clampf(v, 0.0, 1.0)
	match key:
		"master": master = v
		"sfx": sfx = v
		"ui": ui = v
		"music": music = v
	apply()
	save()


static func ui_scale_for(vp: Vector2) -> float:
	## Skala interfejsu dla danego rozmiaru okna: "auto" = względem 1600x900 (0.75 .. 2.0);
	## nigdy tak duża, żeby wirtualny ekran HUD był mniejszy niż 1280x720.
	var s := ui_scale
	if s <= 0.0:
		s = clampf(minf(vp.x / 1600.0, vp.y / 900.0), 0.75, 2.0)
	s = minf(s, maxf(minf(vp.x / 1280.0, vp.y / 720.0), 0.5))
	return clampf(s, 0.5, 2.0)


static func team_color(team: int, nation_color: Color) -> Color:
	## Barwa strony na mapie / w interfejsie z uwzględnieniem ustawień kolorów.
	## team 0 = strona gracza, 1 = przeciwnik, < 0 = neutralni (bez zmian).
	if team < 0:
		return nation_color
	if friend_foe:
		return FRIEND if team == 0 else FOE
	var idx := -1
	for i in Battle.TEAM_COLORS.size():
		var c: Color = Battle.TEAM_COLORS[i]
		if absf(c.r - nation_color.r) + absf(c.g - nation_color.g) + absf(c.b - nation_color.b) < 0.03:
			idx = i
			break
	if colorblind and idx >= 0 and idx < CB_COLORS.size():
		return CB_COLORS[idx]
	if nation_color.get_luminance() < 0.22:
		# zbyt ciemna barwa (Prusy) ginie na mapie i pod obrysem - rozjaśniony łupkowy szary
		return Color(0.40, 0.42, 0.50)
	return nation_color
