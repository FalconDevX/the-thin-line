class_name MapGenConfig
extends Resource
## Parametry generatora pola bitwy w jednym miejscu (edytowalne w inspektorze: data/map_generation.tres).
## Ten sam zestaw parametrów + to samo ziarno = ta sama mapa. Rozmiar mapy i rodzaj pola bitwy
## (rzeki, góry, wielki las) wybiera się w menu gry - patrz Battle.MAP_SIZES i Terrain.MAP_TYPES.

const PATH := "res://data/map_generation.tres"

## Ziarno mapy. 0 = losowe przy każdej bitwie (wypisywane w konsoli, żeby dało się je powtórzyć).
## Z linii poleceń: `-- --seed 12345`. W grze sieciowej obowiązuje ziarno hosta.
@export var map_seed := 0

@export_group("Rzeźba terenu")
## Wysokość wzgórz i głębokość dolin (0 = płasko).
@export_range(0.0, 2.0, 0.05) var hill_intensity := 1.0
## Udział drobnych pagórków i fałd w stosunku do dużych form.
@export_range(0.3, 2.0, 0.05) var terrain_roughness := 1.0
## Siła cieniowania rzeźby na mapie (tylko wygląd).
@export_range(0.0, 2.0, 0.05) var relief_shading := 1.0

@export_group("Pokrycie terenu")
## Lesistość: przesuwa próg lasu ustawiony przez rodzaj mapy.
@export_range(0.0, 2.0, 0.05) var forest_density := 1.0
## Ile ziemi poza okolicą wsi i dróg jest pod uprawą.
@export_range(0.0, 2.0, 0.05) var agricultural_density := 1.0
## Drzewa poza lasem: żywopłoty, szpalery między polami, aleje, samotne drzewa.
@export_range(0.0, 2.0, 0.05) var vegetation_density := 1.0

## Zagęszczenie drzew w lesie (1 = zwarty las, mniej = prześwietlony).
@export_range(0.3, 1.5, 0.05) var tree_density := 1.0
## Wielkość działek rolnych (mnożnik szerokości zagonów i długości pól).
@export_range(0.5, 2.5, 0.05) var field_size := 1.0
## Ile nizin i den dolin jest podmokłych (0 = bez dodatkowych mokradeł).
@export_range(0.0, 2.0, 0.05) var wetland_coverage := 1.0

@export_group("Osady i drogi")
## Gęstość wsi (miasta są stałe - od nich zależy rozgrywka).
@export_range(0.3, 2.0, 0.05) var settlement_density := 1.0
## Ile dróg ponad niezbędne minimum (drzewo rozpinające) i ile dróg polnych.
@export_range(0.0, 2.0, 0.05) var road_density := 1.0

@export_group("Rzeki")
## Krętość rzek. Liczbę rzek ustala rodzaj mapy (rzeka dzieli armie - to element rozgrywki).
@export_range(0.0, 2.0, 0.05) var river_meander := 1.0
## Ile strumieni spływa z wyżej położonego terenu (0 = żadnego). Strumienie są płytkie - da się je przejść.
@export_range(0.0, 3.0, 0.1) var river_frequency := 1.0
## Szerokość głównych rzek (mnożnik). Szersza rzeka = dłuższy most i szerszy bród.
@export_range(0.6, 1.8, 0.05) var river_width := 1.0


static func load_config() -> MapGenConfig:
	var cfg: MapGenConfig = null
	if ResourceLoader.exists(PATH):
		cfg = load(PATH) as MapGenConfig
	if cfg == null:
		cfg = MapGenConfig.new()
	return cfg


static func cli_seed() -> int:
	var args := OS.get_cmdline_user_args()
	var i := args.find("--seed")
	if i >= 0 and i + 1 < args.size():
		return int(args[i + 1])
	return 0
