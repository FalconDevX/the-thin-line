class_name MapRoads
extends RefCounted
## Sieć dróg pola bitwy.
##
## 1. Graf: osady są węzłami. Krawędzie to drzewo rozpinające (żadna osada nie jest odcięta) uzupełnione
##    krawędziami grafu Gabriela (sąsiedzi "bez nikogo pomiędzy") - sieć ma oczka, ale drogi się nie krzyżują.
## 2. Klasy: trakty łączą miasta (i przechodzą przez wsie leżące po drodze), drogi wiejskie łączą resztę,
##    drogi polne odchodzą od nich w pola i urywają się.
## 3. Przebieg: każda krawędź jest prowadzona algorytmem A* po siatce kosztów - stromo, mokro, przez las
##    i przez rzekę jest drogo, po istniejącej drodze tanio. Dlatego drogi obchodzą wzgórza, wspólnie
##    korzystają z mostów i zbiegają się w rozwidlenia zamiast biec równolegle.
## 4. Kształt: ścieżka z siatki jest przerzedzana i wygładzana krzywą Catmulla-Roma.
##
## Wynik trafia do Terrain.roads (polilinie co ~55 jednostek, jak dotąd) i Terrain.road_class.

const G := 60.0              # oczko siatki kosztów
const MAJOR := 0             # trakt między miastami
const MINOR := 1             # droga wiejska
const TRACK := 2             # droga polna
const WIDTHS := [42.0, 32.0, 18.0]

var t: Terrain
var land: MapLandform
var cfg: MapGenConfig
var gw := 0
var gh := 0
var _grid: AStarGrid2D
var _weight := PackedFloat32Array()
var _used := PackedByteArray()      # 1 = komórką biegnie już jakaś droga
var _river := PackedByteArray()


func build(terrain: Terrain, landform: MapLandform, config: MapGenConfig) -> void:
	t = terrain
	land = landform
	cfg = config
	_build_grid()
	var edges := _site_graph()
	for e in edges:
		_route_edge(e[0], e[1], e[2])
	_farm_tracks()


# ------------------------------------------------------------------ siatka kosztów

func _cell(p: Vector2) -> Vector2i:
	return Vector2i(clampi(int(p.x / G), 0, gw - 1), clampi(int(p.y / G), 0, gh - 1))


func _centre(c: Vector2i) -> Vector2:
	return Vector2((c.x + 0.5) * G, (c.y + 0.5) * G)


func _build_grid() -> void:
	gw = ceili(t.map_size.x / G)
	gh = ceili(t.map_size.y / G)
	_grid = AStarGrid2D.new()
	_grid.region = Rect2i(0, 0, gw, gh)
	_grid.cell_size = Vector2(G, G)
	_grid.offset = Vector2(G, G) * 0.5
	_grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
	_grid.default_compute_heuristic = AStarGrid2D.HEURISTIC_EUCLIDEAN
	_grid.default_estimate_heuristic = AStarGrid2D.HEURISTIC_EUCLIDEAN
	_grid.update()
	_weight.resize(gw * gh)
	_used.resize(gw * gh)
	_river.resize(gw * gh)
	for r in t.rivers:
		var pts: PackedVector2Array = r[0]
		var rc := int((float(r[1]) * 0.5 + 50.0) / G) + 1
		for p in pts:
			var c := _cell(p)
			for y in range(maxi(0, c.y - rc), mini(gh, c.y + rc + 1)):
				for x in range(maxi(0, c.x - rc), mini(gw, c.x + rc + 1)):
					_river[y * gw + x] = 1
	# drogi nie biegną po linijce nawet na równinie: łagodny szum kosztu każe im się wić
	var wander := FastNoiseLite.new()
	wander.seed = randi()
	wander.frequency = 0.0016
	wander.fractal_octaves = 2
	var forest_thr := t.forest_t * 255.0
	var mount_thr := Terrain.MOUNT_T * 255.0 - 6.0
	var swamp_thr := t.swamp_t * 255.0
	for y in gh:
		for x in gw:
			var c := Vector2((x + 0.5) * G, (y + 0.5) * G)
			var i := y * gw + x
			if t._lake_wet(c):
				_grid.set_point_solid(Vector2i(x, y))
				continue
			var ci := t._ci(c)
			var cost := 1.0 + 1.3 * (wander.get_noise_2d(c.x, c.y) * 0.5 + 0.5)
			cost += 9.0 * land.slope_at(c)
			if t.forest_d[ci] > forest_thr:
				cost += 1.1
			if t.swamp_d[ci] > swamp_thr:
				cost += 4.0
			if t.mount_d[ci] > mount_thr:
				cost += 12.0
			if _river[i] == 1:
				cost += 16.0                    # most kosztuje - ale się opłaca, gdy objazd jest długi
			var edge := minf(minf(c.x, c.y), minf(t.map_size.x - c.x, t.map_size.y - c.y))
			if edge < 320.0:
				cost += 5.0
			_weight[i] = cost
			_grid.set_point_weight_scale(Vector2i(x, y), cost)


# ------------------------------------------------------------------ graf osad

func _site_graph() -> Array:
	## Zwraca krawędzie [a, b, klasa] w kolejności budowy: najpierw trakty, potem drogi wiejskie od najkrótszych.
	var n := t.sites.size()
	var pos: Array = []
	for s in t.sites:
		pos.append(s[0])
	var keep := {}
	# drzewo rozpinające (Prim)
	var in_tree := {0: true}
	while in_tree.size() < n:
		var best := INF
		var ba := -1
		var bb := -1
		for a in in_tree:
			for b in n:
				if in_tree.has(b):
					continue
				var d: float = (pos[a] as Vector2).distance_squared_to(pos[b])
				if d < best:
					best = d
					ba = a
					bb = b
		if bb < 0:
			break
		in_tree[bb] = true
		keep[Vector2i(mini(ba, bb), maxi(ba, bb))] = true
	# oczka sieci: krawędzie grafu Gabriela, nie za długie
	var max_len := 2600.0 + 1400.0 * cfg.road_density
	for a in n:
		for b in range(a + 1, n):
			var key := Vector2i(a, b)
			if keep.has(key):
				continue
			var d2: float = (pos[a] as Vector2).distance_squared_to(pos[b])
			if d2 > max_len * max_len:
				continue
			var mid: Vector2 = ((pos[a] as Vector2) + (pos[b] as Vector2)) * 0.5
			var ok := true
			for k in n:
				if k != a and k != b and mid.distance_squared_to(pos[k]) < d2 * 0.25:
					ok = false
					break
			if ok and randf() < 0.55 + 0.3 * cfg.road_density:
				keep[key] = true
	# trakty: najkrótsze połączenia miast po grafie (przez wsie leżące po drodze)
	var astar := AStar2D.new()
	for i in n:
		astar.add_point(i, pos[i])
	for key in keep:
		astar.connect_points(key.x, key.y)
	var cities: Array = []
	for i in n:
		if t.sites[i][1]:
			cities.append(i)
	var major := {}
	var linked := {}
	if cities.size() > 1:
		linked[cities[0]] = true
		while linked.size() < cities.size():      # drzewo rozpinające samych miast
			var best := INF
			var ba := -1
			var bb := -1
			for a in linked:
				for b in cities:
					if linked.has(b):
						continue
					var d: float = (pos[a] as Vector2).distance_squared_to(pos[b])
					if d < best:
						best = d
						ba = a
						bb = b
			linked[bb] = true
			var path := astar.get_id_path(ba, bb)
			for k in path.size() - 1:
				major[Vector2i(mini(path[k], path[k + 1]), maxi(path[k], path[k + 1]))] = true
	var out: Array = []
	for key in keep:
		out.append([key.x, key.y, MAJOR if major.has(key) else MINOR])
	out.sort_custom(func(x: Array, y: Array) -> bool:
		if x[2] != y[2]:
			return x[2] < y[2]
		return (pos[x[0]] as Vector2).distance_squared_to(pos[x[1]]) < (pos[y[0]] as Vector2).distance_squared_to(pos[y[1]]))
	return out


# ------------------------------------------------------------------ prowadzenie drogi

func _route_edge(a: int, b: int, cls: int) -> void:
	var pa: Vector2 = t.sites[a][0]
	var pb: Vector2 = t.sites[b][0]
	var ca := _cell(pa)
	var cb := _cell(pb)
	_grid.set_point_solid(ca, false)
	_grid.set_point_solid(cb, false)
	var path := _grid.get_id_path(ca, cb)
	if path.size() < 2:
		# brak przejścia po siatce (np. osada odcięta jeziorami): zwykły łuk z objazdem wody, jak dawniej
		_add_road(t._road_avoid_lakes(t._road_curve(pa, pb)), cls)
		return
	# odcinki, które pokrywają się z istniejącą drogą, nie są budowane drugi raz - nowa droga dochodzi
	# do starej i tworzy rozwidlenie
	var n := path.size()
	var i := 0
	while i < n:
		if _used[path[i].y * gw + path[i].x] == 1:
			i += 1
			continue
		var j := i
		while j < n and _used[path[j].y * gw + path[j].x] == 0:
			j += 1
		# nowe komórki to i..j-1; doklejamy po jednej komórce starej drogi na końcach (miejsce styku)
		var pts := PackedVector2Array()
		var snap_start := i > 0
		var snap_end := j < n
		if snap_start:
			pts.append(_centre(path[i - 1]))
		for k in range(i, j):
			pts.append(_centre(path[k]))
		if snap_end:
			pts.append(_centre(path[j]))
		if not snap_start:
			pts[0] = pa
		if not snap_end:
			pts[pts.size() - 1] = pb
		if snap_start:
			pts[0] = _nearest_vertex(pts[0])
		if snap_end:
			pts[pts.size() - 1] = _nearest_vertex(pts[pts.size() - 1])
		if pts.size() >= 2 and pts[0].distance_to(pts[pts.size() - 1]) > 30.0:
			_add_road(_smooth(pts), cls)
		for k in range(i, j):
			_mark(path[k])
		i = j


func _mark(c: Vector2i) -> void:
	var i := c.y * gw + c.x
	_used[i] = 1
	_grid.set_point_weight_scale(c, minf(_weight[i], 1.6) * 0.62)


func _add_road(pts: PackedVector2Array, cls: int) -> void:
	if pts.size() < 2:
		return
	t.roads.append(pts)
	t.road_class.append(cls)


func _nearest_vertex(p: Vector2) -> Vector2:
	## Najbliższy wierzchołek już zbudowanej drogi (rozwidlenie trafia dokładnie w starą drogę).
	var best := INF
	var out := p
	for rd in t.roads:
		var rp: PackedVector2Array = rd
		for q in rp:
			var d := p.distance_squared_to(q)
			if d < best:
				best = d
				out = q
	return out if best < 220.0 * 220.0 else p


func _smooth(cells: PackedVector2Array) -> PackedVector2Array:
	## Przerzedza ścieżkę z siatki (co trzeci punkt) i prowadzi przez resztę krzywą Catmulla-Roma,
	## próbkowaną mniej więcej co 55 jednostek.
	var ctrl := PackedVector2Array()
	var n := cells.size()
	var k := 0
	while k < n - 1:
		ctrl.append(cells[k])
		k += 3
	if ctrl.size() >= 2 and ctrl[ctrl.size() - 1].distance_to(cells[n - 1]) < G * 1.6:
		ctrl.remove_at(ctrl.size() - 1)       # ostatni punkt kontrolny tuż przed końcem robiłby haczyk
	ctrl.append(cells[n - 1])
	if ctrl.size() < 3:
		return _resample(ctrl)
	var out := PackedVector2Array()
	var m := ctrl.size()
	for s in m - 1:
		var p0 := ctrl[maxi(s - 1, 0)]
		var p1 := ctrl[s]
		var p2 := ctrl[s + 1]
		var p3 := ctrl[mini(s + 2, m - 1)]
		var steps := maxi(1, roundi(p1.distance_to(p2) / 55.0))
		for q in steps:
			var u := float(q) / steps
			out.append(0.5 * ((2.0 * p1) + (p2 - p0) * u + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * u * u
				+ (3.0 * p1 - p0 - 3.0 * p2 + p3) * u * u * u))
	out.append(ctrl[m - 1])
	return out


func _resample(pts: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for s in pts.size() - 1:
		var steps := maxi(1, roundi(pts[s].distance_to(pts[s + 1]) / 55.0))
		for q in steps:
			out.append(pts[s].lerp(pts[s + 1], float(q) / steps))
	out.append(pts[pts.size() - 1])
	return out


# ------------------------------------------------------------------ drogi polne

func _farm_tracks() -> void:
	## Wąskie drogi odchodzące od traktów i dróg wiejskich w pola: lekko kręte, urywają się wśród działek.
	var base_count := t.roads.size()
	if base_count == 0:
		return
	var want := int(t.map_size.x * t.map_size.y / (2300.0 * 2300.0) * cfg.road_density)
	var drift := FastNoiseLite.new()
	drift.seed = randi()
	drift.frequency = 0.004
	var made := 0
	var tries := 0
	while made < want and tries < want * 14:
		tries += 1
		var rd: PackedVector2Array = t.roads[randi() % base_count]
		if rd.size() < 12:
			continue
		var k := randi_range(4, rd.size() - 5)
		var start := rd[k]
		if t._near_site(start, 260.0):
			continue
		var along := (rd[k + 1] - rd[k - 1]).normalized()
		var ang := along.orthogonal().angle() + randf_range(-0.45, 0.45)
		if randf() < 0.5:
			ang += PI
		var length := randf_range(380.0, 900.0)
		var pts := PackedVector2Array([start])
		var p := start
		var walked := 0.0
		var cells: Array = []
		while walked < length:
			ang += drift.get_noise_2d(p.x, p.y) * 0.22
			p += Vector2.from_angle(ang) * 50.0
			walked += 50.0
			if not _track_ok(p, walked):
				break
			pts.append(p)
			cells.append(_cell(p))
		if pts.size() < 6:
			continue
		_add_road(pts, TRACK)
		for c in cells:
			_used[c.y * gw + c.x] = 1
		t.track_ends.append(pts[pts.size() - 1])
		made += 1


func _track_ok(p: Vector2, walked: float) -> bool:
	if p.x < 450.0 or p.y < 450.0 or p.x > t.map_size.x - 450.0 or p.y > t.map_size.y - 450.0:
		return false
	var c := _cell(p)
	var i := c.y * gw + c.x
	if _grid.is_point_solid(c) or _river[i] == 1:
		return false
	if walked > 130.0 and _used[i] == 1:
		return false                               # nie wchodzi z powrotem na inną drogę
	var ci := t._ci(p)
	if t.forest_d[ci] > t.forest_t * 255.0 or t.swamp_d[ci] > t.swamp_t * 255.0 or t.mount_d[ci] > Terrain.MOUNT_T * 255.0 - 20.0:
		return false
	if land.slope_at(p) > 0.75 or t._near_site(p, 200.0):
		return false
	return true
