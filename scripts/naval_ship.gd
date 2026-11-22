extends Node2D
## Okręt żaglowy widziany z góry (bitwa morska). Dziób = lokalne +x, lewa burta = -y, prawa = +y.
## Rysowany w całości kodem: kadłub w barwach epoki, pokład, działa z odrzutem, maszty, żagle brasowane
## do wiatru, olinowanie, bandera i marynarze. Logika: żegluga zależna od wiatru, salwy burtowe, uszkodzenia.

enum State { ACTIVE, STRUCK, SINKING }

const CLASSES := {
	"brig": {"label": "Brig-sloop", "guns": 18, "side_guns": 9, "len": 92.0, "beam": 25.0, "masts": 2, "decks": 1,
		"hull": 520.0, "crew": 120, "speed": 105.0, "turn": 0.52, "reload": 9.0, "shot": 0.75},
	"frigate": {"label": "Frigate", "guns": 38, "side_guns": 14, "len": 132.0, "beam": 33.0, "masts": 3, "decks": 1,
		"hull": 1050.0, "crew": 300, "speed": 98.0, "turn": 0.40, "reload": 11.0, "shot": 1.0},
	"third": {"label": "Ship of the line", "guns": 74, "side_guns": 15, "len": 168.0, "beam": 45.0, "masts": 3, "decks": 2,
		"hull": 2100.0, "crew": 640, "speed": 82.0, "turn": 0.29, "reload": 13.0, "shot": 1.25},
	"first": {"label": "First-rate", "guns": 104, "side_guns": 17, "len": 196.0, "beam": 53.0, "masts": 3, "decks": 3,
		"hull": 3000.0, "crew": 850, "speed": 74.0, "turn": 0.24, "reload": 14.5, "shot": 1.4},
}
const AMMO_NAMES := ["Round shot", "Chain shot", "Grapeshot"]
const AMMO_RANGE := [1400.0, 1050.0, 640.0]
const SAIL_NAMES := ["Sails furled", "Battle sails", "Full sail"]
const NOGO := 0.87          # ok. 50 st. od linii wiatru - bliżej okręt nie pójdzie
const TRAVERSE := 0.38      # o ile działa dają się odchylić od prostopadłej do burty
const SINK_TIME := 16.0
const K := 2.6               # skala rysunku: marynarz ma wielkość żołnierza z bitwy lądowej
const DECK_K := 0.68        # szerokość pokładu względem kadłuba (reszta to burty widziane z góry)

var battle: Node2D
var team := 0
var cls := "frigate"
var data: Dictionary
var ship_name := ""
var selected := false
var state := State.ACTIVE
var gone := false

var length := 100.0     # wymiary w układzie okrętu (rysunek); w świecie: wlen, wbeam
var beam := 30.0
var wlen := 260.0
var wbeam := 78.0
var speed := 0.0
var sail_set := 2           # rozkaz: 0 zwinięte, 1 bojowe, 2 pełne
var sail_now := 2.0         # ile żagli faktycznie stoi (płynnie)
var hull := 1.0
var hull_max := 1.0
var sails := 100.0
var crew := 1.0
var crew_max := 1.0
var masts_up: Array[bool] = []
var reload := [0.0, 0.0]    # lewa, prawa burta: sekundy do gotowości
var reload_full := [1.0, 1.0]
var ammo := 0
var hold_fire := false
var dest := Vector2.INF
var final_heading := NAN
var target: Node2D = null   # rozkaz ataku
var tack := 1.0
var sink_t := 0.0
var ai := false
var _ai_t := 0.0

var hull_col := Color(0.09, 0.08, 0.08)
var stripe_col := Color(0.82, 0.62, 0.22)
var deck_col := Color(0.72, 0.56, 0.36)
var sail_col := Color(0.93, 0.89, 0.76)
var carriage_col := Color(0.55, 0.16, 0.12)

var _slots: PackedFloat32Array      # położenie dział wzdłuż kadłuba (t: 0 rufa .. 1 dziób)
var _recoil: Array = [PackedFloat32Array(), PackedFloat32Array()]
var _pending: Array = []            # zaplanowane wystrzały salwy: [czas, burta, działo, odchylenie]
var _planks: Array = []
var _mast_t: PackedFloat32Array
var _yard_ang := 0.0
var _s_pos := PackedVector2Array()  # marynarze (lokalnie)
var _s_tgt := PackedVector2Array()
var _s_wait := PackedFloat32Array()
var _s_kind := PackedByteArray()    # 0 marynarz, 1 oficer, 2 żołnierz piechoty morskiej
var _holes: PackedVector2Array      # dziury w żaglach (u wzdłuż rei, v w głąb wybrzuszenia)
var wake: Array = []                # ślad torowy: [punkt, wiek, szerokość]
var _wake_t := 0.0
var _fire_t := 0.0                  # pożar / dym z uszkodzonego kadłuba
var _rng := RandomNumberGenerator.new()


func setup(p_battle: Node2D, p_team: int, p_cls: String, p_name: String, look: Dictionary) -> void:
	battle = p_battle
	team = p_team
	cls = p_cls
	data = CLASSES[cls]
	ship_name = p_name
	length = data["len"]
	beam = data["beam"]
	wlen = length * K
	wbeam = beam * K
	scale = Vector2(K, K)
	hull_max = data["hull"]
	hull = hull_max
	crew_max = float(data["crew"])
	crew = crew_max
	hull_col = look.get("hull", hull_col)
	stripe_col = look.get("stripe", stripe_col)
	carriage_col = look.get("carriage", carriage_col)
	deck_col = look.get("deck", deck_col)
	_rng.seed = p_name.hash()
	var n: int = data["side_guns"]
	_slots.resize(n)
	for i in n:
		_slots[i] = lerpf(0.13, 0.80, float(i) / (n - 1))
	for s in 2:
		var rc := PackedFloat32Array()
		rc.resize(n)
		_recoil[s] = rc
	_mast_t = PackedFloat32Array([0.20, 0.47, 0.75]) if int(data["masts"]) == 3 else PackedFloat32Array([0.36, 0.72])
	for i in _mast_t.size():
		masts_up.append(true)
	# deski pokładu: odcinki wzdłuż kadłuba, przycięte do obrysu
	var y := -beam * 0.5 * DECK_K + 1.3
	while y < beam * 0.5 * DECK_K:
		var t0 := -1.0
		var t1 := -1.0
		for k in 41:
			var t := k / 40.0
			if hw(t) * DECK_K > absf(y) + 0.4:
				if t0 < 0.0:
					t0 = t
				t1 = t
		if t0 >= 0.0 and t1 > t0:
			_planks.append([y, tx(t0) + 1.0, tx(t1) - 1.0])
		y += 2.6
	# załoga na pokładzie: obsługa dział + wachta krążąca po pokładzie, oficerowie na rufie
	var count := clampi(int(crew_max / 13.0), 9, 62)
	for i in count:
		var kind := 0
		if i < 2 + count / 20:
			kind = 1
		elif i < 2 + count / 20 + count / 7:
			kind = 2
		_s_kind.append(kind)
		var p := _deck_point(kind)
		_s_pos.append(p)
		_s_tgt.append(p)
		_s_wait.append(_rng.randf_range(0.0, 4.0))
	for i in 26:
		_holes.append(Vector2(_rng.randf_range(-0.9, 0.9), _rng.randf_range(0.15, 0.85)))
	reload_full = [float(data["reload"]), float(data["reload"])]


func tx(t: float) -> float:
	return (t - 0.5) * length


func hw(t: float) -> float:
	## Połowa szerokości kadłuba w miejscu t (0 = rufa, 1 = dziób).
	var b := beam * 0.5
	if t < 0.0 or t > 1.0:
		return 0.0
	if t < 0.3:
		return b * lerpf(0.70, 1.0, smoothstep(0.0, 0.3, t))
	if t < 0.6:
		return b
	var u := (t - 0.6) / 0.4
	return b * pow(maxf(0.0, 1.0 - u * u), 0.6)


func contains_local(p: Vector2, grow := 0.0) -> bool:
	var t := p.x / length + 0.5
	return t >= -grow / length and t <= 1.0 + grow / length and absf(p.y) < hw(clampf(t, 0.02, 0.97)) + grow


func forward() -> Vector2:
	return Vector2.from_angle(rotation)


func crew_frac() -> float:
	return crew / crew_max


func hull_frac() -> float:
	return hull / hull_max


func sails_frac() -> float:
	return sails / 100.0


func alive() -> bool:
	return state == State.ACTIVE and not gone


func side_ready(side: int) -> float:
	return 1.0 - clampf(float(reload[side]) / maxf(float(reload_full[side]), 0.01), 0.0, 1.0)


func _deck_point(kind: int) -> Vector2:
	var t := _rng.randf_range(0.04, 0.22) if kind == 1 else (_rng.randf_range(0.03, 0.3) if kind == 2 else _rng.randf_range(0.1, 0.9))
	var w := hw(t) * DECK_K - 2.2
	var yy := _rng.randf_range(-w, w)
	if kind == 0 and _rng.randf() < 0.6:
		yy = signf(yy) * (w - _rng.randf_range(2.0, 6.0))   # większość przy działach
	return Vector2(tx(t), yy)


# ------------------------------------------------------------------ rozkazy

func order_move(p: Vector2, heading := NAN) -> void:
	if state != State.ACTIVE:
		return
	dest = p
	final_heading = heading
	target = null


func order_attack(t: Node2D) -> void:
	if state != State.ACTIVE:
		return
	target = t
	dest = Vector2.INF
	final_heading = NAN


func order_halt() -> void:
	dest = Vector2.INF
	target = null
	final_heading = NAN


# ------------------------------------------------------------------ żegluga

static func wind_factor(off_wind: float) -> float:
	## off_wind: kąt między kursem a kierunkiem, W KTÓRYM wieje wiatr (0 = z wiatrem, PI = pod wiatr).
	var a := absf(off_wind)
	var pts := [[0.0, 0.82], [0.9, 1.0], [1.57, 0.92], [2.27, 0.55], [2.6, 0.12], [PI, 0.04]]
	for i in range(1, pts.size()):
		if a <= pts[i][0]:
			return lerpf(pts[i - 1][1], pts[i][1], (a - pts[i - 1][0]) / (pts[i][0] - pts[i - 1][0]))
	return 0.04


func sailable(h: float) -> float:
	## Kurs możliwy do utrzymania: jeśli `h` leży za blisko linii wiatru, okręt idzie ostro na wiatr właściwym halsem.
	var upwind: float = battle.wind_angle + PI
	var diff := angle_difference(upwind, h)
	if absf(diff) >= NOGO:
		return h
	if absf(diff) > 0.2:
		tack = signf(diff)
	return upwind + tack * NOGO * 1.04


func desired() -> Array:
	## [kurs, żagle 0..2] wynikające z rozkazu.
	if state != State.ACTIVE:
		return [rotation, 0.0]
	if target != null and (not is_instance_valid(target) or not target.alive()):
		target = null
	if target != null:
		return _engage(target)
	if dest != Vector2.INF:
		var to := dest - position
		var d := to.length()
		if d < maxf(60.0, wlen * 0.35):
			dest = Vector2.INF
			return [rotation if is_nan(final_heading) else final_heading, 0.0]
		var want := 2.0 if d > 600.0 else 1.0
		return [sailable(to.angle()), want]
	if not is_nan(final_heading):
		if absf(angle_difference(rotation, final_heading)) < 0.06:
			final_heading = NAN
		else:
			return [final_heading, 0.35]
	return [rotation, 0.0]


func _engage(t: Node2D) -> Array:
	var to: Vector2 = t.position - position
	var d := to.length()
	var b := to.angle()
	var rng_d: float = AMMO_RANGE[ammo]
	var pref := rng_d * 0.55
	if d > rng_d * 0.92:
		var lead: Vector2 = t.position + t.forward() * t.speed * minf(d / maxf(speed + 30.0, 30.0), 12.0) * 0.5
		return [sailable((lead - position).angle()), 2.0]
	# w zasięgu: ustawić się burtą - ten z dwóch kursów prostopadłych, do którego bliżej i który da się żeglować
	var o1 := b + PI * 0.5
	var o2 := b - PI * 0.5
	var c1 := absf(angle_difference(rotation, o1)) + (1.2 if absf(angle_difference(battle.wind_angle + PI, o1)) < NOGO else 0.0)
	var c2 := absf(angle_difference(rotation, o2)) + (1.2 if absf(angle_difference(battle.wind_angle + PI, o2)) < NOGO else 0.0)
	var h := o1 if c1 <= c2 else o2
	var toward := angle_difference(h, b)
	if d > pref * 1.25:
		h += signf(toward) * 0.5
	elif d < pref * 0.6:
		h -= signf(toward) * 0.4
	return [sailable(h), 1.0 if d < pref * 1.3 else 2.0]


func step(dt: float) -> void:
	if gone:
		return
	_update_crew(dt)
	for s in 2:
		var rc: PackedFloat32Array = _recoil[s]
		for i in rc.size():
			if rc[i] > 0.0:
				rc[i] = maxf(0.0, rc[i] - dt * 1.6)
		_recoil[s] = rc
	if state == State.SINKING:
		sink_t += dt
		speed = maxf(0.0, speed - 8.0 * dt)
		position += forward() * speed * dt
		rotation += 0.02 * dt
		if _rng.randf() < dt * 4.0:
			battle.add_splash(to_global(Vector2(_rng.randf_range(-0.5, 0.5) * length, _rng.randf_range(-0.6, 0.6) * beam)), 0.7)
		if sink_t >= SINK_TIME:
			gone = true
			visible = false
		queue_redraw()
		return
	if ai and state == State.ACTIVE:
		_ai_t -= dt
		if _ai_t <= 0.0:
			_ai_t = 1.5 + _rng.randf()
			_ai_think()
	var want := desired()
	var want_sail := minf(float(want[1]), float(sail_set))
	if state != State.ACTIVE:
		want_sail = 0.0
	sail_now = move_toward(sail_now, want_sail, dt * 0.45)
	var wf := wind_factor(angle_difference(battle.wind_angle, rotation))
	var sail_k := clampf(sail_now, 0.0, 1.0) * 0.6 + clampf(sail_now - 1.0, 0.0, 1.0) * 0.4
	var mast_k := lerpf(0.2, 1.0, sails_frac())
	var top: float = float(data["speed"]) * wf * sail_k * mast_k * battle.wind_force * (0.8 if hull_frac() < 0.35 else 1.0)
	speed = move_toward(speed, top, (10.0 if top > speed else 8.0) * dt)
	var rate: float = float(data["turn"]) * (0.3 + 0.7 * clampf(speed / (float(data["speed"]) * 0.6), 0.0, 1.0))
	rotation += clampf(angle_difference(rotation, float(want[0])), -rate * dt, rate * dt)
	position += forward() * speed * dt
	_avoid(dt)
	position = position.clamp(Vector2(60, 60), battle.sea_size - Vector2(60, 60))
	# brasowanie rej do wiatru
	var wl: Vector2 = Vector2.from_angle(battle.wind_angle - rotation)
	var ya := wrapf(wl.orthogonal().angle() - PI * 0.5, -PI * 0.5, PI * 0.5)
	_yard_ang = lerp_angle(_yard_ang, clampf(ya, -0.62, 0.62), 1.0 - exp(-1.5 * dt))
	# ślad torowy
	_wake_t -= dt
	if _wake_t <= 0.0 and speed > 6.0:
		_wake_t = 0.16
		wake.append([to_global(Vector2(-length * 0.46, 0)), 0.0, wbeam * 0.5])
	for w in wake:
		w[1] += dt
	while not wake.is_empty() and wake[0][1] > 6.0:
		wake.pop_front()
	# salwy
	for s in 2:
		if reload[s] > 0.0:
			reload[s] = maxf(0.0, float(reload[s]) - dt)
	var k := 0
	while k < _pending.size():
		var ps: Array = _pending[k]
		ps[0] -= dt
		if ps[0] <= 0.0:
			_shoot(ps[1], ps[2], ps[3])
			_pending.remove_at(k)
		else:
			k += 1
	if state == State.ACTIVE and not hold_fire:
		for s in 2:
			if reload[s] <= 0.0:
				var aim: Variant = _find_aim(s)
				if aim != null:
					fire_side(s, aim)
	# pożar na mocno poszarpanym okręcie
	if hull_frac() < 0.4 and state != State.SINKING:
		_fire_t -= dt
		if _fire_t <= 0.0:
			_fire_t = 0.25
			battle.add_smoke(to_global(Vector2(_rng.randf_range(-0.2, 0.3) * length, 0)), battle.wind_vec() * 30.0, 20.0, 4.0, 0.25)
	queue_redraw()


func _avoid(dt: float) -> void:
	## Okręty nie wchodzą w siebie: rozpychanie kadłubów i odbicie kursu przed dziobem.
	for o in battle.ships:
		if o == self or o.gone:
			continue
		var d: Vector2 = position - o.position
		var dist := d.length()
		var min_d: float = (wlen + o.wlen) * 0.30
		if dist < min_d and dist > 0.01:
			position += d / dist * (min_d - dist) * minf(1.0, 3.0 * dt)
			speed *= 1.0 - 0.6 * dt
		elif dist < min_d * 2.4 and speed > 4.0:
			var ahead := forward().dot(-d / dist)
			if ahead > 0.6:
				rotation += signf(forward().cross(d)) * float(data["turn"]) * 0.8 * dt


func _ai_think() -> void:
	var best: Node2D = null
	var bd := INF
	for o in battle.ships:
		if o.team != team and o.alive():
			var d: float = position.distance_to(o.position) * (0.75 if o == target else 1.0)
			if d < bd:
				bd = d
				best = o
	target = best
	if best == null:
		return
	sail_set = 2
	# amunicja: z bliska kartacze po załodze słabego przeciwnika, na uciekającego - łańcuchy, zwykle kule
	if bd < 520.0 and best.crew_frac() < 0.5:
		ammo = 2
	elif bd > 850.0 and best.speed > speed + 6.0 and best.sails_frac() > 0.5:
		ammo = 1
	else:
		ammo = 0


# ------------------------------------------------------------------ ogień

func _find_aim(side: int) -> Variant:
	## Punkt na najbliższym wrogim okręcie w polu ostrzału burty (null, gdy nic nie ma albo swoi zasłaniają).
	var sy := -1.0 if side == 0 else 1.0
	var rng_d: float = AMMO_RANGE[ammo]
	var best: Variant = null
	var bd := INF
	for o in battle.ships:
		if o.team == team or not o.alive():
			continue
		if position.distance_to(o.position) > rng_d + o.wlen:
			continue
		for u in [0.0, -0.33, 0.33]:
			var wp: Vector2 = o.to_global(Vector2(u * o.length, 0))
			var lp := to_local(wp)
			if lp.y * sy <= 0.0:
				continue
			var d := lp.length() * K
			if d > rng_d or absf(atan2(lp.x, absf(lp.y))) > TRAVERSE:
				continue
			if d < bd and not _blocked(wp, d):
				bd = d
				best = wp
	return best


func _blocked(wp: Vector2, d: float) -> bool:
	var dir := (wp - position) / maxf(d, 0.01)
	for o in battle.ships:
		if o == self or o.team != team or o.gone:
			continue
		var rel: Vector2 = o.position - position
		var along := rel.dot(dir)
		if along > 0.0 and along < d and absf(rel.cross(dir)) < o.wlen * 0.4:
			return true
	return false


func fire_side(side: int, aim: Variant = null) -> void:
	## Salwa burtowa: działa strzelają kolejno od dziobu do rufy. `aim` (punkt świata) pozwala lekko dociągnąć lufy.
	if state != State.ACTIVE or reload[side] > 0.0:
		return
	var sy := -1.0 if side == 0 else 1.0
	var off := 0.0
	if aim != null:
		var lp := to_local(aim as Vector2)
		off = clampf(atan2(lp.x, absf(lp.y)), -TRAVERSE, TRAVERSE) * -sy
	var total := int(data["guns"]) / 2
	total = maxi(1, ceili(total * clampf(crew_frac() * 1.3, 0.3, 1.0)))
	var n := _slots.size()
	for i in total:
		var slot := n - 1 - (i % n)
		var tier := i / n
		_pending.append([(i % n) * 0.075 + tier * 0.18 + _rng.randf() * 0.06, side, slot, off])
	var rl: float = float(data["reload"]) / clampf(crew_frac(), 0.35, 1.0) * [1.0, 1.1, 0.9][ammo] * _rng.randf_range(0.92, 1.08)
	reload[side] = rl
	reload_full[side] = rl


func _shoot(side: int, slot: int, off: float) -> void:
	if state == State.SINKING:
		return
	var sy := -1.0 if side == 0 else 1.0
	var t := _slots[slot]
	var muzzle := to_global(Vector2(tx(t), sy * (hw(t) + 2.5)))
	var ang := rotation + sy * PI * 0.5 + off + _rng.randfn(0.0, 0.034)
	var rc: PackedFloat32Array = _recoil[side]
	rc[slot] = 1.0
	_recoil[side] = rc
	battle.spawn_ball(self, muzzle, ang, ammo, float(data["shot"]))


func take_hit(ball_dir: Vector2, local_p: Vector2, kind: int, power: float) -> void:
	if state == State.SINKING or gone:
		return
	var rake := absf(ball_dir.dot(forward())) > 0.82   # ostrzał wzdłużny: kula przelatuje przez cały pokład
	match kind:
		0:
			hull -= 8.0 * power * (1.5 if rake else 1.0)
			crew -= _rng.randf_range(0.0, 1.6) * power * (2.5 if rake else 1.0)
			sails -= 0.25 * power
		1:
			hull -= 3.0 * power
			crew -= 0.3
			sails -= 1.0 * power * (1.4 if rake else 1.0)
		2:
			hull -= 2.0 * power
			crew -= _rng.randf_range(1.5, 4.0) * power * (2.0 if rake else 1.0)
			sails -= 0.4
	crew = maxf(crew, 0.0)
	sails = maxf(sails, 0.0)
	battle.add_splinters(to_global(local_p), -ball_dir, 5 if kind == 0 else 2)
	# maszty padają, gdy takielunek jest w strzępach: najpierw jeden, potem kolejne
	var up := 0
	for m in masts_up:
		up += 1 if m else 0
	var should := ceili(sails_frac() * masts_up.size() - 0.15)
	if up > maxi(should, 0):
		var cands: Array = []
		for i in masts_up.size():
			if masts_up[i]:
				cands.append(i)
		masts_up[cands[_rng.randi() % cands.size()]] = false
		battle.message("%s has lost a mast!" % ship_name, team)
	if hull <= 0.0:
		hull = 0.0
		state = State.SINKING
		sink_t = 0.0
		target = null
		battle.message("%s is sinking!" % ship_name, team)
		battle.on_ship_lost(self)
	elif state == State.ACTIVE and (crew < crew_max * 0.22 or (hull < hull_max * 0.15 and _rng.randf() < 0.05)):
		state = State.STRUCK
		target = null
		dest = Vector2.INF
		_pending.clear()
		battle.message("%s has struck her colours!" % ship_name, team)
		battle.on_ship_lost(self)


func _update_crew(dt: float) -> void:
	var show := int(ceil(_s_pos.size() * clampf(crew_frac(), 0.0, 1.0)))
	for i in show:
		var p := _s_pos[i]
		var d := _s_tgt[i] - p
		if d.length() > 0.6:
			_s_pos[i] = p + d.normalized() * minf(d.length(), 7.0 * dt)
		else:
			_s_wait[i] -= dt
			if _s_wait[i] <= 0.0:
				_s_wait[i] = _rng.randf_range(1.5, 7.0)
				_s_tgt[i] = _deck_point(_s_kind[i])


# ------------------------------------------------------------------ rysowanie

func _hull_poly(k: float, cut := 0.0) -> PackedVector2Array:
	var pts := PackedVector2Array()
	const N := 22
	for i in N + 1:
		var t := lerpf(cut, 1.0 - cut * 0.6, float(i) / N)
		pts.append(Vector2(tx(t), hw(t) * k))
	for i in range(N, -1, -1):
		var t := lerpf(cut, 1.0 - cut * 0.6, float(i) / N)
		if hw(t) * k > 0.05:
			pts.append(Vector2(tx(t), -hw(t) * k))
	return pts


func _poly(pts: PackedVector2Array, col: Color) -> void:
	if pts.size() >= 3 and Geometry2D.triangulate_polygon(pts).size() >= 3:
		draw_colored_polygon(pts, col)


func _draw() -> void:
	if gone:
		return
	var z: float = battle.cam.zoom.x
	var detail := z > 0.2
	var a := 1.0
	if state == State.SINKING:
		var s := sink_t / SINK_TIME
		a = 1.0 - s * s
		modulate = Color(lerpf(1.0, 0.45, s), lerpf(1.0, 0.6, s), lerpf(1.0, 0.75, s), a)
	var wl: Vector2 = Vector2.from_angle(battle.wind_angle - rotation)   # wiatr w układzie okrętu
	var sh_off := Vector2(3.0, 4.5).rotated(-rotation)                   # cień zawsze w tę samą stronę świata
	if selected:
		var ring := PackedVector2Array()
		for i in 49:
			ring.append(Vector2(cos(i * TAU / 48.0) * length * 0.64, sin(i * TAU / 48.0) * beam * 1.05))
		draw_polyline(ring, Color(1.0, 0.86, 0.4, 0.9), 1.6 / maxf(z, 0.1) / K, true)
	# cień kadłuba na wodzie
	var shp := _hull_poly(1.04)
	for i in shp.size():
		shp[i] += sh_off * 0.8
	_poly(shp, Color(0.0, 0.03, 0.06, 0.28))
	# burty: pasy w barwach epoki (czarny kadłub, jasne pasy wzdłuż pokładów działowych)
	_poly(_hull_poly(1.0), hull_col)
	var decks: int = data["decks"]
	var band := (1.0 - DECK_K - 0.05) / float(decks * 2)
	var k := 1.0 - band * 0.6
	var stripe_k: Array = []
	for dck in decks:
		_poly(_hull_poly(k, 0.012), stripe_col)
		stripe_k.append(k)
		k -= band
		_poly(_hull_poly(k, 0.02), hull_col)
		k -= band
	# rzędy dział: lufy wystające z furt na każdym pasie (szachownica), a najniższy pokład - poza obrys burty
	var half_slot := (_slots[1] - _slots[0]) * 0.5
	for r in stripe_k.size():
		var kk: float = stripe_k[r]
		for i in _slots.size():
			var t := _slots[i] + (half_slot if r % 2 == 1 else 0.0)
			for sy in [-1.0, 1.0]:
				draw_line(Vector2(tx(t), sy * hw(t) * (kk - band * 1.1)), Vector2(tx(t), sy * (hw(t) * kk + 1.2)), Color(0.05, 0.05, 0.06), 1.3)
	if decks >= 2:
		for i in _slots.size() - 1:
			var t := _slots[i] + (half_slot if decks % 2 == 0 else 0.0)
			for sy in [-1.0, 1.0]:
				draw_line(Vector2(tx(t), sy * hw(t) * 0.95), Vector2(tx(t), sy * (hw(t) + 3.4)), Color(0.1, 0.1, 0.11), 1.6)
				draw_line(Vector2(tx(t) - 0.3, sy * (hw(t) + 0.4)), Vector2(tx(t) - 0.3, sy * (hw(t) + 3.2)), Color(0.36, 0.36, 0.38, 0.8), 0.4)
	# pokład
	_poly(_hull_poly(DECK_K, 0.03), deck_col)
	if detail:
		for pl in _planks:
			draw_line(Vector2(pl[1], pl[0]), Vector2(pl[2], pl[0]), Color(0.3, 0.2, 0.1, 0.28), 0.5)
	# rufówka i dziobówka (jaśniejsze deski), luki, szalupa, kabestan, koło sterowe
	var qd := PackedVector2Array()
	for i in 7:
		var t := lerpf(0.035, 0.24, i / 6.0)
		qd.append(Vector2(tx(t), hw(t) * DECK_K * 0.97))
	for i in range(6, -1, -1):
		var t := lerpf(0.035, 0.24, i / 6.0)
		qd.append(Vector2(tx(t), -hw(t) * DECK_K * 0.97))
	_poly(qd, Color(deck_col.lightened(0.12), 0.8))
	draw_line(Vector2(tx(0.24), -hw(0.24) * DECK_K), Vector2(tx(0.24), hw(0.24) * DECK_K), Color(0.25, 0.16, 0.08, 0.7), 0.9)
	draw_line(Vector2(tx(0.83), -hw(0.83) * DECK_K), Vector2(tx(0.83), hw(0.83) * DECK_K), Color(0.25, 0.16, 0.08, 0.6), 0.8)
	if detail:
		var gw := beam * 0.16
		for gt in ([0.33, 0.6] if _mast_t.size() == 3 else [0.52]):
			var gr := Rect2(tx(gt) - gw * 0.6, -gw * 0.5, gw * 1.2, gw)
			draw_rect(gr, Color(0.2, 0.13, 0.07))
			for q in 3:
				draw_line(gr.position + Vector2(gr.size.x * (q + 1) / 4.0, 0), gr.position + Vector2(gr.size.x * (q + 1) / 4.0, gr.size.y), Color(0.5, 0.36, 0.2), 0.4)
		if cls != "brig":
			var bx := tx(0.40)
			var bl := length * 0.085
			var bw := beam * 0.11
			var boat := PackedVector2Array([Vector2(bx - bl, -bw), Vector2(bx + bl * 0.5, -bw), Vector2(bx + bl, 0), Vector2(bx + bl * 0.5, bw), Vector2(bx - bl, bw)])
			_poly(boat, Color(0.86, 0.8, 0.66))
			boat.append(boat[0])
			draw_polyline(boat, Color(0.25, 0.17, 0.1), 0.6)
			for q in 3:
				draw_line(Vector2(bx - bl * 0.6 + q * bl * 0.5, -bw), Vector2(bx - bl * 0.6 + q * bl * 0.5, bw), Color(0.4, 0.28, 0.16), 0.5)
		draw_circle(Vector2(tx(0.66), 0), 1.8, Color(0.3, 0.2, 0.1))
		draw_arc(Vector2(tx(0.13), 0), 2.0, 0, TAU, 10, Color(0.3, 0.19, 0.08), 0.7)
		draw_line(Vector2(tx(0.13), -2.6), Vector2(tx(0.13), 2.6), Color(0.3, 0.19, 0.08), 0.5)
	# działa górnego pokładu (z odrzutem po strzale)
	var gun_l := 6.5
	for side in 2:
		var sy := -1.0 if side == 0 else 1.0
		var rc: PackedFloat32Array = _recoil[side]
		for i in _slots.size():
			var t := _slots[i]
			var edge := hw(t) * DECK_K
			var yb := sy * (edge - 4.6 - rc[i] * 3.0)
			var x := tx(t)
			if detail:
				draw_rect(Rect2(x - 1.7, minf(yb, yb + sy * 4.2), 3.4, 4.2), carriage_col)
			draw_line(Vector2(x, yb + sy * 0.6), Vector2(x, yb + sy * (0.6 + gun_l)), Color(0.07, 0.07, 0.08), 1.5 if detail else 2.0)
	# załoga
	if detail and state != State.SINKING:
		var show := int(ceil(_s_pos.size() * clampf(crew_frac(), 0.0, 1.0)))
		var marine := Color(0.75, 0.12, 0.1) if team == 1 else Color(0.14, 0.2, 0.5)
		for i in show:
			var p := _s_pos[i]
			var kind := _s_kind[i]
			var body := Color(0.86, 0.86, 0.82) if kind == 0 else (Color(0.1, 0.13, 0.3) if kind == 1 else marine)
			if kind == 0 and i % 3 == 0:
				body = Color(0.3, 0.42, 0.62)   # pasiaste / niebieskie koszule
			draw_circle(p, 1.35, body)
			draw_circle(p, 0.7, Color(0.16, 0.12, 0.1) if kind != 1 else Color(0.05, 0.05, 0.06))
	# olinowanie: wanty z masztów do burt, sztagi między masztami
	var bow_tip := Vector2(length * 0.5 + length * 0.19, 0)
	if detail:
		var rig := Color(0.12, 0.09, 0.07, 0.55)
		for mi in _mast_t.size():
			if not masts_up[mi]:
				continue
			var mp := Vector2(tx(_mast_t[mi]), 0)
			for q in 3:
				var tt := _mast_t[mi] - 0.02 - q * 0.022
				for sy in [-1.0, 1.0]:
					draw_line(mp, Vector2(tx(tt), sy * hw(tt) * 0.98), rig, 0.45)
			var nxt := bow_tip if mi == _mast_t.size() - 1 else Vector2(tx(_mast_t[mi + 1]), 0)
			draw_line(mp, nxt, rig, 0.45)
	draw_line(Vector2(length * 0.5 - 3.0, 0), bow_tip, Color(0.36, 0.24, 0.12), 1.8)
	# żagle
	var n := _yard_dir().orthogonal()
	if n.dot(wl) < 0.0:
		n = -n
	var fill: float = clampf(battle.wind_force, 0.4, 1.3)
	for mi in _mast_t.size():
		var mp := Vector2(tx(_mast_t[mi]), 0)
		if not masts_up[mi]:
			# złamany maszt: kikut i drzewce z płótnem zwisające za burtę
			draw_circle(mp, 1.8, Color(0.3, 0.2, 0.1))
			var fall := Vector2(0.25, 1.0 if mi % 2 == 0 else -1.0).normalized() * beam * 0.95
			draw_line(mp, mp + fall, Color(0.34, 0.23, 0.12), 1.6)
			_poly(PackedVector2Array([mp + fall * 0.45, mp + fall * 1.05, mp + fall * 0.9 + Vector2(7, 0), mp + fall * 0.5 + Vector2(6, 0)]), Color(sail_col.darkened(0.2), 0.8))
			continue
		var main_k := 1.0 if mi == _mast_t.size() - 2 or _mast_t.size() == 2 and mi == 0 else (0.9 if mi == _mast_t.size() - 1 else 0.78)
		var yard_w := beam * 0.98 * main_k
		var course := clampf(sail_now - 1.0, 0.0, 1.0)      # dolne żagle stoją dopiero przy pełnych
		var tops := clampf(sail_now, 0.0, 1.0)
		var bulge := length * 0.062 * fill
		_sail(mp, yard_w, bulge * 1.0, course, n, sh_off, mi, detail)
		_sail(mp + n * bulge * 0.25 * tops, yard_w * 0.74, bulge * 0.8, tops, n, sh_off, mi + 3, detail)
		draw_circle(mp, 1.9, Color(0.3, 0.2, 0.1))
	# kliwry na bukszprycie i bezan na rufie
	var fore := Vector2(tx(_mast_t[_mast_t.size() - 1]), 0)
	if masts_up[masts_up.size() - 1] and sail_now > 0.3:
		var lee := Vector2(0, signf(wl.y) if absf(wl.y) > 0.1 else 1.0)
		_poly(PackedVector2Array([bow_tip, fore + Vector2(2, 0), (bow_tip + fore) * 0.5 + lee * length * 0.035 * fill]), Color(sail_col, 0.95))
		_poly(PackedVector2Array([bow_tip - Vector2(length * 0.06, 0), fore + Vector2(length * 0.05, 0), (bow_tip + fore) * 0.5 + lee * length * 0.02 * fill]), Color(sail_col.darkened(0.06), 0.95))
	if masts_up[0] and sail_now > 0.3 and _mast_t.size() == 3:
		var mz := Vector2(tx(_mast_t[0]), 0)
		var gaff := Vector2(-1.0, clampf(wl.y, -0.5, 0.5)).normalized() * length * 0.15
		_poly(PackedVector2Array([mz, mz + gaff, mz + gaff + Vector2(0, signf(gaff.y + 0.001) * 2.2), mz + Vector2(0, signf(gaff.y + 0.001) * 1.2)]), sail_col)
		draw_line(mz, mz + gaff, Color(0.34, 0.23, 0.12), 0.8)
	# bandera na rufie (łopocze z wiatrem); biała = okręt się poddał
	var staff := Vector2(-length * 0.5 - 1.0, 0)
	var tm: float = battle.sim_time
	var fl := 12.0 if detail else 20.0
	var fw := 6.5 if detail else 11.0
	var f1 := staff + wl * fl + wl.orthogonal() * sin(tm * 7.0 + position.x) * 1.4
	var cols: Array = [Color(0.95, 0.95, 0.95)] if state == State.STRUCK else battle.flag_colors(team)
	var perp := wl.orthogonal() * fw * 0.5
	for ci in cols.size():
		var u0 := float(ci) / cols.size()
		var u1 := float(ci + 1) / cols.size()
		_poly(PackedVector2Array([staff.lerp(f1, u0) - perp, staff.lerp(f1, u1) - perp, staff.lerp(f1, u1) + perp, staff.lerp(f1, u0) + perp]), cols[ci])
	if team == 1 and state != State.STRUCK:
		_poly(PackedVector2Array([staff - perp, staff.lerp(f1, 0.42) - perp, staff.lerp(f1, 0.42), staff]), Color(0.12, 0.16, 0.45))
		draw_line(staff - perp * 0.5, staff.lerp(f1, 0.42) - perp * 0.5, Color(0.95, 0.95, 0.95), 0.8)


func _yard_dir() -> Vector2:
	return Vector2(0, 1).rotated(_yard_ang)


func _sail(mp: Vector2, half_w: float, bulge: float, set_k: float, n: Vector2, sh_off: Vector2, seed_i: int, detail: bool) -> void:
	## Żagiel rejowy z góry: reja i wybrzuszone płótno po zawietrznej. set_k = 0: zwinięty na rei.
	var yd := _yard_dir()
	var a := mp - yd * half_w
	var b := mp + yd * half_w
	if set_k > 0.05:
		var c := mp + n * bulge * 2.0 * set_k
		var pts := PackedVector2Array([a])
		const N := 9
		for i in N + 1:
			var u := float(i) / N
			pts.append(b.lerp(c, u).lerp(c.lerp(a, u), u))
		var shadow := pts.duplicate()
		for i in shadow.size():
			shadow[i] += sh_off
		_poly(shadow, Color(0.05, 0.03, 0.02, 0.22))
		_poly(pts, sail_col)
		if detail:
			for q in range(1, 5):
				var u := q / 5.0
				var top := a.lerp(b, 1.0 - u)
				draw_line(top, b.lerp(c, u).lerp(c.lerp(a, u), u), Color(0.6, 0.55, 0.42, 0.55), 0.4)
			# dziury po kulach i łańcuchach
			var holes := int((1.0 - sails_frac()) * 8.0)
			for h in holes:
				var hv := _holes[(seed_i * 5 + h) % _holes.size()]
				draw_circle(mp + yd * hv.x * half_w * 0.8 + n * bulge * hv.y * set_k * (1.0 - hv.x * hv.x), 1.3, Color(0.1, 0.12, 0.14, 0.75))
		pts.append(a)
		draw_polyline(pts, Color(0.45, 0.4, 0.3, 0.8), 0.5)
	else:
		draw_line(a, b, Color(sail_col.darkened(0.08)), 2.2)
	draw_line(a, b, Color(0.36, 0.25, 0.13), 1.1)
