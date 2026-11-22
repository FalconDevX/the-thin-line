class_name Net
extends Node
## Gra sieciowa: bitwy drużynowe do 8 graczy (Francja kontra Wielka Brytania), ENet/UDP.
## Host (gracz albo serwer dedykowany bez okna) liczy całą bitwę i ~10 razy na sekundę rozsyła stan (snapshot);
## pozostali tylko wyświetlają (płynnie interpolując ruch) i odsyłają rozkazy dla SWOICH pułków.
## Każdy gracz lokalnie widzi swoją stronę jako drużynę 0 - gracze strony 1 zamieniają drużyny przy odczycie.
## Przed bitwą działa lobby: lista graczy, wybór strony, gotowość.

const PORT := 24567
const SNAP_EVERY := 0.1
const MAX_PLAYERS := 8
const LOBBY_AFTER := 20.0     # serwer dedykowany: po tylu sekundach od końca bitwy wraca do lobby

enum Role { NONE, HOST, CLIENT }

static var inst: Net
static var dedicated_args := false   # uruchomiono z --server

var role := Role.NONE
var dedicated := false      # host bez lokalnego gracza (serwer)
var connected := false      # gość: połączony z hostem
var in_match := false       # trwa bitwa sieciowa
var status := ""
var battle: Battle
var players := {}           # id -> {"name", "team", "ready"}   (team: drużyna z punktu widzenia hosta)
var settings := {}          # ustawienia bitwy hosta (do wyświetlenia w lobby)
var my_team := 0            # gość: moja drużyna wg hosta
var host_nations := [0, 1]   # nacje drużyn 0 i 1 (z punktu widzenia hosta)
var _snap_acc := 0.0
var _first_snap := true
var _swap := false          # gość strony 1: zamiana drużyn przy odczycie
var _end_t := -1.0
var _countdown := -1.0
var my_name := ""


static func ensure(tree: SceneTree) -> void:
	if inst == null:
		inst = Net.new()
		inst.name = "Net"
		tree.root.add_child.call_deferred(inst)


static func active() -> bool:
	## Trwa bitwa sieciowa (w lobby gra lokalna działa normalnie).
	return inst != null and inst.role != Role.NONE and inst.in_match and (inst.role == Role.HOST or inst.connected)


static func is_host() -> bool:
	return active() and inst.role == Role.HOST


static func is_client() -> bool:
	return active() and inst.role == Role.CLIENT


static func my_id() -> int:
	if inst == null or inst.role == Role.NONE or inst.multiplayer.multiplayer_peer == null:
		return 1
	return inst.multiplayer.get_unique_id()


static func record(e: Array) -> void:
	## Zdarzenie efektu/dźwięku dla gości: [typ, ...] (typ 8 przyjmuje też PackedVector2Array wielu wystrzałów naraz).
	if is_host():
		inst._ev_put(e)


static func server_idle() -> bool:
	## Serwer dedykowany w lobby: nie liczy żadnej bitwy.
	return inst != null and inst.role == Role.HOST and inst.dedicated and not inst.in_match


func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_on_failed)
	multiplayer.server_disconnected.connect(_on_server_lost)
	my_name = OS.get_environment("USERNAME")
	if my_name == "":
		my_name = "Player %d" % (randi() % 1000)
	_setup_auth()
	_parse_test_args()


# ------------------------------------------------------------------ testy: --autojoin IP[:port]  --netstats  --netshot S

var _t_autojoin := ""
var _t_stats := false
var _t_shot := -1.0
var _t_shot_n := 0
var _t_proto := -1
var _t_acc := 0.0
var _t_bytes := 0
var _t_pkts := 0


func _parse_test_args() -> void:
	var args := OS.get_cmdline_user_args()
	for i in args.size():
		match args[i]:
			"--autojoin": _t_autojoin = args[i + 1] if i + 1 < args.size() else "127.0.0.1"
			"--netstats": _t_stats = true
			"--netproto": _t_proto = int(args[i + 1]) if i + 1 < args.size() else 0   # test odmowy przy innej wersji
			"--netshot": _t_shot = float(args[i + 1]) if i + 1 < args.size() else 10.0
	if _t_autojoin != "":
		join_game.call_deferred(_t_autojoin)


func _t_count(bytes: int) -> void:
	_t_bytes += bytes
	_t_pkts += 1


var _t_status := ""
var _t_cat := {}


func _t_add(cat: String, v: int) -> void:
	_t_cat[cat] = int(_t_cat.get(cat, 0)) + v


func _process(delta: float) -> void:
	if (_t_autojoin != "" or _t_stats) and status != _t_status:
		_t_status = status
		print("[net] status: ", status)
	if _t_autojoin != "" and role == Role.CLIENT and connected and not in_match:
		var me: Dictionary = players.get(multiplayer.get_unique_id(), {})
		if not me.is_empty() and not me.get("ready", false):
			set_ready(true)
	if not _t_stats or not in_match or battle == null:
		return
	_t_acc += delta
	if _t_shot >= 0.0 and role == Role.CLIENT and battle.sim_time >= _t_shot:
		# zbliżenie na pierwszy pułek i dwa zrzuty w odstępie 1 s (widać ruch żołnierzy)
		if _t_shot_n == 0 and not battle.regiments.is_empty():
			battle.cam.position = battle.regiments[0].center
			battle.cam.set_zoom_instant(1.4)
		elif _t_shot_n > 0:
			var img := get_viewport().get_texture().get_image()
			if img != null:
				img.save_png("user://net_client_%d.png" % _t_shot_n)
				print("[net] screenshot user://net_client_%d.png" % _t_shot_n)
		_t_shot_n += 1
		_t_shot = battle.sim_time + 1.0
		if _t_shot_n > 2:
			_t_shot = -1.0
	if _t_acc >= 5.0:
		var soldiers := 0
		for r in battle.regiments:
			soldiers += r.s_pos.size()
		print("[net] %s t=%.1f regs=%d soldiers=%d  %.0f B/s  %.1f pkt/s  (%.2f Mbit/s)" % ["host" if role == Role.HOST else "client",
			battle.sim_time, battle.regiments.size(), soldiers, _t_bytes / _t_acc, _t_pkts / _t_acc, _t_bytes * 8.0 / _t_acc / 1e6])
		if not _t_cat.is_empty():
			print("[net]   raw per s: ", _t_cat.keys().map(func(k): return "%s=%d" % [k, int(_t_cat[k] / _t_acc)]))
			_t_cat.clear()
		_t_acc = 0.0
		_t_bytes = 0
		_t_pkts = 0


func _log(t: String) -> void:
	status = t
	if dedicated:
		print("[server] ", t)


# ------------------------------------------------------------------ łączenie

func host_game(as_server := false, port := PORT) -> void:
	stop()
	var p := ENetMultiplayerPeer.new()
	var err := p.create_server(port, MAX_PLAYERS)
	if err != OK:
		status = "Could not open port %d (error %d)" % [port, err]
		print(status)
		return
	multiplayer.multiplayer_peer = p
	role = Role.HOST
	dedicated = as_server
	players.clear()
	if not dedicated:
		players[1] = {"name": my_name, "team": 0, "ready": true}
	_update_settings()
	_log("Lobby open on port %d.  Your IP: %s" % [port, ", ".join(local_ips())])
	_broadcast_lobby()


func join_game(ip: String, port := PORT) -> void:
	stop()
	ip = ip.strip_edges()
	if ip == "":
		ip = "127.0.0.1"
	if ":" in ip:
		var parts := ip.split(":")
		ip = parts[0]
		port = int(parts[1])
	_reject_msg = ""
	var p := ENetMultiplayerPeer.new()
	var err := p.create_client(ip, port)
	if err != OK:
		status = "Could not connect (error %d)" % err
		return
	multiplayer.multiplayer_peer = p
	role = Role.CLIENT
	status = "Connecting to %s:%d..." % [ip, port]


func stop() -> void:
	if multiplayer.multiplayer_peer != null and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer):
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null
	role = Role.NONE
	connected = false
	in_match = false
	dedicated = false
	players.clear()
	status = ""
	_net_reset()


static func local_ips() -> Array:
	var out: Array = []
	for a in IP.get_local_addresses():
		if a.count(".") == 3 and not a.begins_with("127.") and not a.begins_with("169.254."):
			out.append(a)
	if out.is_empty():
		out.append("127.0.0.1")
	return out


func _update_settings() -> void:
	settings = {"size": Battle.chosen_size, "map": Battle.chosen_map, "scenario": Battle.chosen_scenario, "theme": Battle.chosen_theme,
		"nations": [int(Battle.side_nation[0]), int(Battle.side_nation[1])], "fog": Battle.fog_of_war}
	host_nations = settings["nations"]


func _on_peer_connected(id: int) -> void:
	if role != Role.HOST:
		return
	if players.size() >= MAX_PLAYERS:
		multiplayer.multiplayer_peer.disconnect_peer(id)
		return
	# nowy gracz: na stronę, gdzie jest mniej ludzi
	var cnt := [0, 0]
	for p in players.values():
		cnt[p["team"]] += 1
	players[id] = {"name": "Player %d" % (players.size() + 1), "team": 0 if cnt[0] < cnt[1] or (dedicated and cnt[0] == cnt[1]) else 1, "ready": false}
	_log("%s connected (%d players)" % [players[id]["name"], players.size()])
	_broadcast_lobby()


func _on_peer_disconnected(id: int) -> void:
	if role != Role.HOST or not players.has(id):
		return
	var p: Dictionary = players[id]
	players.erase(id)
	_log("%s left (%d players)" % [p["name"], players.size()])
	if in_match and battle != null:
		battle.player_left(id, p["team"], p["name"])
		if players.is_empty() or (not dedicated and players.size() == 1):
			# nie ma już z kim grać - host gra dalej sam z AI / serwer wraca do lobby
			if dedicated:
				end_match()
				return
			in_match = false
	_broadcast_lobby()


func _on_connected() -> void:
	connected = true
	status = "Connected - lobby"
	_r_hello.rpc_id(1, my_name)


func _on_failed() -> void:
	stop()
	status = _reject_msg if _reject_msg != "" else "Connection failed - check the address and that UDP port %d is open on the host" % PORT


func _on_server_lost() -> void:
	var was := in_match
	stop()
	status = _reject_msg if _reject_msg != "" else "Host disconnected"
	if was and battle != null and battle.result_text == "":
		battle.result_text = "DISCONNECTED"


# ------------------------------------------------------------------ lobby

@rpc("any_peer", "call_remote", "reliable")
func _r_hello(pname: String) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role == Role.HOST and players.has(id):
		players[id]["name"] = pname.strip_edges().left(20) if pname.strip_edges() != "" else players[id]["name"]
		_broadcast_lobby()


@rpc("any_peer", "call_remote", "reliable")
func _r_side(team: int) -> void:
	_set_side(multiplayer.get_remote_sender_id(), team)


@rpc("any_peer", "call_remote", "reliable")
func _r_ready(on: bool) -> void:
	var id := multiplayer.get_remote_sender_id()
	if role == Role.HOST and players.has(id) and not in_match:
		players[id]["ready"] = on
		_broadcast_lobby()


func _set_side(id: int, team: int) -> void:
	if role != Role.HOST or not players.has(id) or in_match or (id == 1 and not dedicated):
		return
	players[id]["team"] = clampi(team, 0, 1)
	players[id]["ready"] = id == 1 and not dedicated
	_broadcast_lobby()


func choose_side(team: int) -> void:
	## Wybór strony w lobby (drużyna hosta 0 albo 1). Gracz-host zawsze dowodzi drużyną 0
	## (nacje obu stron wybiera w zakładce New Battle).
	if role == Role.CLIENT and connected:
		_r_side.rpc_id(1, team)


func set_ready(on: bool) -> void:
	if role == Role.CLIENT and connected:
		_r_ready.rpc_id(1, on)


func my_lobby_entry() -> Dictionary:
	return players.get(multiplayer.get_unique_id() if role != Role.NONE else 1, {})


func _broadcast_lobby() -> void:
	if role != Role.HOST:
		return
	_update_settings()
	_r_lobby.rpc(players, settings, in_match)


@rpc("authority", "call_remote", "reliable")
func _r_lobby(p: Dictionary, s: Dictionary, running: bool) -> void:
	players = p
	settings = s
	host_nations = s.get("nations", [0, 1])
	if not running and in_match:
		in_match = false   # bitwa się skończyła - wracamy do lobby (świeża scena z otwartym lobby)
		Battle.open_lobby = true
		if battle != null:
			battle.get_tree().reload_current_scene()
	if running and not in_match:
		status = "Battle in progress - you will join the next one"
	elif not running:
		status = "Connected - lobby"


func nation_of_team(team: int) -> int:
	return int(host_nations[clampi(team, 0, 1)])


func lobby_tick(delta: float) -> void:
	## Host: odliczanie startu na serwerze dedykowanym, powrót do lobby po bitwie.
	if role != Role.HOST:
		return
	if in_match:
		if dedicated and battle != null and battle.result_text != "":
			if _end_t < 0.0:
				_end_t = 0.0
				_log("Battle over: %s. Back to lobby in %d s" % [battle.result_text, int(LOBBY_AFTER)])
			_end_t += delta
			if _end_t >= LOBBY_AFTER:
				end_match()
		return
	if not dedicated or players.is_empty():
		_countdown = -1.0
		return
	var all_ready := true
	var fr := 0
	for p in players.values():
		all_ready = all_ready and p["ready"]
		if p["team"] == 0:
			fr += 1
	if all_ready and fr > 0:
		if _countdown < 0.0:
			_countdown = 3.0
			_log("All players ready - starting in 3 s")
		_countdown -= delta
		if _countdown <= 0.0:
			_countdown = -1.0
			start_match()
	else:
		_countdown = -1.0


func end_match() -> void:
	in_match = false
	_end_t = -1.0
	for id in players:
		players[id]["ready"] = false
	_broadcast_lobby()
	if battle != null:
		battle.get_tree().reload_current_scene()


# ------------------------------------------------------------------ start bitwy

func start_match() -> void:
	## Host: losuje ziarno mapy i startuje u wszystkich bitwę z tymi samymi ustawieniami.
	if role != Role.HOST:
		return
	if players.is_empty() or (not dedicated and players.size() < 2):
		status = "Need at least one more player"
		return
	_update_settings()
	var params := settings.duplicate()
	params["seed"] = randi()
	params["players"] = players.duplicate(true)
	in_match = true
	_end_t = -1.0
	_r_start.rpc(params)
	_apply_start(params)
	_log("Battle started: %s, %s, %s - %d players" % [params["scenario"], params["map"], params["size"], players.size()])


@rpc("authority", "call_remote", "reliable")
func _r_start(params: Dictionary) -> void:
	players = params["players"]
	if not players.has(multiplayer.get_unique_id()):
		return   # dołączył w trakcie - czeka na następną bitwę
	in_match = true
	_apply_start(params)


func _apply_start(params: Dictionary) -> void:
	Battle.net_seed = int(params["seed"])
	Battle.chosen_size = str(params["size"])
	Battle.chosen_map = str(params["map"])
	Battle.chosen_theme = str(params.get("theme", Battle.chosen_theme))
	Battle.fog_of_war = bool(params.get("fog", Battle.fog_of_war))   # mgła wojny wg hosta (ta sama dla wszystkich)
	Battle.chosen_scenario = str(params["scenario"])
	host_nations = params["nations"]
	players = params["players"]
	if role == Role.CLIENT:
		my_team = int(players[multiplayer.get_unique_id()]["team"])
		_swap = my_team == 1
		Battle.side_nation = [int(host_nations[my_team]), int(host_nations[1 - my_team])]
	else:
		my_team = 0
		_swap = false
		Battle.side_nation = [int(host_nations[0]), int(host_nations[1])]
	Battle.first_launch = false
	_net_reset()
	battle = null   # nowa scena sama się zgłosi (Battle._ready)
	_snap_acc = 0.0
	_first_snap = true
	get_tree().reload_current_scene()


func team_players(team: int) -> Array:
	## Identyfikatory graczy danej drużyny (wg hosta), posortowane.
	var out: Array = []
	for id in players:
		if players[id]["team"] == team:
			out.append(id)
	out.sort()
	return out


func player_name(id: int) -> String:
	return players[id]["name"] if players.has(id) else "AI"


# ------------------------------------------------------------------ czat

var chat_log: Array = []   # [czas ms, imię, tekst, drużyna, tylko_drużyna]


func send_chat(text: String, team_only := false) -> void:
	## Wiadomość czatu: zawsze przez hosta, który rozsyła ją wszystkim (albo tylko sojusznikom).
	text = text.strip_edges().left(160)
	if text == "":
		return
	if is_host():
		_deliver_chat(1, text, team_only)
	elif is_client():
		_r_chat.rpc_id(1, text, team_only)


@rpc("any_peer", "call_remote", "reliable")
func _r_chat(text: String, team_only: bool) -> void:
	if not is_host():
		return
	var sender := multiplayer.get_remote_sender_id()
	if players.has(sender):
		_deliver_chat(sender, str(text).strip_edges().left(160), team_only)


func _deliver_chat(sender: int, text: String, team_only: bool) -> void:
	if not players.has(sender) or text == "":
		return
	var pname: String = players[sender]["name"]
	var team: int = players[sender]["team"]
	for id in players:
		if team_only and players[id]["team"] != team:
			continue
		if id == 1:
			_add_chat(pname, text, team, team_only)
		else:
			_r_chat_msg.rpc_id(id, pname, text, team, team_only)


@rpc("authority", "call_remote", "reliable")
func _r_chat_msg(pname: String, text: String, team: int, team_only: bool) -> void:
	_add_chat(pname, text, team, team_only)


func _add_chat(pname: String, text: String, team: int, team_only: bool) -> void:
	chat_log.append([Time.get_ticks_msec(), pname, text, team, team_only])
	if chat_log.size() > 60:
		chat_log.pop_front()
	UiSound.play("click")


# ------------------------------------------------------------------ rozkazy graczy

func cmd(c: Array) -> void:
	if is_client():
		_r_cmd.rpc_id(1, c)


func _own(r: Regiment, sender: int) -> bool:
	return r != null and not r.dead and r.commander == sender


@rpc("any_peer", "call_remote", "reliable")
func _r_cmd(c: Array) -> void:
	if not is_host() or battle == null or c.is_empty():
		return
	var sender := multiplayer.get_remote_sender_id()
	if not players.has(sender):
		return
	var b := battle
	match str(c[0]):
		"move":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_move(c[2], float(c[3]), int(c[4]), float(c[5]) if c.size() > 5 else -1.0, c[6] if c.size() > 6 and c[6] is PackedVector2Array else PackedVector2Array())
		"attack":
			var r := b.reg_by_id(int(c[1]))
			var t := b.reg_by_id(int(c[2]))
			if _own(r, sender) and t != null and t.team != r.team:
				r.order_attack(t, int(c[3]) if c.size() > 3 else 0)
		"halt":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_halt()
		"square":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_square(bool(c[2]))
		"wedge":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_wedge(bool(c[2]))
		"skirmish":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_skirmish(bool(c[2]))
		"fmode":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_fire_mode(int(c[2]))
		"fire":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_fire_at_will(bool(c[2]))
		"pace":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_pace(bool(c[2]))
		"ammo":
			var r := b.reg_by_id(int(c[1]))
			if _own(r, sender):
				r.order_ammo(int(c[2]))
		"recruit":
			var i := int(c[1])
			var team: int = players[sender]["team"]
			if i >= 0 and i < b.settlements.size() and b.settlements[i].faction == team and Battle.UNIT_TYPES.has(str(c[2])):
				b.recruit(b.settlements[i], str(c[2]), sender)


# ------------------------------------------------------------------ protokół stanu (wersja PROTO)
# Stan bitwy idzie surowymi pakietami (SceneMultiplayer.send_bytes), nie przez RPC:
#  - M_STATIC  (niezawodnie): pola stałe pułku (klucz, nazwa, drużyna, liczebność...) - przy pojawieniu się / zmianie
#  - M_REMOVE  (niezawodnie): pułk zniknął
#  - M_FX_REL  (niezawodnie): trupy (zostają na polu, więc nie mogą przepaść)
#  - M_HDR     (zawodnie): czas, złoto, kule; co jakiś czas osady i statystyki
#  - M_REGS    (zawodnie): pułki, które się zmieniły, pogrupowane w pakiety < PKT_MAX (zgubiony pakiet = kilka pułków)
#  - M_FX      (zawodnie): efekty i dźwięki, spakowane bajtowo
# Pułk, któremu nic się nie zmieniło, nie jest wysyłany; każdy co KEY_FRAMES klatek idzie w całości (odtworzenie po stracie).
# Gość po wczytaniu sceny prosi o pełny stan (M_SYNC_REQ) - host odsyła wszystkie M_STATIC i listę pułków (M_SYNC).

const PROTO := 2                 # wersja protokołu - inna u hosta i gościa = odmowa połączenia
const PKT_MAX := 1200            # bajtów na pakiet (poniżej MTU - bez fragmentacji)
const KEY_FRAMES := 15           # pełny stan pułku co tyle snapshotów (1,5 s)
const SOFT_FRAMES := 5           # same morale/kondycja/amunicja: najwyżej co tyle snapshotów
const CH_SNAP := 1               # kanał zawodny (uporządkowany)
const CH_REL := 2                # kanał niezawodny
enum { M_HDR = 1, M_REGS = 2, M_FX = 3, M_STATIC = 10, M_REMOVE = 11, M_SYNC = 12, M_FX_REL = 13, M_SYNC_REQ = 20 }
enum { A_HELLO = 1, A_OK = 2, A_REJECT = 3 }

var _frame := 0
var _hs := {}                    # host: net_id -> ostatnio wysłany stan pułku
var _hdr_slow := PackedByteArray()
var _hdr_slow_f := -100
var _force_key_at := -1
var _fx := StreamPeerBuffer.new()
var _fx_chunks: Array[PackedByteArray] = []
var _fx_last_shot := -1          # pozycja ostatniego zdarzenia "strzał" w _fx (łączenie z dźwiękiem muszkietu)
var _fx_last_from := Vector2.INF
var _fxr := StreamPeerBuffer.new()
var _age := {}                   # gość: net_id -> sekundy od ostatniej aktualizacji (interpolacja)
var _cref := {}                  # gość: net_id -> [klatka, PackedInt32Array] położenia odniesienia pułku
var _synced := false
var _sync_t := 0.0
var _reject_msg := ""


func _sm() -> SceneMultiplayer:
	return multiplayer as SceneMultiplayer


func _bok() -> bool:
	return battle != null and is_instance_valid(battle) and battle.is_inside_tree()


func _net_reset() -> void:
	_frame = 0
	_hs.clear()
	_hdr_slow = PackedByteArray()
	_hdr_slow_f = -100
	_force_key_at = -1
	_fx.clear()
	_fx_chunks.clear()
	_fx_last_shot = -1
	_fxr.clear()
	_age.clear()
	_cref.clear()
	_synced = false
	_sync_t = 0.0


# ---- uzgadnianie wersji (SceneMultiplayer auth: RPC nie ruszają, dopóki obie strony nie potwierdzą)

func _setup_auth() -> void:
	var sm := _sm()
	if sm == null:
		return
	sm.auth_callback = _auth_cb
	sm.auth_timeout = 5.0
	sm.peer_authenticating.connect(_on_authenticating)
	sm.peer_authentication_failed.connect(_on_auth_failed)
	sm.peer_packet.connect(_on_packet)


func _auth_msg(kind: int) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	sp.put_data("WOE".to_ascii_buffer())
	sp.put_u8(kind)
	sp.put_u16(PROTO if _t_proto < 0 else _t_proto)
	return sp.data_array


func _on_authenticating(id: int) -> void:
	if role == Role.CLIENT and id == 1:
		_sm().send_auth(1, _auth_msg(A_HELLO))


func _auth_cb(id: int, data: PackedByteArray) -> void:
	var ok_magic := data.size() >= 6 and data.slice(0, 3).get_string_from_ascii() == "WOE"
	var kind := data[3] if ok_magic else 0
	var ver := data.decode_u16(4) if ok_magic else -1
	if role == Role.HOST:
		if kind == A_HELLO and ver == PROTO:
			_sm().send_auth(id, _auth_msg(A_OK))
			_sm().complete_auth(id)
		else:
			_log("Rejected a player: game version mismatch (their protocol %s, ours %d)" % [str(ver) if ver >= 0 else "?", PROTO])
			_sm().send_auth(id, _auth_msg(A_REJECT))
			var mp := multiplayer.multiplayer_peer
			get_tree().create_timer(0.5).timeout.connect(func() -> void:
				if multiplayer.multiplayer_peer == mp and mp != null:
					mp.disconnect_peer(id))
	elif role == Role.CLIENT and id == 1:
		if kind == A_OK and ver == PROTO:
			_sm().complete_auth(1)
		else:
			_reject_msg = "Version mismatch: the host runs a different build of the game (host protocol %s, yours %d). Update both to the same version." % [str(ver) if ver >= 0 else "?", PROTO if _t_proto < 0 else _t_proto]
			status = _reject_msg
			_drop_client.call_deferred()   # nie zamykać połączenia w trakcie jego obsługi (crash ENet)


func _drop_client() -> void:
	if role != Role.CLIENT:
		return
	var m := _reject_msg if _reject_msg != "" else "Handshake failed - the host is probably running a different version of the game"
	stop()
	status = m
	print("[net] ", m)


func _on_auth_failed(id: int) -> void:
	if role == Role.CLIENT and id == 1:
		_drop_client.call_deferred()
	elif role == Role.HOST:
		_log("Player %d failed the version handshake (different game version?)" % id)


# ---- wysyłanie surowych pakietów

func _send(pkt: PackedByteArray, reliable: bool, to := 0) -> void:
	var mp := multiplayer.multiplayer_peer
	if mp == null or mp is OfflineMultiplayerPeer:
		return
	_sm().send_bytes(pkt, to, MultiplayerPeer.TRANSFER_MODE_RELIABLE if reliable else MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED,
		CH_REL if reliable else CH_SNAP)
	if _t_stats:
		_t_count(pkt.size() + 8)


static func _pack(type: int, payload: PackedByteArray) -> PackedByteArray:
	## [typ][1 = skompresowane][rozmiar u16][deflate] albo [typ][0][dane]
	var out := PackedByteArray([type, 0])
	if payload.size() > 48:
		var z := payload.compress(FileAccess.COMPRESSION_DEFLATE)
		if z.size() + 2 < payload.size():
			out[1] = 1
			out.resize(4)
			out.encode_u16(2, payload.size())
			out.append_array(z)
			return out
	out.append_array(payload)
	return out


static func _unpack(pkt: PackedByteArray) -> PackedByteArray:
	if pkt.size() < 2:
		return PackedByteArray()
	if pkt[1] & 1:
		if pkt.size() < 4:
			return PackedByteArray()
		return pkt.slice(4).decompress(pkt.decode_u16(2), FileAccess.COMPRESSION_DEFLATE)
	return pkt.slice(2)


func _send_grouped(type: int, blobs: Array, reliable: bool, to := 0) -> void:
	## Skleja bloby w pakiety mieszczące się (po kompresji) w PKT_MAX; pojedynczy blob nigdy nie jest dzielony.
	var group := PackedByteArray()
	var cnt := 0
	var start := 0
	for i in blobs.size():
		var bl: PackedByteArray = blobs[i]
		if cnt > 0 and group.size() + bl.size() > PKT_MAX * 3 / 2:
			_flush_group(type, blobs, start, i, reliable, to)
			group = PackedByteArray()
			cnt = 0
			start = i
		group.append_array(bl)
		cnt += 1
	if cnt > 0:
		_flush_group(type, blobs, start, blobs.size(), reliable, to)


func _flush_group(type: int, blobs: Array, a: int, b: int, reliable: bool, to: int) -> void:
	var raw := PackedByteArray()
	for i in range(a, b):
		raw.append_array(blobs[i])
	var pkt := _pack(type, raw)
	if pkt.size() > PKT_MAX and b - a > 1:
		var m := (a + b) / 2
		_flush_group(type, blobs, a, m, reliable, to)
		_flush_group(type, blobs, m, b, reliable, to)
		return
	_send(pkt, reliable, to)


# ---- zdarzenia (efekty, dźwięki) - kodowane od razu do bajtów

static func _put_p(sp: StreamPeerBuffer, v: Vector2) -> void:
	sp.put_u16(clampi(int(v.x * 2.0 + 0.5), 0, 65535))
	sp.put_u16(clampi(int(v.y * 2.0 + 0.5), 0, 65535))


static func _get_p(sp: StreamPeerBuffer) -> Vector2:
	var x := sp.get_u16()
	return Vector2(x, sp.get_u16()) * 0.5


func _ev_put(e: Array) -> void:
	if e.is_empty():
		return
	var t := int(e[0])
	if t == 7:
		# trup: niezawodnie, bo zostaje na polu bitwy
		_fxr.put_u8(7)
		_put_p(_fxr, e[1])
		var col: Color = e[2]
		_fxr.put_u32(col.to_rgba32())
		_fxr.put_float(float(e[3]))
		_fxr.put_u8((1 if e.size() > 4 and e[4] else 0) | (2 if e.size() > 6 and e[6] else 0))
		_fxr.put_utf8_string(str(e[5]) if e.size() > 5 else "")
		return
	if _fx.get_size() > PKT_MAX * 3 / 2:
		_fx_chunks.append(_fx.data_array)
		_fx.clear()
		_fx_last_shot = -1
	var sp := _fx
	match t:
		0:
			_fx_last_shot = sp.get_size()
			_fx_last_from = e[1]
			sp.put_u8(0)
			_put_p(sp, e[1])
			_put_p(sp, e[2])
			return
		8:
			if e[1] is PackedVector2Array:   # paczka wystrzałów naraz
				for p in (e[1] as PackedVector2Array):
					_ev_put([8, p])
				return
			if _fx_last_shot >= 0 and (e[1] as Vector2).distance_squared_to(_fx_last_from) < 0.01:
				var arr := sp.data_array   # strzał + huk muszkietu w jednym
				arr[_fx_last_shot] = 10
				sp.data_array = arr
				sp.seek(arr.size())
				_fx_last_shot = -1
				return
			sp.put_u8(8)
			_put_p(sp, e[1])
		1:
			sp.put_u8(1)
			_put_p(sp, e[1])
			var d: Vector2 = e[2]
			sp.put_half(d.x)
			sp.put_half(d.y)
		3:
			sp.put_u8(3)
			_put_p(sp, e[1])
			sp.put_half(float(e[2]) if e.size() > 2 else 1.0)
		6:
			sp.put_u8(6)
			_put_p(sp, e[1])
			sp.put_u8((1 if e[2] else 0) | (2 if e.size() > 3 and e[3] else 0))
		2, 4, 5, 9:
			sp.put_u8(t)
			_put_p(sp, e[1])
	_fx_last_shot = -1


func _fx_apply(data: PackedByteArray) -> void:
	var b := battle
	var sp := StreamPeerBuffer.new()
	sp.data_array = data
	var n := data.size()
	while sp.get_position() < n:
		var p0 := sp.get_position()
		var t := sp.get_u8()
		match t:
			0: b.effects.add_shot(_get_p(sp), _get_p(sp))
			10:
				var p := _get_p(sp)
				b.effects.add_shot(p, _get_p(sp))
				b.sfx.musket(p)
			1:
				var p := _get_p(sp)
				var dx := sp.get_half()
				b.effects.add_cannon_smoke(p, Vector2(dx, sp.get_half()))
			2: b.effects.add_impact(_get_p(sp))
			3:
				var p := _get_p(sp)
				b.effects.add_explosion(p, sp.get_half())
			4: b.effects.add_spark(_get_p(sp))
			5: b.effects.add_splash(_get_p(sp))
			6:
				var p := _get_p(sp)
				var f := sp.get_u8()
				b.effects.add_hit_blood(p, f & 1 != 0, f & 2 != 0)
			7:
				var p := _get_p(sp)
				var col := Color.hex(sp.get_u32())
				var ang := sp.get_float()
				var f := sp.get_u8()
				b.corpses.add_corpse(p, col, ang, f & 1 != 0, sp.get_utf8_string(), f & 2 != 0)
			8: b.sfx.musket(_get_p(sp))
			9: b.sfx.cannon(_get_p(sp))
			_: return
		if sp.get_position() <= p0:
			return


# ------------------------------------------------------------------ host: wysyłanie stanu

func host_tick(delta: float) -> void:
	if not is_host() or not _bok():
		return
	_snap_acc += delta
	if _snap_acc < SNAP_EVERY:
		return
	_snap_acc = 0.0
	_frame += 1
	var b := battle
	var force := _frame == _force_key_at
	var cur := {}
	var statics: Array = []
	var blobs: Array = []
	for r in b.regiments:
		var id := r.net_id
		cur[id] = true
		var st: Dictionary = _hs.get(id, {})
		if st.is_empty():
			st = {"skey": [], "n": -1, "hard": PackedByteArray(), "soft": PackedByteArray(), "soft_f": -100, "route": PackedByteArray(),
				"roles": PackedByteArray(), "praw": PackedVector2Array(), "c": Vector2.INF, "q": PackedInt32Array(), "ref": PackedInt32Array(),
				"ref_f": 0, "hpf": PackedFloat32Array(), "hp": PackedByteArray(), "aimf": PackedFloat32Array(), "aim": PackedByteArray()}
			_hs[id] = st
		var skey := [r.team, r.base_files, r.initial_count, r.commander, r.spacing, r.unit_key, r.reg_name]
		if skey != st["skey"]:
			st["skey"] = skey
			statics.append(_enc_static(r))
		var blob := _enc_reg(r, st, force or (_frame + id) % KEY_FRAMES == 0)
		if not blob.is_empty():
			blobs.append(blob)
	# pułki, które zniknęły
	var gone := PackedByteArray()
	for id in _hs.keys():
		if not cur.has(id):
			_hs.erase(id)
			var o := gone.size()
			gone.resize(o + 4)
			gone.encode_u32(o, id)
	if not statics.is_empty():
		_send_grouped(M_STATIC, statics, true)
	if not gone.is_empty():
		_send(_pack(M_REMOVE, gone), true)
	if _fxr.get_size() > 0:
		_send(_pack(M_FX_REL, _fxr.data_array), true)
		_fxr.clear()
	_send(_pack(M_HDR, _enc_header(force)), false)
	if _fx.get_size() > 0:
		_fx_chunks.append(_fx.data_array)
	if _t_stats:
		for ch in _fx_chunks:
			_t_add("B_fx", ch.size())
	for ch in _fx_chunks:
		_send_grouped(M_FX, [ch], false)
	_fx.clear()
	_fx_chunks.clear()
	_fx_last_shot = -1
	if not blobs.is_empty():
		_send_grouped(M_REGS, blobs, false)


static func _rid(r: Regiment) -> int:
	return r.net_id if r != null and not r.dead else -1


func _enc_static(r: Regiment) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	sp.put_u32(r.net_id)
	sp.put_u8(r.team)
	sp.put_utf8_string(r.unit_key)
	sp.put_utf8_string(r.reg_name)
	sp.put_float(r.center.x)
	sp.put_float(r.center.y)
	sp.put_float(r.facing)
	sp.put_u16(r.base_files)
	sp.put_u16(r.initial_count)
	sp.put_32(r.commander)
	sp.put_float(r.spacing)
	return sp.data_array


func _enc_header(force: bool) -> PackedByteArray:
	var b := battle
	var sp := StreamPeerBuffer.new()
	sp.put_u16(_frame & 0xffff)
	sp.put_float(b.sim_time)
	for a in [b.gold, b.income, b.upkeep]:
		sp.put_float(float(a[0]))
		sp.put_float(float(a[1]))
	var winner := -1
	if b.result_text == "VICTORY":
		winner = 0
	elif b.result_text == "DEFEAT":
		winner = 1
	sp.put_8(winner)
	sp.put_u16(b.balls.size())
	for bl in b.balls:
		_put_p(sp, bl["pos"])
		sp.put_half(float(bl["lift"]))
	# osady i statystyki: przy zmianie (najwyżej co SOFT_FRAMES) i co KEY_FRAMES
	var setts: Array = []
	for s in b.settlements:
		setts.append([s.faction, s.capture, s.capture_team, s.contested, s.queue])
	var slow := var_to_bytes([setts, b.stats])
	var send_slow := force or _frame % KEY_FRAMES == 0 or (slow != _hdr_slow and _frame - _hdr_slow_f >= SOFT_FRAMES)
	sp.put_u8(1 if send_slow else 0)
	if send_slow:
		_hdr_slow = slow
		_hdr_slow_f = _frame
		sp.put_u32(slow.size())
		sp.put_data(slow)
	return sp.data_array


func _enc_reg(r: Regiment, st: Dictionary, key: bool) -> PackedByteArray:
	## Blob pułku albo pusty, gdy nic się nie zmieniło (i nie czas na pełny stan).
	var n := r.s_pos.size()
	var b := battle
	# --- stan "twardy" (zmiana = wysyłamy od razu)
	var h := StreamPeerBuffer.new()
	h.put_u16(n)
	h.put_float(r.center.x)
	h.put_float(r.center.y)
	h.put_float(r.facing)
	h.put_u8(int(r.state))
	h.put_u8((1 if r._in_column else 0) | (2 if r.square else 0) | (4 if r.garrisoned else 0) | (8 if r.march_mode else 0)
		| (16 if r.slow_pace else 0) | (32 if r.skirmish else 0) | (64 if r.is_blown() else 0) | (128 if r._needs_limber else 0))
	h.put_u8(clampi(int(r.limber_u * 255.0 + 0.5), 0, 255))
	h.put_32(_rid(r.fire_target))
	h.put_32(_rid(r.attack_target))
	h.put_u8(clampi(int(r.in_water_ratio * 255.0 + 0.5), 0, 255))
	h.put_u8(r.surround_mask & 255)
	h.put_float(r.move_facing)
	h.put_u8(r._gun_ang.size())
	for g in r._gun_ang:
		h.put_half(g)
	h.put_half(r._flag_down)
	if r._flag_down > 0.0:
		h.put_float(r._flag_pos.x)
		h.put_float(r._flag_pos.y)
	var hard := h.data_array
	# --- stan "miękki" (płynnie zmienne liczby - najwyżej co SOFT_FRAMES)
	var s := StreamPeerBuffer.new()
	s.put_half(r.morale)
	s.put_half(r.stamina)
	s.put_u8(clampi(int(r.ammo_frac() * 255.0 + 0.5), 0, 255))
	s.put_half(maxf(0.0, r.flanked_until - b.sim_time))
	var soft := s.data_array
	# --- rzadko zmieniane: cel marszu i trasa; role żołnierzy
	var w := StreamPeerBuffer.new()
	w.put_float(r.move_target.x)
	w.put_float(r.move_target.y)
	w.put_u16(r.waypoints.size())
	for p in r.waypoints:
		w.put_float(p.x)
		w.put_float(p.y)
	var route := w.data_array
	var roles := r.s_role
	var n_changed := n != int(st["n"])
	# --- położenia: liczby całkowite (0,5 px) względem środka pułku; zwykle jako int8 różnice
	#     od ostatniej "klatki odniesienia" pułku (wysyłanej w całości co KEY_FRAMES albo gdy różnica > 63 px)
	var q: PackedInt32Array = st["q"]
	if n_changed or r.s_pos != st["praw"] or r.center != st["c"]:
		q = PackedInt32Array()
		q.resize(n * 2)
		var sp_ := r.s_pos
		var cx := r.center.x
		var cy := r.center.y
		for i in n:
			var v := sp_[i]
			q[i * 2] = roundi((v.x - cx) * 2.0)
			q[i * 2 + 1] = roundi((v.y - cy) * 2.0)
		st["praw"] = r.s_pos.duplicate()
		st["c"] = r.center
	var pos_changed: bool = n_changed or q != st["q"]
	# --- HP i celowanie: kwantyzacja tylko, gdy surowe wartości się zmieniły
	var hp: PackedByteArray = st["hp"]
	if n_changed or r.s_hp != st["hpf"]:
		hp = PackedByteArray()
		hp.resize(n)
		var hf := r.s_hp
		for i in n:
			hp[i] = clampi(int(hf[i]), 0, 255)
		st["hpf"] = r.s_hp.duplicate()
	var aim: PackedByteArray = st["aim"]
	if n_changed or r.s_aim != st["aimf"]:
		aim = PackedByteArray()
		aim.resize(n)
		var af := r.s_aim
		for i in n:
			aim[i] = int(fposmod(af[i], TAU) / TAU * 255.0) & 255
		st["aimf"] = r.s_aim.duplicate()
	var hp_changed: bool = hp != st["hp"]
	var aim_changed: bool = aim != st["aim"]
	var route_changed: bool = route != st["route"]
	var roles_changed: bool = roles != st["roles"]
	var hard_changed: bool = hard != st["hard"]
	var soft_due: bool = soft != st["soft"] and _frame - int(st["soft_f"]) >= SOFT_FRAMES
	if not (key or pos_changed or hp_changed or aim_changed or route_changed or roles_changed or soft_due or hard_changed):
		return PackedByteArray()
	var full := key or n_changed
	var mask := 0
	if full or route_changed:
		mask |= 1
	if full or roles_changed:
		mask |= 128
	# położenia: pełne (odniesienie) albo różnice
	var pos_part := PackedByteArray()
	if n > 0 and (full or pos_changed):
		var ref: PackedInt32Array = st["ref"]
		var dl := PackedByteArray()
		if not full and ref.size() == n * 2:
			dl.resize(n * 2)
			for i in n * 2:
				var d := q[i] - ref[i]
				if d < -127 or d > 127:
					dl = PackedByteArray()
					break
				dl[(i & 1) * n + (i >> 1)] = d & 255   # najpierw wszystkie x, potem y (lepiej się kompresuje)
		if dl.is_empty():
			mask |= 2
			pos_part.resize(2 + n * 4)
			pos_part.encode_u16(0, _frame & 0xffff)
			for i in n * 2:
				pos_part.encode_s16(2 + ((i & 1) * n + (i >> 1)) * 2, clampi(q[i], -32768, 32767))
			st["ref"] = q
			st["ref_f"] = _frame
		else:
			mask |= 64
			pos_part.resize(2)
			pos_part.encode_u16(0, int(st["ref_f"]) & 0xffff)
			pos_part.append_array(dl)
	var hp_part := _enc_bytes_delta(hp, st["hp"], full) if (full or hp_changed) else PackedByteArray()
	var aim_part := _enc_bytes_delta(aim, st["aim"], full) if (full or aim_changed) else PackedByteArray()
	if not hp_part.is_empty():
		mask |= 4 if hp_part.size() == n else 8
	if not aim_part.is_empty():
		mask |= 16 if aim_part.size() == n else 32
	var o := StreamPeerBuffer.new()
	o.put_u32(r.net_id)
	o.put_u8(mask)
	o.put_data(hard)
	o.put_data(soft)
	if mask & 1:
		o.put_data(route)
	if mask & 128:
		o.put_data(roles)
	o.put_data(pos_part)
	o.put_data(hp_part)
	o.put_data(aim_part)
	if _t_stats:
		_t_add("regs", 1)
		_t_add("regs_key", 1 if key else 0)
		_t_add("pos_ch", 1 if pos_changed else 0)
		_t_add("pos_abs", 1 if mask & 2 else 0)
		_t_add("hp_ch", 1 if hp_changed else 0)
		_t_add("aim_ch", 1 if aim_changed else 0)
		_t_add("route_ch", 1 if route_changed else 0)
		_t_add("hard_ch", 1 if hard_changed else 0)
		_t_add("B_hard", hard.size() + soft.size() + 5)
		_t_add("B_slow", (route.size() if mask & 1 else 0) + (roles.size() if mask & 128 else 0))
		_t_add("B_pos", pos_part.size())
		_t_add("B_hp", hp_part.size())
		_t_add("B_aim", aim_part.size())
	st["n"] = n
	st["hard"] = hard
	st["soft"] = soft
	st["soft_f"] = _frame
	st["route"] = route
	st["roles"] = roles.duplicate()
	st["q"] = q
	st["hp"] = hp
	st["aim"] = aim
	return o.data_array


static func _enc_bytes_delta(cur: PackedByteArray, old: PackedByteArray, full: bool) -> PackedByteArray:
	## Całość (n bajtów) albo maska bitowa zmienionych + ich wartości (gdy to krócej).
	var n := cur.size()
	if full or old.size() != n:
		return cur
	var mb := (n + 7) >> 3
	var out := PackedByteArray()
	out.resize(mb)
	var vals := PackedByteArray()
	for i in n:
		if cur[i] != old[i]:
			out[i >> 3] |= 1 << (i & 7)
			vals.append(cur[i])
	if mb + vals.size() >= n:
		return cur
	out.append_array(vals)
	return out


func _send_sync(to: int) -> void:
	## Pełny stan dla gościa, który właśnie wczytał scenę.
	var statics: Array = []
	var ids := StreamPeerBuffer.new()
	ids.put_u32(Battle.net_seed & 0xffffffff)
	ids.put_u32(battle.regiments.size())
	for r in battle.regiments:
		statics.append(_enc_static(r))
		ids.put_u32(r.net_id)
	_send_grouped(M_STATIC, statics, true, to)
	_send(_pack(M_SYNC, ids.data_array), true, to)
	_force_key_at = _frame + 3   # po chwili pełny stan wszystkich pułków (statyczne dojdą pierwsze)


# ------------------------------------------------------------------ odbiór pakietów

func _sw(t: int) -> int:
	return t if t < 0 or not _swap else 1 - t


func _swa(a: Array) -> Array:
	return [a[1], a[0]] if _swap else [a[0], a[1]]


func _on_packet(id: int, pkt: PackedByteArray) -> void:
	if pkt.size() < 2:
		return
	var type := pkt[0]
	if role == Role.HOST:
		if type == M_SYNC_REQ and is_host() and _bok() and players.has(id):
			var d := _unpack(pkt)
			if d.size() >= 4 and d.decode_u32(0) == (Battle.net_seed & 0xffffffff):
				_send_sync(id)
		return
	if _t_stats:
		_t_count(pkt.size() + 8)
	if not is_client() or not _bok() or id != 1:
		return
	var data := _unpack(pkt)
	if data.is_empty():
		return
	match type:
		M_HDR: _apply_header(data)
		M_REGS: _apply_regs(data)
		M_FX, M_FX_REL: _fx_apply(data)
		M_STATIC: _apply_statics(data)
		M_REMOVE:
			for o in range(0, data.size() - 3, 4):
				_remove_reg(data.decode_u32(o))
		M_SYNC: _apply_sync(data)


func _remove_reg(id: int) -> void:
	var b := battle
	var r := b.reg_by_id(id)
	if r == null:
		return
	r.dead = true
	r.visible = false
	b.selected.erase(r)
	b.regiments.erase(r)
	_age.erase(id)
	_cref.erase(id)


func _apply_statics(data: PackedByteArray) -> void:
	var b := battle
	var sp := StreamPeerBuffer.new()
	sp.data_array = data
	while sp.get_position() < data.size():
		var p0 := sp.get_position()
		var id := sp.get_u32()
		var team := sp.get_u8()
		var key := sp.get_utf8_string()
		var rname := sp.get_utf8_string()
		var cx := sp.get_float()
		var c := Vector2(cx, sp.get_float())
		var f := sp.get_float()
		var bf := sp.get_u16()
		var ic := sp.get_u16()
		var cmdr := sp.get_32()
		var spc := sp.get_float()
		if sp.get_position() <= p0 or sp.get_position() > data.size():
			return
		var r := b.reg_by_id(id)
		if r != null and r.dead:
			continue
		if r == null:
			r = b.spawn_remote(id, _sw(team), key, rname, c, f)
		r.base_files = bf
		r.initial_count = ic
		r.commander = cmdr
		r.spacing = spc


func _apply_sync(data: PackedByteArray) -> void:
	if data.size() < 8 or data.decode_u32(0) != (Battle.net_seed & 0xffffffff):
		return
	var keep := {}
	var cnt := data.decode_u32(4)
	for k in cnt:
		if 8 + k * 4 + 4 <= data.size():
			keep[data.decode_u32(8 + k * 4)] = true
	for i in range(battle.regiments.size() - 1, -1, -1):
		var r := battle.regiments[i]
		if not keep.has(r.net_id):
			_remove_reg(r.net_id)
	_synced = true


func _apply_header(data: PackedByteArray) -> void:
	var b := battle
	var sp := StreamPeerBuffer.new()
	sp.data_array = data
	sp.get_u16()
	var t := sp.get_float()
	b.sim_time = t
	if b.result_text == "":
		b.clock_time = t   # zegar gościa idzie za hostem i staje razem z wynikiem
	var g0 := sp.get_float()
	b.gold = _swa([g0, sp.get_float()])
	var i0 := sp.get_float()
	b.income = _swa([i0, sp.get_float()])
	var u0 := sp.get_float()
	b.upkeep = _swa([u0, sp.get_float()])
	var winner := sp.get_8()
	if winner >= 0 and b.result_text == "":
		b.result_text = "VICTORY" if _sw(winner) == 0 else "DEFEAT"
	b.balls.clear()
	for k in sp.get_u16():
		var p := _get_p(sp)
		b.balls.append({"pos": p, "lift": sp.get_half()})
	if sp.get_u8() & 1 == 0:
		return
	var sz := sp.get_u32()
	var d: Variant = bytes_to_var(data.slice(sp.get_position(), sp.get_position() + sz))
	if not (d is Array) or (d as Array).size() < 2:
		return
	var st: Dictionary = d[1]
	for k in st:
		if st[k] is Array and (st[k] as Array).size() == 2:
			b.stats[k] = _swa(st[k])
	var ss: Array = d[0]
	for i in mini(ss.size(), b.settlements.size()):
		var s := b.settlements[i]
		var e: Array = ss[i]
		var f := _sw(e[0])
		if f != s.faction:
			if not _first_snap:
				if f == 0:
					b.message("Captured %s" % s.s_name)
				elif s.faction == 0:
					b.message("%s has fallen to the enemy!" % s.s_name)
			s.set_faction(f)
		s.capture = e[1]
		s.capture_team = _sw(e[2])
		s.contested = e[3]
		s.queue = e[4]
	_first_snap = false


func _apply_regs(data: PackedByteArray) -> void:
	var b := battle
	var sp := StreamPeerBuffer.new()
	sp.data_array = data
	var size := data.size()
	while sp.get_position() < size:
		var p0 := sp.get_position()
		var id := sp.get_u32()
		var mask := sp.get_u8()
		var r := b.reg_by_id(id)
		if not _apply_reg(r if r != null and not r.dead else null, sp, mask):
			return   # nieznany układ - reszty pakietu nie da się odczytać
		if sp.get_position() <= p0:
			return


func _apply_reg(r: Regiment, sp: StreamPeerBuffer, mask: int) -> bool:
	## Czyta blob pułku; r == null: tylko przewija (pułk jeszcze nieznany - dojdzie z M_STATIC / pełnym stanem).
	var n := sp.get_u16()
	var cx := sp.get_float()
	var c := Vector2(cx, sp.get_float())
	var facing := sp.get_float()
	var state := sp.get_u8()
	var flags := sp.get_u8()
	var limber := sp.get_u8() / 255.0
	var fire_t := sp.get_32()
	var att_t := sp.get_32()
	var water := sp.get_u8() / 255.0
	var surround := sp.get_u8()
	var mfacing := sp.get_float()
	var guns := PackedFloat32Array()
	guns.resize(sp.get_u8())
	for k in guns.size():
		guns[k] = sp.get_half()
	var flag_down := sp.get_half()
	var flag_pos := Vector2.ZERO
	if flag_down > 0.0:
		var fx := sp.get_float()
		flag_pos = Vector2(fx, sp.get_float())
	var morale := sp.get_half()
	var stamina := sp.get_half()
	var ammo := sp.get_u8() / 255.0
	var flanked := sp.get_half()
	var mt := Vector2.ZERO
	var wps: Array[Vector2] = []
	var roles := PackedByteArray()
	if mask & 1:
		var mx := sp.get_float()
		mt = Vector2(mx, sp.get_float())
		for k in sp.get_u16():
			var wx := sp.get_float()
			wps.append(Vector2(wx, sp.get_float()))
	if mask & 128:
		roles = sp.get_data(n)[1] if n > 0 else PackedByteArray()
	var pos_ref := -1
	var posb := PackedByteArray()
	if mask & 2 and n > 0:
		pos_ref = sp.get_u16()
		posb = sp.get_data(n * 4)[1]
	elif mask & 64 and n > 0:
		pos_ref = sp.get_u16()
		posb = sp.get_data(n * 2)[1]
	var hp := _read_bytes_delta(sp, n, mask & 4 != 0, mask & 8 != 0)
	var aim := _read_bytes_delta(sp, n, mask & 16 != 0, mask & 32 != 0)
	if sp.get_position() > sp.get_size():
		return false
	if r == null:
		return true
	var old_c1 := r.net_c1
	r.net_fit(n)
	r.net_c0 = r.center if r.net_next.size() > 0 else c
	r.net_c1 = c
	r.center = r.net_c0
	r.facing = facing
	r.state = state
	r.morale = morale
	r._in_column = flags & 1 != 0
	r.square = flags & 2 != 0
	r.garrisoned = flags & 4 != 0
	r.march_mode = flags & 8 != 0
	r.slow_pace = flags & 16 != 0
	r.skirmish = flags & 32 != 0
	r._blown_until = battle.sim_time + 1.0 if flags & 64 != 0 else -100.0
	r._needs_limber = flags & 128 != 0
	r.limber_u = limber
	r.fire_target = battle.reg_by_id(fire_t) if fire_t >= 0 else null
	r.attack_target = battle.reg_by_id(att_t) if att_t >= 0 else null
	r.in_water_ratio = water
	r.surround_mask = surround
	r.flanked_until = battle.sim_time + flanked if flanked > 0.0 else -100.0
	r.move_facing = mfacing
	r._gun_ang = guns
	r._flag_down = flag_down
	if flag_down > 0.0:
		r._flag_pos = flag_pos
	r.stamina = stamina
	r.cartridges = ammo * Regiment.AMMO_PER_MAN * n
	if mask & 1:
		r.move_target = mt
		r.waypoints.assign(wps)
	if mask & 128 and roles.size() == n:
		r.s_role = roles
	var nxt := PackedVector2Array()
	if mask & 2 and posb.size() == n * 4:
		# pełne położenia = nowa klatka odniesienia
		var q := PackedInt32Array()
		q.resize(n * 2)
		nxt.resize(n)
		for i in n:
			var qx := posb.decode_s16(i * 2)
			var qy := posb.decode_s16((n + i) * 2)
			q[i * 2] = qx
			q[i * 2 + 1] = qy
			nxt[i] = Vector2(c.x + qx * 0.5, c.y + qy * 0.5)
		_cref[r.net_id] = [pos_ref, q]
	elif mask & 64 and posb.size() == n * 2:
		var ref: Array = _cref.get(r.net_id, [])
		if not ref.is_empty() and int(ref[0]) == pos_ref and (ref[1] as PackedInt32Array).size() == n * 2:
			var q: PackedInt32Array = ref[1]
			nxt.resize(n)
			for i in n:
				var dx := posb[i]
				var dy := posb[n + i]
				nxt[i] = Vector2(c.x + (q[i * 2] + (dx - 256 if dx > 127 else dx)) * 0.5, c.y + (q[i * 2 + 1] + (dy - 256 if dy > 127 else dy)) * 0.5)
	if nxt.is_empty() and r.net_next.size() == n and n > 0:
		# bez nowych położeń (albo zgubiona klatka odniesienia): szyk przesuwa się razem ze środkiem pułku
		nxt = Transform2D(0.0, c - old_c1) * r.net_next
	if not nxt.is_empty():
		if r.s_pos.size() == n and r.net_next.size() == n:
			r.net_prev = r.s_pos.duplicate()
		else:
			r.net_prev = nxt
			r.s_pos = nxt.duplicate()
		r.net_next = nxt
	if hp[0]:
		var vals: PackedByteArray = hp[2]
		if hp[1]:
			for i in n:
				r.s_hp[i] = vals[i]
		else:
			var m: PackedByteArray = hp[3]
			var k := 0
			for i in n:
				if m[i >> 3] & (1 << (i & 7)):
					r.s_hp[i] = vals[k]
					k += 1
	if aim[0]:
		var vals: PackedByteArray = aim[2]
		if aim[1]:
			for i in n:
				r.s_aim[i] = vals[i] / 255.0 * TAU
		else:
			var m: PackedByteArray = aim[3]
			var k := 0
			for i in n:
				if m[i >> 3] & (1 << (i & 7)):
					r.s_aim[i] = vals[k] / 255.0 * TAU
					k += 1
	r._rest_key = Vector3(INF, INF, INF)
	_age[r.net_id] = 0.0
	return true


static func _read_bytes_delta(sp: StreamPeerBuffer, n: int, full: bool, delta: bool) -> Array:
	## -> [jest, całość?, wartości, maska]
	if full:
		return [true, true, sp.get_data(n)[1] if n > 0 else PackedByteArray(), PackedByteArray()]
	if delta:
		var m: PackedByteArray = sp.get_data((n + 7) >> 3)[1]
		var cnt := 0
		for v in m:
			while v:
				cnt += v & 1
				v >>= 1
		return [true, false, sp.get_data(cnt)[1] if cnt > 0 else PackedByteArray(), m]
	return [false, false, PackedByteArray(), PackedByteArray()]


func client_tick(delta: float) -> void:
	## Płynny ruch między aktualizacjami (każdy pułk liczy czas od swojej ostatniej).
	if not is_client() or not _bok():
		return
	battle.sim_time += delta
	if not _synced:
		_sync_t -= delta
		if _sync_t <= 0.0:
			_sync_t = 1.0
			var sp := StreamPeerBuffer.new()
			sp.put_u32(Battle.net_seed & 0xffffffff)
			_send(_pack(M_SYNC_REQ, sp.data_array), true, 1)
	for r in battle.regiments:
		var nx := r.net_next
		var pv := r.net_prev
		var n := r.s_pos.size()
		var ag: float = minf(float(_age.get(r.net_id, SNAP_EVERY)) + delta, SNAP_EVERY)
		_age[r.net_id] = ag
		var a := clampf(ag / SNAP_EVERY, 0.0, 1.0)
		if nx.size() == n and pv.size() == n:
			for i in n:
				r.s_pos[i] = pv[i].lerp(nx[i], a)
		r.center = r.net_c0.lerp(r.net_c1, a)
