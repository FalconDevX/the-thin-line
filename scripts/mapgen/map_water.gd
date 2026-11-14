class_name MapWater
extends RefCounted
## Sieć wodna poza głównymi rzekami: strumienie i mokradła wynikające z rzeźby terenu.
##
## Główne rzeki ustala rodzaj mapy (dzielą armie - to element rozgrywki) i to one żłobią doliny w mapie wysokości.
## Tutaj powstaje reszta:
##   - strumienie: źródło na wyżej położonym terenie, bieg po największym spadku z lekką bezwładnością i
##     zakolami, ujście do rzeki, jeziora, innego strumienia albo poza mapę. Strumień, który utknie w niecce
##     bez odpływu, kończy się mokradłem. W rozgrywce strumień jest płycizną (jak bród): da się go przejść
##     wszędzie, tylko wolniej - nie odcina więc żadnej części pola.
##   - mokradła: pole "bagienności" z szumu jest przesuwane wysokością - niziny i dna dolin robią się
##     podmokłe, wzniesienia wysychają. Bagna układają się więc wzdłuż wód, a nie losowo po mapie.

const STEP := 40.0
const OCC := 60.0            # oczko siatki zajętości (łączenie strumieni, odsuwanie osad)


static func trace_streams(t: Terrain, land: MapLandform, cfg: MapGenConfig) -> void:
	## Każdy strumień to najtańsza droga od źródła do odpływu po siatce, na której wysoko położony teren jest drogi:
	## woda trzyma się więc den dolin, omija garby i nie zatacza pętli. Komórki zajęte przez wcześniejsze strumienie
	## są tanie - kolejne strumienie wpadają w nie i powstają dopływy.
	var want := roundi(t.map_size.x * t.map_size.y / (3300.0 * 3300.0) * cfg.river_frequency)
	if want <= 0:
		return
	const G := 64.0
	var gw := ceili(t.map_size.x / G)
	var gh := ceili(t.map_size.y / G)
	var grid := AStarGrid2D.new()
	grid.region = Rect2i(0, 0, gw, gh)
	grid.cell_size = Vector2(G, G)
	grid.offset = Vector2(G, G) * 0.5
	grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ALWAYS
	grid.update()
	var wander := FastNoiseLite.new()
	wander.seed = randi()
	wander.frequency = 0.0035
	for y in gh:
		for x in gw:
			var c := Vector2((x + 0.5) * G, (y + 0.5) * G)
			var cost := 1.0 + 22.0 * maxf(0.0, land.height_at(c) - 0.22) + 2.4 * (wander.get_noise_2d(c.x, c.y) * 0.5 + 0.5)
			if t.mount_d[t._ci(c)] > Terrain.MOUNT_T * 255.0 - 20.0:
				cost += 30.0
			grid.set_point_weight_scale(Vector2i(x, y), cost)
	var bend := FastNoiseLite.new()
	bend.seed = randi()
	bend.frequency = 0.006
	var sources: Array = []
	var tries := 0
	while t.streams.size() < want and tries < want * 14:
		tries += 1
		var p := Vector2(randf_range(650.0, t.map_size.x - 650.0), randf_range(650.0, t.map_size.y - 650.0))
		if land.height_at(p) < 0.55 or t._lake_wet(p) or t.mount_d[t._ci(p)] > Terrain.MOUNT_T * 255.0 - 20.0:
			continue
		var crowded := false
		for s in sources:
			if (s as Vector2).distance_to(p) < 1000.0:
				crowded = true
				break
		if crowded or near_stream(t, p, 5):
			continue
		var outlet := _outlet(t, p)
		var ca := Vector2i(clampi(int(p.x / G), 0, gw - 1), clampi(int(p.y / G), 0, gh - 1))
		var cb := Vector2i(clampi(int(outlet.x / G), 0, gw - 1), clampi(int(outlet.y / G), 0, gh - 1))
		var path := grid.get_id_path(ca, cb)
		if path.size() < 8:
			continue
		# bieg kończy się tam, gdzie woda trafia na jezioro, rzekę albo inny strumień
		var cells: Array = []
		var joined := false
		for c in path:
			var q := Vector2((c.x + 0.5) * G, (c.y + 0.5) * G)
			cells.append(c)
			if t._lake_wet(q) or t.stream_cells.has(_key(q)) or (not t.rivers.is_empty() and t.river_distance(q) < 45.0):
				joined = true
				break
		if not joined and cells.size() == path.size():
			joined = true                          # doszedł do odpływu (krawędź mapy / rzeka)
		if cells.size() < 9:
			continue
		var ctrl := PackedVector2Array()
		for k in range(0, cells.size(), 2):
			ctrl.append(Vector2((cells[k].x + 0.5) * G, (cells[k].y + 0.5) * G))
		var last := Vector2((cells[cells.size() - 1].x + 0.5) * G, (cells[cells.size() - 1].y + 0.5) * G)
		if ctrl[ctrl.size() - 1] != last:
			ctrl.append(last)
		ctrl[0] = p
		var pts := _curve(ctrl)
		# drobne zakola: boczne wychylenie rosnące od źródła, zerowe przy ujściu
		for k in range(1, pts.size() - 1):
			var tan := (pts[k + 1] - pts[k - 1]).normalized()
			var fade := minf(1.0, float(mini(k, pts.size() - 1 - k)) / 6.0)
			pts[k] += tan.orthogonal() * bend.get_noise_2d(pts[k].x, pts[k].y) * 52.0 * fade * cfg.river_meander
		land.carve_now(pts, 150.0, 0.045 * cfg.hill_intensity)     # strumień żłobi własną dolinkę
		sources.append(pts[0])
		for q in pts:
			t.stream_cells[_key(q)] = true
		for c in cells:
			grid.set_point_weight_scale(c, 0.35)
		t.streams.append([pts, randf_range(15.0, 22.0), joined])


static func _curve(ctrl: PackedVector2Array) -> PackedVector2Array:
	## Krzywa Catmulla-Roma przez punkty kontrolne, próbkowana co ok. 40 jednostek.
	if ctrl.size() < 3:
		return ctrl
	var out := PackedVector2Array()
	var m := ctrl.size()
	for s in m - 1:
		var p0 := ctrl[maxi(s - 1, 0)]
		var p1 := ctrl[s]
		var p2 := ctrl[s + 1]
		var p3 := ctrl[mini(s + 2, m - 1)]
		var steps := maxi(1, roundi(p1.distance_to(p2) / STEP))
		for q in steps:
			var u := float(q) / steps
			out.append(0.5 * ((2.0 * p1) + (p2 - p0) * u + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * u * u
				+ (3.0 * p1 - p0 - 3.0 * p2 + p3) * u * u * u))
	out.append(ctrl[m - 1])
	return out


static func _outlet(t: Terrain, p: Vector2) -> Vector2:
	## Dokąd woda stąd w końcu spłynie: najbliższy punkt rzeki, a gdy mapa nie ma rzeki - najbliższa krawędź.
	var best := INF
	var out := p
	for r in t.rivers:
		var pts: PackedVector2Array = r[0]
		for i in range(0, pts.size(), 3):
			var d := p.distance_squared_to(pts[i])
			if d < best:
				best = d
				out = pts[i]
	if best < INF:
		return out
	var cands := [Vector2(-200.0, p.y), Vector2(t.map_size.x + 200.0, p.y), Vector2(p.x, -200.0), Vector2(p.x, t.map_size.y + 200.0)]
	for c in cands:
		var d: float = p.distance_squared_to(c)
		if d < best:
			best = d
			out = c
	return out


static func _key(p: Vector2) -> Vector2i:
	return Vector2i(int(p.x / OCC), int(p.y / OCC))


static func near_stream(t: Terrain, p: Vector2, cells := 3) -> bool:
	var c := _key(p)
	for dy in range(-cells, cells + 1):
		for dx in range(-cells, cells + 1):
			if t.stream_cells.has(c + Vector2i(dx, dy)):
				return true
	return false


static func shape_wetlands(t: Terrain, land: MapLandform, cfg: MapGenConfig) -> void:
	## Przesuwa pole bagienności wysokością terenu i dokłada mokradła w nieckach, gdzie kończą się strumienie.
	var step := int(MapLandform.HCELL / Terrain.CELL)
	for hy in land.hh - 1:
		for hx in land.hw - 1:
			var p := Vector2((hx + 0.5) * MapLandform.HCELL, (hy + 0.5) * MapLandform.HCELL)
			var hgt := land.height_at(p)
			var d := int(clampf((0.42 - hgt) * 260.0, -40.0, 55.0) * cfg.wetland_coverage)
			if d == 0:
				continue
			for dy in step:
				var y := hy * step + dy
				if y >= t.h:
					break
				for dx in step:
					var x := hx * step + dx
					if x >= t.w:
						break
					var i := y * t.w + x
					t.swamp_d[i] = clampi(t.swamp_d[i] + d, 0, 255)
	var edge := FastNoiseLite.new()
	edge.seed = randi()
	edge.frequency = 0.012
	var thr := t.swamp_t * 255.0
	for m in t.marsh_spots:
		var c: Vector2 = m[0]
		var r: float = m[1]
		var rc := int(r * 1.3 / Terrain.CELL) + 1
		var cx := int(c.x / Terrain.CELL)
		var cy := int(c.y / Terrain.CELL)
		for y in range(maxi(0, cy - rc), mini(t.h, cy + rc + 1)):
			for x in range(maxi(0, cx - rc), mini(t.w, cx + rc + 1)):
				var q := Vector2((x + 0.5) * Terrain.CELL, (y + 0.5) * Terrain.CELL)
				var d := q.distance_to(c) / r + edge.get_noise_2d(q.x, q.y) * 0.35
				if d < 1.0:
					var i := y * t.w + x
					t.swamp_d[i] = maxi(t.swamp_d[i], int(lerpf(thr + 45.0, thr + 3.0, d * d)))
