// SoldierKernel - wierne przeniesienie Regiment._update_soldiers (piechota i jazda) do C++.
// Komentarze opisują zachowanie tak jak w regiment.gd; tam też jest wersja zapasowa (np. dla przeglądarki).
#include "soldier_kernel.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <cmath>
#include <unordered_map>
#include <vector>

using namespace godot;

namespace {

constexpr float PI_F = 3.14159265358979323846f;
constexpr float TAU_F = 6.28318530717958647692f;

// indeksy parametrów update() - ta sama kolejność w Regiment._update_soldiers_native
enum {
	U_DT, U_CAV, U_INF, U_ROUTING, U_IN_MELEE, U_CHARGING, U_MOVING, U_IDLE, U_RETARGET, U_THROUGH, U_DISENGAGING,
	U_DISENGAGE_ON, U_DIRECT, U_SQUARE, U_CX, U_CY, U_FACING, U_SPACING, U_RANK_SPACING, U_JITTER, U_NFILES,
	U_RUN_SPEED, U_ROUT_SPEED, U_WALK_DIRECT, U_DISENGAGE_SPEED, U_CATCH_UP, U_BVX, U_BVY, U_RVX, U_RVY,
	U_BLOCK_STILL, U_FLEEX, U_FLEEY, U_HAS_FIRE, U_FCX, U_FCY, U_FIRE_SLOTS, U_SLOT_AIMS, U_COUNT
};
// indeksy parametrów rest() - Regiment._update_resting_native
enum {
	R_DT, R_FIRE_SLOTS, R_HAS_TARGET, R_FCX, R_FCY, R_SQUARE, R_FACING, R_CALM, R_INF, R_SWAP_BLOCK, R_READY_BLOCK,
	R_OFFICER, R_SINCE_VOLLEY, R_VOLLEY_WINDOW, R_UNORDERED, R_COUNT
};
// indeksy parametrów cav_settle() - Regiment._cav_settle
enum {
	C_DT, C_NEAR, C_CX, C_CY, C_FACING, C_SPACING, C_RANK_SPACING, C_JITTER, C_NF, C_WEDGE, C_FUSS_TIME, C_COUNT
};
// indeksy parametrów build_sprites() - Regiment._draw_sprites
enum {
	S_HORSE, S_NH, S_PLAIN, S_CAV, S_INF, S_POSED, S_BIG_HORSE, S_T, S_FDT, S_WALK_SPEED, S_RUN, S_MELEE_ROUT,
	S_SQUARE, S_WEDGE, S_FRONT_N, S_RELOAD_TIME, S_WORLD, S_NPOSE, S_HORSE_FRAMES, S_COUNT
};

inline float angle_diff(float from, float to) {
	// = angle_difference z Godota (fmod(2*fmod(d, TAU), TAU) - fmod(d, TAU)), bez wolnego fmod: wynik w [-PI, PI]
	float d = to - from;
	return d - TAU_F * std::floor(d * (1.0f / TAU_F) + 0.5f);
}

inline float rotate_toward(float from, float to, float delta) {
	float diff = angle_diff(from, to);
	float ad = std::fabs(diff);
	return from + std::clamp(delta, ad - PI_F, ad) * (diff >= 0.0f ? 1.0f : -1.0f);
}

inline float move_toward_f(float from, float to, float delta) {
	return std::fabs(to - from) <= delta ? to : from + (to > from ? delta : -delta);
}

inline Vector2 move_toward_v(const Vector2 &from, const Vector2 &to, float delta) {
	Vector2 vd = to - from;
	float len = vd.length();
	return (len <= delta || len < 1e-5f) ? to : from + vd / len * delta;
}

inline Vector2 limit_len(const Vector2 &v, float m) {
	float l = v.length();
	return (l > m && l > 0.0f) ? v * (m / l) : v;
}

inline float fposmod_f(float x, float y) {
	float v = std::fmod(x, y);
	if ((v < 0.0f && y > 0.0f) || (v > 0.0f && y < 0.0f)) {
		v += y;
	}
	return v;
}

inline float fract1(float x) {
	// fposmod(x, 1.0) bez fmod
	float v = x - std::floor(x);
	return v >= 1.0f ? 0.0f : v;
}

inline double fposmod_d(double x, double y) {
	double v = std::fmod(x, y);
	if ((v < 0.0 && y > 0.0) || (v > 0.0 && y < 0.0)) {
		v += y;
	}
	return v;
}

inline float file_x(int k, int f) {
	// miejsce w szeregu liczone od środka na boki (0, +1, -1, +2, ...), jak Regiment.file_x
	if (f % 2 == 1) {
		return float((k + 1) / 2) * (k % 2 == 1 ? 1.0f : -1.0f);
	}
	return (k % 2 == 1) ? (0.5f + float(k / 2)) : (-0.5f - float(k / 2));
}

inline bool P(const float *f, int k) {
	return f[k] != 0.0f;
}

// zwrot po ludzku (Regiment._human_turn): własne opóźnienie reakcji i tempo, wyhamowanie pod koniec zwrotu
inline float human_turn(float heading, float want, float rate, float dt, bool calm, const Vector2 &jit, float &re) {
	float diff = std::fabs(angle_diff(heading, want));
	if (diff < 0.06f) {
		re = 0.0f;
		return rotate_toward(heading, want, rate);
	}
	float pace = 0.72f + 0.56f * fract1(jit.y * 5.31f + jit.x * 1.7f);
	if (!calm) {
		re = 1.0f;
		return rotate_toward(heading, want, rate * pace);
	}
	if (re == 0.0f && diff > 0.4f) {
		re = -(0.03f + fract1(jit.x * 7.31f + jit.y * 3.17f) * 0.6f);
	}
	if (re < 0.0f) {
		re += dt;
		if (re < 0.0f) {
			return heading;
		}
		re = 1.0f;
	}
	return rotate_toward(heading, want, rate * pace * std::clamp(diff / 0.55f, 0.3f, 1.0f));
}

// Siatka przestrzenna (counting sort do komórek): sąsiedzi w promieniu r bez porównywania każdego z każdym.
struct Grid {
	float x0 = 0.0f, y0 = 0.0f, inv = 1.0f;
	int gw = 1, gh = 1;
	std::vector<int> start, items;

	// false = punkty nie nadają się do siatki (NaN / nieskończoność) - wołający liczy po staremu
	bool build(const Vector2 *pts, int m, float min_cell) {
		if (m <= 0) {
			return false;
		}
		float mnx = pts[0].x, mny = pts[0].y, mxx = mnx, mxy = mny;
		for (int i = 1; i < m; i++) {
			mnx = std::min(mnx, pts[i].x);
			mny = std::min(mny, pts[i].y);
			mxx = std::max(mxx, pts[i].x);
			mxy = std::max(mxy, pts[i].y);
		}
		if (!std::isfinite(mnx) || !std::isfinite(mny) || !std::isfinite(mxx) || !std::isfinite(mxy)) {
			return false;
		}
		float ex = mxx - mnx, ey = mxy - mny;
		// komórka nie mniejsza niż promień zapytania; przy rozproszonych ludziach większa (najwyżej ~m komórek)
		float cs = std::max(min_cell, std::sqrt(std::max(1.0f, ex * ey) / float(m)));
		inv = 1.0f / cs;
		x0 = mnx;
		y0 = mny;
		gw = std::min(4096, int(ex * inv) + 1);
		gh = std::min(4096, int(ey * inv) + 1);
		start.assign(size_t(gw) * gh + 1, 0);
		items.resize(m);
		std::vector<int> cellof(m);
		for (int i = 0; i < m; i++) {
			int c = cy(pts[i].y) * gw + cx(pts[i].x);
			cellof[i] = c;
			start[c + 1]++;
		}
		for (size_t c = 1; c < start.size(); c++) {
			start[c] += start[c - 1];
		}
		std::vector<int> fill(start.begin(), start.end() - 1);
		for (int i = 0; i < m; i++) {
			items[fill[cellof[i]]++] = i;
		}
		return true;
	}
	inline int cx(float x) const {
		int c = int((x - x0) * inv);
		return c < 0 ? 0 : (c >= gw ? gw - 1 : c);
	}
	inline int cy(float y) const {
		int c = int((y - y0) * inv);
		return c < 0 ? 0 : (c >= gh ? gh - 1 : c);
	}
	// indeksy punktów z komórek przecinających kwadrat p±r (nadmiarowo - wołający sprawdza odległość)
	inline void collect(const Vector2 &p, float r, std::vector<int> &out) const {
		out.clear();
		if (!std::isfinite(p.x) || !std::isfinite(p.y)) {
			return;
		}
		int ax = cx(p.x - r), bx = cx(p.x + r), ay = cy(p.y - r), by = cy(p.y + r);
		for (int y = ay; y <= by; y++) {
			for (int x = ax; x <= bx; x++) {
				int c = y * gw + x;
				for (int k = start[c]; k < start[c + 1]; k++) {
					out.push_back(items[k]);
				}
			}
		}
	}
};

constexpr int GRID_MIN = 48; // mniejsze pułki: zwykła pętla każdy z każdym jest szybsza od budowy siatki

// tablice żołnierzy wrogiego pułku (tylko do odczytu w tym przebiegu, hp odświeżane po ciosie)
struct Foe {
	Object *obj = nullptr;
	PackedVector2Array pos;
	PackedFloat32Array hp;
	const Vector2 *P = nullptr; // surowe wskaźniki (odświeżane razem z hp)
	const float *H = nullptr;
	int pn = 0, hn = 0;
	bool dead = false;
	bool art = false;
	void refresh() {
		P = pos.ptr();
		H = hp.ptr();
		pn = int(pos.size());
		hn = int(hp.size());
	}
};

} // namespace

SoldierKernel::SoldierKernel() {
	sn_s_pos = StringName("s_pos");
	sn_s_vel = StringName("s_vel");
	sn_s_aim = StringName("s_aim");
	sn_s_hp = StringName("s_hp");
	sn_s_reload = StringName("s_reload");
	sn_s_cool = StringName("s_cool");
	sn_s_jit = StringName("s_jit");
	sn_s_block = StringName("s_block");
	sn_step = StringName("_step");
	sn_react = StringName("_react");
	sn_s_tgt_reg = StringName("s_tgt_reg");
	sn_s_tgt_idx = StringName("s_tgt_idx");
	sn_path_trail = StringName("_path_trail");
	sn_melee_enemies = StringName("melee_enemies");
	sn_kind = StringName("kind");
	sn_dead = StringName("dead");
	sn_s_role = StringName("s_role");
	sn_melee_strike = StringName("_melee_strike");
	sn_cav_fuss = StringName("_cav_fuss");
	sn_cav_slots = StringName("_cav_slots");
	sn_cav_aims = StringName("_cav_aims");
	sn_pose_pos = StringName("_pose_pos");
	sn_pose_aim = StringName("_pose_aim");
	sn_gait_sp = StringName("_gait_sp");
	sn_gait_acc = StringName("_gait_acc");
}

void SoldierKernel::reseed() {
	// ziarno z globalnego generatora Godota (seed() w GDScript nadal steruje całą bitwą)
	uint64_t s = (uint64_t(UtilityFunctions::randi()) << 32) ^ uint64_t(UtilityFunctions::randi()) ^ 0x9E3779B97F4A7C15ull;
	rng = s == 0 ? 0x2545F4914F6CDD1Dull : s;
}

void SoldierKernel::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_terrain", "d"), &SoldierKernel::set_terrain);
	ClassDB::bind_method(D_METHOD("set_constants", "d"), &SoldierKernel::set_constants);
	ClassDB::bind_method(D_METHOD("cell_at", "p"), &SoldierKernel::cell_at);
	ClassDB::bind_method(D_METHOD("update", "reg", "f", "mt", "slots", "slot_aims"), &SoldierKernel::update);
	ClassDB::bind_method(D_METHOD("rest", "reg", "f", "aims"), &SoldierKernel::rest);
	ClassDB::bind_method(D_METHOD("cav_settle", "reg", "f", "wedge_slots"), &SoldierKernel::cav_settle);
	ClassDB::bind_method(D_METHOD("separate", "reg", "min_d"), &SoldierKernel::separate);
	ClassDB::bind_method(D_METHOD("separate_horses", "reg"), &SoldierKernel::separate_horses);
	ClassDB::bind_method(D_METHOD("separate_pair", "a", "b", "min_d", "share_a", "pad"), &SoldierKernel::separate_pair);
	ClassDB::bind_method(D_METHOD("min_dist_sq", "pa", "pb", "limit_sq", "step"), &SoldierKernel::min_dist_sq);
	ClassDB::bind_method(D_METHOD("contact_count", "pa", "ha", "pb", "limit_sq", "enough"), &SoldierKernel::contact_count);
	ClassDB::bind_method(D_METHOD("has_dead", "hp"), &SoldierKernel::has_dead);
	ClassDB::bind_method(D_METHOD("centroid", "p"), &SoldierKernel::centroid);
	ClassDB::bind_method(D_METHOD("build_sprites", "reg", "f", "coat_w"), &SoldierKernel::build_sprites);
}

void SoldierKernel::set_terrain(const Dictionary &d) {
	feat = d["feat"];
	ford = d["ford"];
	lake = d["lake"];
	mount = d["mount"];
	ravine = d["ravine"];
	swamp = d["swamp"];
	forest = d["forest"];
	w = d["w"];
	h = d["h"];
	fw = d["fw"];
	fh = d["fh"];
	cell = d["cell"];
	feat_sz = d["feat_sz"];
	lake_t = d["lake_t"];
	mount_t = d["mount_t"];
	swamp_t = d["swamp_t"];
	forest_t = d["forest_t"];
	map_size = d["map_size"];
	no_go = d["no_go"];
	feat_p = feat.ptr();
	ford_p = ford.ptr();
	lake_p = lake.ptr();
	mount_p = mount.ptr();
	ravine_p = ravine.ptr();
	swamp_p = swamp.ptr();
	forest_p = forest.ptr();
	ford_n = ford.size();
	lake_n = lake.size();
}

void SoldierKernel::set_constants(const Dictionary &d) {
	soldier_accel = d["SOLDIER_ACCEL"];
	soldier_turn = d["SOLDIER_TURN"];
	soldier_arc = d["SOLDIER_ARC"];
	melee_reach = d["MELEE_REACH"];
	horse_r = d["HORSE_R"];
	horse_pivot = d["HORSE_PIVOT"];
	horse_volte = d["HORSE_VOLTE"];
	horse_max_turn = d["HORSE_MAX_TURN"];
	horse_dress = d["HORSE_DRESS"];
	horse_dress_speed = d["HORSE_DRESS_SPEED"];
	horse_sidestep = d.has("HORSE_SIDESTEP") ? float(d["HORSE_SIDESTEP"]) : 1.0f;
	drown_rate = d["DROWN_RATE"];
	step_cycle = d["STEP_CYCLE"];
	gallop_cycle = d["GALLOP_CYCLE"];
	gallop_cycle_charge = d["GALLOP_CYCLE_CHARGE"];
	rider_stuck = d["RIDER_STUCK"];
}

// ------------------------------------------------------------------ teren (jak Terrain.cell_at i spółka)
// GRASS 0, FOREST 1, WATER 2, ROAD 3, MOUNTAIN 4, RAVINE 5, SWAMP 6, FORD 7

int SoldierKernel::cell_at(const Vector2 &p) const {
	int fx = int(p.x / feat_sz);
	int fy = int(p.y / feat_sz);
	if (p.x < 0.0f || p.y < 0.0f || fx < 0 || fy < 0 || fx >= fw || fy >= fh) {
		return 0;
	}
	int fi = (fy * fw + fx) * 4;
	if (feat_p[fi + 1] > 127) {
		return 3;
	}
	if (feat_p[fi] > 127) {
		return (ford_n > 0 && ford_p[fy * fw + fx] != 0) ? 7 : 2;
	}
	int ci = int(p.y / cell) * w + int(p.x / cell);
	if (ci < 0 || ci >= lake_n) {
		return 0;
	}
	if (lake_p[ci] > lake_t * 255.0f) {
		return 2;
	}
	if (mount_p[ci] > mount_t * 255.0f) {
		return 4;
	}
	if (ravine_p[fy * fw + fx] > 70) {
		return 5;
	}
	if (swamp_p[ci] > swamp_t * 255.0f) {
		return 6;
	}
	if (forest_p[ci] > forest_t * 255.0f) {
		return 1;
	}
	return 0;
}

bool SoldierKernel::is_deep(const Vector2 &p) const {
	if (p.x < 0.0f || p.y < 0.0f || p.x >= map_size.x || p.y >= map_size.y) {
		return false;
	}
	int fi = int(p.y / feat_sz) * fw + int(p.x / feat_sz);
	if (feat_p[fi * 4 + 1] > 127 || feat_p[fi * 4] <= 127) {
		return false;
	}
	return ford_n == 0 || ford_p[fi] == 0;
}

bool SoldierKernel::is_mountain(const Vector2 &p) const {
	if (p.x < 0.0f || p.y < 0.0f || p.x >= map_size.x || p.y >= map_size.y) {
		return false;
	}
	int fx = int(p.x / feat_sz);
	int fy = int(p.y / feat_sz);
	if (feat_p[(fy * fw + fx) * 4 + 1] > 127) {
		return false; // droga przez przełęcz
	}
	return mount_p[int(p.y / cell) * w + int(p.x / cell)] > mount_t * 255.0f;
}

bool SoldierKernel::is_water(const Vector2 &p) const {
	int c = cell_at(p);
	return c == 2 || c == 7;
}

// ------------------------------------------------------------------ przebieg żołnierzy

Array SoldierKernel::update(Object *reg, const PackedFloat32Array &f, const PackedFloat32Array &mt,
		const PackedVector2Array &slots, const PackedFloat32Array &slot_aims) {
	Array out;
	if (reg == nullptr || f.size() < U_COUNT) {
		return out;
	}
	const float *F = f.ptr();
	reseed();
	PackedVector2Array s_pos = reg->get(sn_s_pos);
	PackedVector2Array s_vel = reg->get(sn_s_vel);
	PackedFloat32Array s_aim = reg->get(sn_s_aim);
	PackedFloat32Array s_hp = reg->get(sn_s_hp);
	PackedFloat32Array s_reload = reg->get(sn_s_reload);
	PackedFloat32Array s_cool = reg->get(sn_s_cool);
	PackedVector2Array s_jit = reg->get(sn_s_jit);
	PackedFloat32Array s_block = reg->get(sn_s_block);
	PackedFloat32Array step = reg->get(sn_step);
	PackedFloat32Array react = reg->get(sn_react);
	const bool in_melee = P(F, U_IN_MELEE);
	Array s_tgt_reg;
	PackedInt32Array s_tgt_idx;
	if (in_melee) {
		s_tgt_reg = reg->get(sn_s_tgt_reg);
		s_tgt_idx = reg->get(sn_s_tgt_idx);
	}
	const int n = s_pos.size();
	if (step.size() != n) {
		step.resize(n);
	}
	if (react.size() != n) {
		react.resize(n);
	}
	if (s_block.size() != n) {
		s_block.resize(n);
	}

	const float dt = F[U_DT];
	const bool cav = P(F, U_CAV);
	const bool routing = P(F, U_ROUTING);
	const bool charging = P(F, U_CHARGING);
	const bool moving = P(F, U_MOVING);
	const bool idle = P(F, U_IDLE);
	const bool retarget = P(F, U_RETARGET);
	const bool through = P(F, U_THROUGH);
	const bool disengaging = P(F, U_DISENGAGING);
	const bool disengage_on = P(F, U_DISENGAGE_ON);
	const bool direct = P(F, U_DIRECT);
	const bool square = P(F, U_SQUARE);
	const bool own_aims = square || P(F, U_SLOT_AIMS); // czworobok albo stojąca jazda: każdy ma własny kierunek
	const Vector2 center(F[U_CX], F[U_CY]);
	const float facing = F[U_FACING];
	const float spacing = F[U_SPACING];
	const float rank_spacing = F[U_RANK_SPACING];
	const float jitter_scale = F[U_JITTER];
	const int nfiles = std::max(1, int(F[U_NFILES]));
	const float run_speed = F[U_RUN_SPEED];
	const float rout_speed = F[U_ROUT_SPEED];
	const float walk_direct = F[U_WALK_DIRECT];
	const float disengage_speed = F[U_DISENGAGE_SPEED];
	const float catch_up = F[U_CATCH_UP];
	const Vector2 base_vel(F[U_BVX], F[U_BVY]);
	const Vector2 reg_vel(F[U_RVX], F[U_RVY]);
	const bool reg_block_still = P(F, U_BLOCK_STILL);
	const Vector2 flee_dir(F[U_FLEEX], F[U_FLEEY]);
	const bool has_fire = P(F, U_HAS_FIRE);
	const Vector2 fire_center(F[U_FCX], F[U_FCY]);
	const int fire_slots = int(F[U_FIRE_SLOTS]);
	const bool can_fire_kind = P(F, U_INF);
	const float cycle = cav ? (charging ? gallop_cycle_charge : gallop_cycle) : step_cycle;
	const float edge_m = no_go * 0.75f;
	PackedVector2Array trail;
	bool trail_read = false;

	const Vector2 fwd = Vector2(std::cos(facing), std::sin(facing));
	const Vector2 rgt = Vector2(-fwd.y, fwd.x);
	const float turn_rate = soldier_turn * (cav ? 1.1f : 1.0f) * dt;

	PackedInt32Array ev_fire, ev_drown;

	// --- walka wręcz: wrogowie w zasięgu i licznik "kto kogo atakuje" liczone raz na przebieg
	std::vector<Foe> foes;
	std::unordered_map<Object *, int> foe_index;
	std::vector<Vector2> mt_pos;
	std::vector<int> mt_foe, mt_j;
	std::unordered_map<int64_t, int> busy;
	Grid mt_grid;
	bool mt_grid_ok = false;
	std::vector<int> cand;
	bool mt_ready = false;
	float cand_reach = cav ? 30.0f : 22.0f;
	auto foe_of = [&](Object *o) -> int {
		auto it = foe_index.find(o);
		if (it != foe_index.end()) {
			return it->second;
		}
		Foe fo;
		fo.obj = o;
		fo.pos = o->get(sn_s_pos);
		fo.hp = o->get(sn_s_hp);
		fo.dead = o->get(sn_dead);
		fo.art = String(o->get(sn_kind)) == String("art");
		fo.refresh();
		foes.push_back(fo);
		int k = int(foes.size()) - 1;
		foe_index[o] = k;
		return k;
	};
	auto key_of = [&](int foe, int j) -> int64_t { return (int64_t(foe) << 32) | uint32_t(j); };
	// cele walki wręcz jako (indeks wroga, żołnierz) - bez konwersji Variant -> Object przy każdym żołnierzu
	std::vector<int> tf, ti;
	std::vector<uint8_t> tchanged;
	if (in_melee) {
		tf.assign(n, -1);
		ti.assign(n, -1);
		tchanged.assign(n, 0);
		const int nt = std::min<int>(n, std::min<int>(int(s_tgt_reg.size()), int(s_tgt_idx.size())));
		const int32_t *TI = s_tgt_idx.ptr();
		for (int k = 0; k < nt; k++) {
			Object *t = s_tgt_reg[k];
			if (t != nullptr) {
				tf[k] = foe_of(t);
				ti[k] = TI[k];
			}
		}
	}
	auto melee_prep = [&]() {
		mt_ready = true;
		Array enemies = reg->get(sn_melee_enemies);
		for (int k = 0; k < enemies.size(); k++) {
			Object *e = enemies[k];
			if (e != nullptr && foes[foe_of(e)].art) {
				cand_reach = cav ? 95.0f : 60.0f; // między działami każdy znajdzie swojego kanoniera
				break;
			}
		}
		// prostokąt naszego pułku powiększony o zasięg
		const Vector2 *SP = s_pos.ptr();
		Vector2 mn = n > 0 ? SP[0] : center, mx = mn;
		for (int i = 0; i < n; i++) {
			mn = Vector2(std::min(mn.x, SP[i].x), std::min(mn.y, SP[i].y));
			mx = Vector2(std::max(mx.x, SP[i].x), std::max(mx.y, SP[i].y));
		}
		mn -= Vector2(cand_reach + 2.0f, cand_reach + 2.0f);
		mx += Vector2(cand_reach + 2.0f, cand_reach + 2.0f);
		for (int k = 0; k < enemies.size(); k++) {
			Object *e = enemies[k];
			if (e == nullptr) {
				continue;
			}
			int fi = foe_of(e);
			const Foe &fo = foes[fi];
			if (fo.dead) {
				continue;
			}
			for (int j = 0; j < fo.pn; j++) {
				const Vector2 q = fo.P[j];
				if (j < fo.hn && fo.H[j] > 0.0f && q.x >= mn.x && q.y >= mn.y && q.x <= mx.x && q.y <= mx.y) {
					mt_pos.push_back(q);
					mt_foe.push_back(fi);
					mt_j.push_back(j);
				}
			}
		}
		for (int k = 0; k < n; k++) {
			if (tf[k] >= 0) {
				busy[key_of(tf[k], ti[k])] += 1;
			}
		}
		if (int(mt_pos.size()) > GRID_MIN) {
			mt_grid_ok = mt_grid.build(mt_pos.data(), int(mt_pos.size()), cand_reach);
		}
	};
	auto find_target = [&](int i, const Vector2 &p) {
		float best_d = INFINITY;
		int best_c = -1;
		int64_t old_key = -1;
		if (tf[i] >= 0) {
			old_key = key_of(tf[i], ti[i]);
		}
		const float reach_sq = cand_reach * cand_reach;
		auto consider = [&](int c) {
			float d = p.distance_squared_to(mt_pos[c]);
			if (d > reach_sq) {
				return; // za daleko: ten żołnierz zostaje w szeregu, nie przebija się przez swoich
			}
			const Foe &fo = foes[mt_foe[c]];
			int j = mt_j[c];
			if (j >= fo.hn || fo.H[j] <= 0.0f) {
				return;
			}
			int64_t key = key_of(mt_foe[c], j);
			auto it = busy.find(key);
			int crowd = (it == busy.end() ? 0 : it->second) - (key == old_key ? 1 : 0);
			if (crowd >= 2) {
				d += 900.0f * crowd; // zajęty przeciwnik: szukaj wolnego obok
			}
			if (d < best_d) {
				best_d = d;
				best_c = c;
			}
		};
		if (mt_grid_ok) {
			// ci sami kandydaci w tej samej kolejności co pełna pętla (remisy rozstrzygane tak samo)
			mt_grid.collect(p, cand_reach, cand);
			std::sort(cand.begin(), cand.end());
			for (int c : cand) {
				consider(c);
			}
		} else {
			for (int c = 0; c < int(mt_pos.size()); c++) {
				consider(c);
			}
		}
		if (old_key >= 0) {
			busy[old_key] -= 1;
		}
		if (best_c >= 0) {
			busy[key_of(mt_foe[best_c], mt_j[best_c])] += 1;
			tf[i] = mt_foe[best_c];
			ti[i] = mt_j[best_c];
		} else {
			tf[i] = -1;
			ti[i] = -1;
		}
		tchanged[i] = 1;
	};

	Vector2 *Pp = s_pos.ptrw();
	Vector2 *V = s_vel.ptrw();
	float *A = s_aim.ptrw();
	float *R = s_reload.ptrw();
	float *C = s_cool.ptrw();
	float *B = s_block.ptrw();
	float *ST = step.ptrw();
	float *RE = react.ptrw();
	const float *HP = s_hp.ptr();
	const Vector2 *J = s_jit.ptr();
	const int njit = s_jit.size();
	const int nslots = slots.size();
	const int naims = slot_aims.size();
	const int nmt = mt.size();
	const Vector2 *SLp = slots.ptr();
	const float *SAp = slot_aims.ptr();
	const float *MTp = mt.ptr();
	const float strike_reach = melee_reach + (cav ? 4.0f : 0.0f);

	float cohesion_sum = 0.0f;
	int blocked = 0, wet = 0, fast = 0, alive = 0;

	for (int i = 0; i < n; i++) {
		if (HP[i] <= 0.0f) {
			continue;
		}
		R[i] -= dt;
		C[i] -= dt;
		Vector2 p = Pp[i];
		Vector2 goal = p;
		float spd = run_speed;
		float aim = facing;
		bool free_move = true; // true = idzie samodzielnie do celu; false = trzyma miejsce w szyku
		float accel = soldier_accel * (cav ? 3.0f : 1.0f);
		const Vector2 jit = i < njit ? J[i] : Vector2();

		auto formation_goal = [&]() -> Vector2 {
			if (nslots > 0 && i < nslots) {
				return SLp[i];
			}
			float sx = file_x(i % nfiles, nfiles) * spacing + jit.x * jitter_scale;
			float sy = float(i / nfiles) * rank_spacing + jit.y * jitter_scale;
			return center + rgt * sx - fwd * sy;
		};

		if (routing) {
			Vector2 fd = flee_dir + jit * 0.5f;
			if (is_water(p + fd.normalized() * 24.0f) && !is_water(p)) {
				// woda tuż przed nim: biegnie wzdłuż brzegu w stronę bliższą kierunkowi ucieczki
				Vector2 side = Vector2(fd.y, -fd.x);
				fd = !is_water(p + side.normalized() * 24.0f) ? side : -side;
			}
			goal = p + fd * 40.0f;
			spd = rout_speed * (1.0f + jit.x * 0.1f);
			aim = flee_dir.angle();
			accel *= 1.5f;
		} else if (in_melee) {
			accel *= 2.0f;
			int fi = tf[i];
			int ei = ti[i];
			bool valid = false;
			if (fi >= 0) {
				const Foe &fo = foes[fi];
				valid = !fo.dead && ei >= 0 && ei < fo.pn && ei < fo.hn && fo.H[ei] > 0.0f;
			}
			if (retarget || !valid) {
				if (!mt_ready) {
					melee_prep();
				}
				find_target(i, p);
				fi = tf[i];
				ei = ti[i];
				valid = fi >= 0;
			}
			if (!valid) {
				// nikogo w zasięgu: trzyma miejsce w szeregu (linia jako całość napiera na wroga)
				free_move = false;
				goal = formation_goal();
			} else {
				const Vector2 ep = foes[fi].P[ei];
				Object *er = foes[fi].obj;
				float d = p.distance_to(ep);
				aim = (ep - p).angle();
				if (d > strike_reach) {
					goal = ep + (p - ep) / std::max(d, 0.001f) * strike_reach * 0.85f; // na długość broni, nie we wroga
					spd = run_speed * 0.8f;
				} else if (C[i] <= 0.0f) {
					// cios od razu (jak w GDScript): szansę, obrażenia, morale i iskry liczy Regiment._melee_strike.
					// Następni widzą już, że przeciwnik padł, i szukają innego - cios nie przepada na trupie.
					C[i] = rnd_range(2.2f, 3.8f);
					const bool sync_cool = foes[fi].art; // przy kanonierach _melee_strike skraca też s_cool[i]
					if (sync_cool) {
						reg->set(sn_s_cool, s_cool);
					}
					reg->call(sn_melee_strike, i, er, ei);
					if (sync_cool) {
						s_cool = reg->get(sn_s_cool);
						C = s_cool.ptrw();
					}
					foes[fi].hp = er->get(sn_s_hp);
					foes[fi].refresh();
				}
			}
		} else {
			free_move = false;
			goal = formation_goal();
			if (own_aims && i < naims) {
				aim = SAp[i];
			}
			if (idle && has_fire && (i < fire_slots || square)) {
				float ta = (fire_center - p).angle();
				aim += std::clamp(angle_diff(aim, ta), -soldier_arc, soldier_arc); // tułów obraca się tylko trochę
				// drobne zamykanie szeregu po stratach nie przerywa ognia - strzela, kto stoi prawie w miejscu
				if (can_fire_kind && R[i] <= 0.0f && V[i].length() < 6.0f && p.distance_squared_to(goal) < 64.0f) {
					ev_fire.push_back(i);
				}
			}
		}

		if (through && C[i] > rider_stuck) {
			// koń ugrzązł w szeregu wroga: nie wraca na miejsce w szyku, staje tam, gdzie uderzył
			free_move = true;
			goal = p;
		}
		if (B[i] > 0.0f) {
			blocked += 1;
			B[i] -= dt;
			if (!free_move) {
				// obejście zbocza: śladem, którym przeszedł środek pułku
				if (!trail_read) {
					trail = reg->get(sn_path_trail);
					trail_read = true;
				}
				if (trail.is_empty()) {
					goal = center;
				} else {
					const Vector2 *TR = trail.ptr();
					int best = 0;
					float bd = INFINITY;
					for (int k = 0; k < trail.size(); k++) {
						float d = p.distance_squared_to(TR[k]);
						if (d < bd) {
							bd = d;
							best = k;
						}
					}
					goal = TR[std::max(0, best - 3)];
				}
			}
		}
		if (direct && !free_move) {
			free_move = true;
			cohesion_sum += p.distance_to(goal);
			spd = walk_direct;
			if (disengage_on) {
				spd = std::max(spd, disengage_speed); // odwrót z walki: biegiem (jazda galopem)
			}
		}
		Vector2 to = goal - p;
		float dist = to.length();
		Vector2 desired;
		float personal = 1.0f + jit.x * (moving ? 0.12f : 0.05f);
		if (free_move) {
			desired = dist < 0.5f ? Vector2() : to / dist * std::min(spd, dist * 1.5f) * personal;
		} else {
			// idzie razem z blokiem + spokojna korekta do swojego miejsca
			cohesion_sum += dist;
			Vector2 corr = to * 0.9f;
			float cl = corr.length();
			if (cl > catch_up * personal) {
				corr = corr / cl * catch_up * personal;
			}
			desired = base_vel + corr;
			if (dist < 0.4f && reg_vel == Vector2()) {
				desired = Vector2();
			}
		}
		// żołnierz chodzi tylko przodem: najpierw obraca się w kierunku ruchu, potem idzie
		float heading = A[i];
		float want_speed = desired.length();
		float want_heading = want_speed > 1.5f ? desired.angle() : aim;
		float speed_now = 0.0f;
		Vector2 v;
		if (cav && !routing && dist < horse_dress && reg_block_still && std::fabs(angle_diff(heading, aim)) < 0.7f) {
			// równanie szeregu: koń tuż przy swoim miejscu dochodzi krokiem, łeb trzyma w stronę frontu
			Vector2 dress = limit_len(desired, horse_dress_speed);
			Vector2 hd(std::cos(heading), std::sin(heading));
			float fw_sp = dress.dot(hd);
			Vector2 along = hd * std::max(fw_sp, -horse_dress_speed * horse_sidestep); // cofa się tylko powoli
			dress = along + limit_len(dress - hd * fw_sp, horse_dress_speed * horse_sidestep); // bokiem tylko krótki ustęp
			if (dist < 0.8f) {
				dress = Vector2();
			}
			v = move_toward_v(V[i], dress, accel * dt);
			speed_now = v.length();
			heading = rotate_toward(heading, aim, 1.6f * dt);
		} else {
			if (cav) {
				// koń skręca łukiem (ω = v / R), a stojąc obraca się na zadzie
				float omega = std::clamp(V[i].length() / horse_r, horse_pivot, horse_max_turn);
				if (disengaging) {
					omega = std::max(omega, 3.2f); // odwrót z walki: zawraca konia w miejscu
				}
				heading = rotate_toward(heading, want_heading, omega * dt);
			} else {
				bool calm = !routing && !in_melee && !charging;
				heading = human_turn(heading, want_heading, turn_rate, dt, calm, jit, RE[i]);
			}
			float target_speed = 0.0f;
			if (want_speed > 1.5f) {
				float align = std::cos(angle_diff(heading, want_heading));
				if (cav) {
					target_speed = want_speed * std::clamp((align + 0.15f) / 1.15f, 0.12f, 1.0f);
				} else {
					target_speed = want_speed * std::clamp((align - 0.3f) / 0.7f, 0.0f, 1.0f);
				}
			}
			if (cav && !routing && std::fabs(angle_diff(heading, want_heading)) > 0.35f) {
				target_speed = std::max(target_speed, horse_volte); // mała wolta zamiast obrotu w miejscu
			}
			speed_now = move_toward_f(V[i].length(), target_speed, accel * dt);
			v = Vector2(std::cos(heading), std::sin(heading)) * speed_now;
		}
		V[i] = v;
		if (speed_now > 1.0f) {
			ST[i] += speed_now * dt / cycle; // faza kroku = przebyta droga / długość cyklu
		}
		if (speed_now < 0.01f) {
			V[i] = Vector2();
			A[i] = heading;
			continue; // stoi - teren nie ma znaczenia
		}
		int c = cell_at(p);
		if (c == 2 && is_deep(p)) {
			wet += 1;
			// toną ci, którzy wpadli w nurt w panice albo zepchnięci w zwarciu
			if ((routing || in_melee) && rnd() < drown_rate * (cav ? 0.6f : 1.0f) * dt) {
				ev_drown.push_back(i);
			}
		}
		Vector2 stp = v * (c < nmt ? MTp[c] : 1.0f) * dt;
		Vector2 np = p + stp;
		auto blocked_at = [&](const Vector2 &q) -> bool {
			if (!routing) {
				// krawędź mapy (mgła): tylko uciekający mogą tam wbiec
				if (q.x < edge_m || q.y < edge_m || q.x > map_size.x - edge_m || q.y > map_size.y - edge_m) {
					return true;
				}
			}
			return is_mountain(q);
		};
		if (blocked_at(np) && !blocked_at(p)) {
			// góry nie do przejścia: ślizg wzdłuż przeszkody albo stój
			if (!blocked_at(p + Vector2(stp.x, 0.0f))) {
				np = p + Vector2(stp.x, 0.0f);
			} else if (!blocked_at(p + Vector2(0.0f, stp.y))) {
				np = p + Vector2(0.0f, stp.y);
			} else {
				np = p;
				V[i] = Vector2();
			}
			B[i] = 1.5f;
		}
		Pp[i] = np;
		A[i] = heading;
	}

	if (through) {
		for (int i = 0; i < n; i++) {
			if (HP[i] > 0.0f) {
				alive += 1;
				if (V[i].length() > run_speed * 0.45f && C[i] <= rider_stuck) {
					fast += 1;
				}
			}
		}
	}

	reg->set(sn_s_pos, s_pos);
	reg->set(sn_s_vel, s_vel);
	reg->set(sn_s_aim, s_aim);
	reg->set(sn_s_reload, s_reload);
	reg->set(sn_s_cool, s_cool);
	reg->set(sn_s_block, s_block);
	reg->set(sn_step, step);
	reg->set(sn_react, react);
	if (in_melee) {
		bool any = false;
		for (int i = 0; i < n; i++) {
			if (tchanged[i] && i < s_tgt_reg.size() && i < s_tgt_idx.size()) {
				any = true;
				s_tgt_reg[i] = tf[i] >= 0 ? Variant(foes[tf[i]].obj) : Variant();
				s_tgt_idx.set(i, ti[i]);
			}
		}
		if (any) {
			reg->set(sn_s_tgt_reg, s_tgt_reg);
			reg->set(sn_s_tgt_idx, s_tgt_idx);
		}
	}

	out.resize(6);
	out[0] = ev_fire;
	out[1] = ev_drown;
	out[2] = cohesion_sum;
	out[3] = blocked;
	out[4] = wet;
	out[5] = through ? float(fast) / std::max(1.0f, float(alive)) : 1.0f;
	return out;
}

// ------------------------------------------------------------------ stojący szyk

PackedInt32Array SoldierKernel::rest(Object *reg, const PackedFloat32Array &f, const PackedFloat32Array &aims) {
	PackedInt32Array fire;
	if (reg == nullptr || f.size() < R_COUNT) {
		return fire;
	}
	const float *F = f.ptr();
	PackedVector2Array s_pos = reg->get(sn_s_pos);
	PackedVector2Array s_vel = reg->get(sn_s_vel);
	PackedFloat32Array s_aim = reg->get(sn_s_aim);
	PackedFloat32Array s_reload = reg->get(sn_s_reload);
	PackedFloat32Array s_cool = reg->get(sn_s_cool);
	PackedVector2Array s_jit = reg->get(sn_s_jit);
	PackedByteArray s_role = reg->get(sn_s_role);
	PackedFloat32Array react = reg->get(sn_react);
	const int n = s_pos.size();
	if (react.size() != n) {
		react.resize(n);
	}
	if (s_aim.size() < n || s_reload.size() < n || s_cool.size() < n || s_vel.size() < n || s_jit.size() < n) {
		return fire;
	}
	const float dt = F[R_DT];
	const int fire_slots = int(F[R_FIRE_SLOTS]);
	const bool has_target = P(F, R_HAS_TARGET);
	const Vector2 fc(F[R_FCX], F[R_FCY]);
	const bool square = P(F, R_SQUARE);
	const float facing = F[R_FACING];
	const bool calm = P(F, R_CALM);
	const bool inf = P(F, R_INF);
	// Regiment._may_fire: wspólne warunki liczone raz, na żołnierza tylko rola i własne opóźnienie
	const bool may_any = !P(F, R_SWAP_BLOCK) && !P(F, R_READY_BLOCK);
	const bool officer = P(F, R_OFFICER);
	const float since = F[R_SINCE_VOLLEY];
	const float vwin = F[R_VOLLEY_WINDOW];
	const float unordered = F[R_UNORDERED];
	const float turn_rate = soldier_turn * dt;
	const bool has_aims = aims.size() == n;
	const int nrole = s_role.size();
	const float *AIp = aims.ptr();
	const uint8_t *ROp = s_role.ptr();

	const Vector2 *Pp = s_pos.ptr();
	const Vector2 *J = s_jit.ptr();
	Vector2 *V = s_vel.ptrw();
	float *A = s_aim.ptrw();
	float *R = s_reload.ptrw();
	float *C = s_cool.ptrw();
	float *RE = react.ptrw();
	for (int i = 0; i < n; i++) {
		R[i] -= dt;
		C[i] -= dt;
		float aim = has_aims ? AIp[i] : facing;
		bool fired = false;
		if (has_target && (i < fire_slots || square)) {
			float ta = (fc - Pp[i]).angle();
			aim += std::clamp(angle_diff(aim, ta), -soldier_arc, soldier_arc); // tułów obraca się tylko trochę
			if (R[i] <= 0.0f && inf && may_any && (i >= nrole || ROp[i] == 0)) {
				const float jx = J[i].x;
				bool may = officer ? (since >= (jx + 1.0f) * 0.22f && since < vwin + 0.5f) : (unordered > (jx + 1.0f) * 1.2f);
				if (may) {
					// strzela: kierunek ustawi Regiment._fire (w GDScript zwrot po strzale stoi w miejscu)
					fire.push_back(i);
					fired = true;
				}
			}
		}
		if (fired) {
			RE[i] = 0.0f;
		} else {
			A[i] = human_turn(A[i], aim, turn_rate, dt, calm, J[i], RE[i]);
		}
		V[i] = Vector2();
	}
	reg->set(sn_s_vel, s_vel);
	reg->set(sn_s_aim, s_aim);
	reg->set(sn_s_reload, s_reload);
	reg->set(sn_s_cool, s_cool);
	reg->set(sn_react, react);
	return fire;
}

void SoldierKernel::cav_settle(Object *reg, const PackedFloat32Array &f, const PackedVector2Array &wedge_slots) {
	if (reg == nullptr || f.size() < C_COUNT) {
		return;
	}
	const float *F = f.ptr();
	PackedVector2Array s_pos = reg->get(sn_s_pos);
	PackedFloat32Array s_aim = reg->get(sn_s_aim);
	PackedVector2Array s_jit = reg->get(sn_s_jit);
	PackedFloat32Array fuss = reg->get(sn_cav_fuss);
	PackedVector2Array slots = reg->get(sn_cav_slots);
	PackedFloat32Array aims = reg->get(sn_cav_aims);
	const int n = s_pos.size();
	if (fuss.size() < n || slots.size() < n || aims.size() < n || s_aim.size() < n || s_jit.size() < n) {
		return;
	}
	const float dt = F[C_DT];
	const float near_d = F[C_NEAR];
	const Vector2 center(F[C_CX], F[C_CY]);
	const float facing = F[C_FACING];
	const float spacing = F[C_SPACING];
	const float rank_spacing = F[C_RANK_SPACING];
	const float js = F[C_JITTER];
	const int nf = std::max(1, int(F[C_NF]));
	const bool wedge = P(F, C_WEDGE) && wedge_slots.size() >= n;
	const float fuss_time = F[C_FUSS_TIME];
	const Vector2 fwd(std::cos(facing), std::sin(facing));
	const Vector2 rgt(-fwd.y, fwd.x);
	const Vector2 *Pp = s_pos.ptr();
	const Vector2 *J = s_jit.ptr();
	const float *SA = s_aim.ptr();
	const Vector2 *WSp = wedge_slots.ptr();
	float *FU = fuss.ptrw();
	Vector2 *SL = slots.ptrw();
	float *AI = aims.ptrw();
	for (int i = 0; i < n; i++) {
		float limit = fuss_time + (J[i].x + 1.0f) * 0.8f;
		if (FU[i] >= limit) {
			continue;
		}
		Vector2 sl = wedge ? WSp[i]
						   : center + rgt * (file_x(i % nf, nf) * spacing + J[i].x * js) - fwd * (float(i / nf) * rank_spacing + J[i].y * js);
		SL[i] = sl;
		AI[i] = facing;
		float d = Pp[i].distance_to(sl);
		float mis = std::fabs(angle_diff(SA[i], facing));
		if ((d < 0.8f && mis < 0.12f) || d > near_d) {
			continue; // stoi równo albo jest jeszcze daleko - niech dojdzie
		}
		FU[i] += dt * (mis > 1.2f ? 0.4f : 1.0f); // odwrócony tyłem dostaje więcej czasu na zwrot
		if (FU[i] >= limit) {
			SL[i] = Pp[i];
			AI[i] = SA[i];
		}
	}
	reg->set(sn_cav_fuss, fuss);
	reg->set(sn_cav_slots, slots);
	reg->set(sn_cav_aims, aims);
}

// ------------------------------------------------------------------ rozpychanie

void SoldierKernel::separate(Object *reg, float min_d) {
	PackedVector2Array s_pos = reg->get(sn_s_pos);
	const int n = s_pos.size();
	if (n < 2) {
		return;
	}
	Vector2 *Pp = s_pos.ptrw();
	const float md2 = min_d * min_d;
	auto pair = [&](int i, int j) {
		Vector2 dv = Pp[i] - Pp[j];
		float d2 = dv.length_squared();
		if (d2 < md2 && d2 > 0.0001f) {
			float d = std::sqrt(d2);
			Vector2 push = dv / d * (min_d - d) * 0.5f;
			Pp[i] += push;
			Pp[j] -= push;
		}
	};
	Grid g;
	if (n > GRID_MIN && g.build(Pp, n, min_d * 1.5f)) {
		// pary w tej samej kolejności co pętla każdy z każdym (i rosnąco, j > i rosnąco), tylko bliscy sąsiedzi;
		// siatka z pozycji na początku przebiegu, zapas promienia na drobne przesunięcia w trakcie
		std::vector<int> cand;
		for (int i = 0; i < n; i++) {
			g.collect(Pp[i], min_d * 1.5f, cand);
			cand.erase(std::remove_if(cand.begin(), cand.end(), [i](int j) { return j <= i; }), cand.end());
			std::sort(cand.begin(), cand.end());
			for (int j : cand) {
				pair(i, j);
			}
		}
	} else {
		for (int i = 0; i < n; i++) {
			for (int j = i + 1; j < n; j++) {
				pair(i, j);
			}
		}
	}
	reg->set(sn_s_pos, s_pos);
}

void SoldierKernel::separate_horses(Object *reg) {
	// koń z góry to wydłużony owal: mocno w bok, słabiej wzdłuż - szereg i kolumna zostają, konie nie zachodzą na siebie
	PackedVector2Array s_pos = reg->get(sn_s_pos);
	PackedFloat32Array s_aim = reg->get(sn_s_aim);
	const int n = std::min(s_pos.size(), s_aim.size());
	if (n < 2) {
		return;
	}
	Vector2 *Pp = s_pos.ptrw();
	const float HALF_LEN = 6.6f, HALF_W = 3.4f;
	// kierunki koni liczone raz (dawniej cos/sin w pętli wewnętrznej)
	std::vector<Vector2> fd(n);
	const float *SA = s_aim.ptr();
	for (int i = 0; i < n; i++) {
		fd[i] = Vector2(std::cos(SA[i]), std::sin(SA[i]));
	}
	auto pair = [&](int i, const Vector2 &fi, const Vector2 &oi, const Vector2 &ci, int j) {
		Vector2 cj = Pp[j] + fd[j] * 3.0f;
		Vector2 dv = ci - cj;
		if (dv.length_squared() > 256.0f) {
			return;
		}
		float along = dv.dot(fi);
		float across = dv.dot(oi);
		float ox = HALF_LEN * 2.0f - std::fabs(along);
		float oy = HALF_W * 2.0f - std::fabs(across);
		if (ox > 0.0f && oy > 0.0f) {
			Vector2 push;
			if (oy < ox) {
				push = oi * ((std::fabs(across) > 0.01f ? (across > 0 ? 1.0f : -1.0f) : 1.0f) * oy * 0.5f);
			} else {
				push = fi * ((std::fabs(along) > 0.01f ? (along > 0 ? 1.0f : -1.0f) : 1.0f) * ox * 0.5f);
			}
			Pp[i] += push * 0.5f;
			Pp[j] -= push * 0.5f;
		}
	};
	Grid g;
	std::vector<Vector2> c0;
	bool use_grid = false;
	if (n > GRID_MIN) {
		c0.resize(n);
		for (int i = 0; i < n; i++) {
			c0[i] = Pp[i] + fd[i] * 3.0f;
		}
		use_grid = g.build(c0.data(), n, 20.0f);
	}
	std::vector<int> cand;
	for (int i = 0; i < n; i++) {
		const Vector2 fi = fd[i];
		const Vector2 oi = Vector2(fi.y, -fi.x);
		// uwaga: jak w GDScript ci liczone raz na początku i (przesunięcia konia i w tej pętli go nie zmieniają)
		const Vector2 ci = Pp[i] + fi * 3.0f;
		if (use_grid) {
			g.collect(ci, 20.0f, cand);
			cand.erase(std::remove_if(cand.begin(), cand.end(), [i](int j) { return j <= i; }), cand.end());
			std::sort(cand.begin(), cand.end());
			for (int j : cand) {
				pair(i, fi, oi, ci, j);
			}
		} else {
			for (int j = i + 1; j < n; j++) {
				pair(i, fi, oi, ci, j);
			}
		}
	}
	reg->set(sn_s_pos, s_pos);
}

void SoldierKernel::separate_pair(Object *a, Object *b, float min_d, float share_a, float pad) {
	// tylko żołnierze w strefie styku dwóch pułków (prostokąty powiększone o pad)
	PackedVector2Array pa = a->get(sn_s_pos);
	PackedFloat32Array ha = a->get(sn_s_hp);
	PackedVector2Array pb = b->get(sn_s_pos);
	PackedFloat32Array hb = b->get(sn_s_hp);
	if (pa.is_empty() || pb.is_empty()) {
		return;
	}
	auto rect = [&](const PackedVector2Array &p, Vector2 &mn, Vector2 &mx) {
		const Vector2 *q = p.ptr();
		mn = q[0];
		mx = q[0];
		for (int i = 1; i < p.size(); i++) {
			mn = Vector2(std::min(mn.x, q[i].x), std::min(mn.y, q[i].y));
			mx = Vector2(std::max(mx.x, q[i].x), std::max(mx.y, q[i].y));
		}
		mn -= Vector2(pad, pad);
		mx += Vector2(pad, pad);
	};
	Vector2 amn, amx, bmn, bmx;
	rect(pa, amn, amx);
	rect(pb, bmn, bmx);
	Vector2 mn = Vector2(std::max(amn.x, bmn.x), std::max(amn.y, bmn.y));
	Vector2 mx = Vector2(std::min(amx.x, bmx.x), std::min(amx.y, bmx.y));
	if (mn.x >= mx.x || mn.y >= mx.y) {
		return;
	}
	auto inside = [&](const Vector2 &q) { return q.x >= mn.x && q.y >= mn.y && q.x <= mx.x && q.y <= mx.y; };
	std::vector<int> ia, ib;
	{
		const Vector2 *q = pa.ptr();
		const float *hh = ha.ptr();
		const int hn = ha.size();
		for (int i = 0; i < pa.size(); i++) {
			if (i < hn && hh[i] > 0.0f && inside(q[i])) {
				ia.push_back(i);
			}
		}
	}
	if (ia.empty()) {
		return;
	}
	{
		const Vector2 *q = pb.ptr();
		const float *hh = hb.ptr();
		const int hn = hb.size();
		for (int j = 0; j < pb.size(); j++) {
			if (j < hn && hh[j] > 0.0f && inside(q[j])) {
				ib.push_back(j);
			}
		}
	}
	if (ib.empty()) {
		return;
	}
	Vector2 *PA = pa.ptrw();
	Vector2 *PB = pb.ptrw();
	const float md2 = min_d * min_d;
	const float share_b = 1.0f - share_a;
	auto pair = [&](Vector2 &p, int j) {
		Vector2 dv = p - PB[j];
		float d2 = dv.length_squared();
		if (d2 >= md2 || d2 < 0.0001f) {
			return;
		}
		float d = std::sqrt(d2);
		Vector2 push = limit_len(dv / d * (min_d - d), 4.0f);
		p += push * share_a;
		PB[j] -= push * share_b;
	};
	Grid g;
	std::vector<Vector2> bpos;
	bool use_grid = false;
	if (int(ia.size()) * int(ib.size()) > GRID_MIN * GRID_MIN) {
		bpos.resize(ib.size());
		for (size_t k = 0; k < ib.size(); k++) {
			bpos[k] = PB[ib[k]];
		}
		use_grid = g.build(bpos.data(), int(bpos.size()), min_d * 2.0f);
	}
	std::vector<int> cand;
	for (int i : ia) {
		Vector2 p = PA[i];
		if (use_grid) {
			// ta sama kolejność par co pełna pętla; zapas promienia na przesunięcia w trakcie
			g.collect(p, min_d * 2.0f, cand);
			std::sort(cand.begin(), cand.end());
			for (int k : cand) {
				pair(p, ib[k]);
			}
		} else {
			for (int j : ib) {
				pair(p, j);
			}
		}
		PA[i] = p;
	}
	a->set(sn_s_pos, pa);
	b->set(sn_s_pos, pb);
}

// ------------------------------------------------------------------ zapytania pomocnicze

float SoldierKernel::min_dist_sq(const PackedVector2Array &pa, const PackedVector2Array &pb, float limit_sq, int step) const {
	// Regiment._min_soldier_dist_sq: najmniejsza odległość (co step-ty nasz żołnierz), przerwane poniżej limit_sq
	float best = INFINITY;
	const int n = pa.size(), m = pb.size();
	const Vector2 *A = pa.ptr();
	const Vector2 *B = pb.ptr();
	step = std::max(1, step);
	for (int a = 0; a < n; a += step) {
		const Vector2 p = A[a];
		for (int k = 0; k < m; k++) {
			float d = p.distance_squared_to(B[k]);
			if (d < best) {
				best = d;
				if (best < limit_sq) {
					return best;
				}
			}
		}
	}
	return best;
}

int SoldierKernel::contact_count(const PackedVector2Array &pa, const PackedFloat32Array &ha, const PackedVector2Array &pb,
		float limit_sq, int enough) const {
	// Regiment._contact_count: ilu naszych (żywych) stoi w zasięgu od kogokolwiek z pb
	int c = 0;
	const int n = std::min(pa.size(), ha.size()), m = pb.size();
	const Vector2 *A = pa.ptr();
	const Vector2 *B = pb.ptr();
	const float *HA = ha.ptr();
	for (int a = 0; a < n; a++) {
		if (HA[a] <= 0.0f) {
			continue;
		}
		const Vector2 p = A[a];
		for (int k = 0; k < m; k++) {
			if (p.distance_squared_to(B[k]) < limit_sq) {
				c += 1;
				if (c >= enough) {
					return c;
				}
				break;
			}
		}
	}
	return c;
}

bool SoldierKernel::has_dead(const PackedFloat32Array &hp) const {
	const float *H = hp.ptr();
	for (int i = 0; i < hp.size(); i++) {
		if (H[i] <= 0.0f) {
			return true;
		}
	}
	return false;
}

Vector2 SoldierKernel::centroid(const PackedVector2Array &p) const {
	// jak Regiment.centroid (suma w podwójnej precyzji, wynik jak w GDScript)
	double x = 0.0, y = 0.0;
	const Vector2 *q = p.ptr();
	for (int i = 0; i < p.size(); i++) {
		x += q[i].x;
		y += q[i].y;
	}
	double m = std::max(1.0, double(p.size()));
	return Vector2(float(x / m), float(y / m));
}

// ------------------------------------------------------------------ sprite'y (bufory MultiMesh)

Array SoldierKernel::build_sprites(Object *reg, const PackedFloat32Array &f, const PackedFloat32Array &coat_w) {
	Array out;
	if (reg == nullptr || f.size() < S_COUNT) {
		return out;
	}
	const float *F = f.ptr();
	const bool horse = P(F, S_HORSE);
	const int nh = horse ? int(F[S_NH]) : 0;
	const int npose = int(F[S_NPOSE]);
	const int poses = nh + npose;
	const int hframes = std::max(1, int(F[S_HORSE_FRAMES]));
	out.resize(poses + 1); // + prostokąt [min x, min y, max x, max y] wszystkich sprite'ów (custom_aabb)
	out[poses] = PackedFloat32Array();
	PackedVector2Array s_pos = reg->get(sn_s_pos);
	PackedFloat32Array s_aim = reg->get(sn_s_aim);
	PackedVector2Array s_vel = reg->get(sn_s_vel);
	PackedVector2Array s_jit = reg->get(sn_s_jit);
	PackedFloat32Array step = reg->get(sn_step);
	PackedFloat32Array s_reload = reg->get(sn_s_reload);
	PackedByteArray s_role = reg->get(sn_s_role);
	const int n = s_pos.size();
	for (int g = 0; g < poses; g++) {
		out[g] = PackedFloat32Array();
	}
	if (n == 0 || s_aim.size() < n || s_vel.size() < n || s_jit.size() < n || s_reload.size() < n) {
		return out;
	}
	const bool plain = P(F, S_PLAIN) || s_role.size() != n;
	const bool cav = P(F, S_CAV);
	const bool inf = P(F, S_INF);
	bool posed = P(F, S_POSED);
	PackedVector2Array pose_pos;
	PackedFloat32Array pose_aim;
	if (posed) {
		pose_pos = reg->get(sn_pose_pos);
		pose_aim = reg->get(sn_pose_aim);
		posed = pose_pos.size() == n && pose_aim.size() == n;
	}
	const float big_horse = F[S_BIG_HORSE];
	const double t = F[S_T];
	const double fdt = F[S_FDT];
	const double walk_speed = F[S_WALK_SPEED];
	const bool run = P(F, S_RUN);
	const bool melee_rout = P(F, S_MELEE_ROUT);
	const bool square = P(F, S_SQUARE);
	const bool wedge = P(F, S_WEDGE);
	const int front_n = int(F[S_FRONT_N]);
	const double reload_time = F[S_RELOAD_TIME];
	const float S = F[S_WORLD];
	PackedFloat32Array gsp, gacc;
	if (horse) {
		gsp = reg->get(sn_gait_sp);
		gacc = reg->get(sn_gait_acc);
		if (gsp.size() != n) {
			gsp.resize(n);
		}
		if (gacc.size() != n) {
			gacc.resize(n);
		}
	}
	const Vector2 *SP = s_pos.ptr();
	const Vector2 *SV = s_vel.ptr();
	const Vector2 *SJ = s_jit.ptr();
	const float *SA = s_aim.ptr();
	const float *SR = s_reload.ptr();
	const int nstep = step.size();
	const float *STp = step.ptr();
	const uint8_t *ROp = s_role.ptr();
	const Vector2 *PPp = posed ? pose_pos.ptr() : nullptr;
	const float *PAp = posed ? pose_aim.ptr() : nullptr;
	const float *CWp = coat_w.ptr();
	float *GS = horse ? gsp.ptrw() : nullptr;
	float *GA = horse ? gacc.ptrw() : nullptr;

	auto phase = [&](int i) -> double {
		return fposmod_d(i < nstep ? double(STp[i]) : t * 0.9 + double(SJ[i].y), 1.0);
	};
	// Regiment._anim_pose / _reload_pose
	auto anim_pose = [&](int i) -> int {
		double sp = SV[i].length();
		double ph = phase(i);
		if (cav) {
			if (sp < 4.0) {
				return 0;
			}
			return ph < 0.5 ? 4 : 5;
		}
		if (sp > 3.5) {
			int q = int(ph * 4.0);
			if (q == 0) {
				return run ? 7 : 4;
			}
			if (q == 2) {
				return run ? 8 : 5;
			}
			return run ? 0 : (inf ? 3 : 0);
		}
		if (!inf) {
			return 0;
		}
		if (melee_rout) {
			return 0;
		}
		if (!square && !wedge && i >= front_n) {
			return 3; // tylne szeregi nie strzelają - broń na ramieniu
		}
		if (SR[i] <= 0.7f || sp > 6.0) {
			return 0;
		}
		double fr = double(SR[i]) / std::max(reload_time, 0.1);
		if (fr > 0.74) {
			return 6;
		}
		if (fr > 0.62 || fr < 0.2) {
			return 1;
		}
		double ph2 = fposmod_d(t * 1.3 + double(SJ[i].x) * 3.0, 1.0);
		return ph2 < 0.45 ? 2 : 1;
	};
	// Regiment._horse_frame
	auto horse_frame = [&](int i) -> int {
		double sp = SV[i].length();
		if (fdt > 0.0) {
			double acc = (sp - GS[i]) / fdt;
			double k = std::clamp(fdt * 9.0, 0.0, 1.0);
			GA[i] = float(GA[i] + (acc - GA[i]) * k);
			GS[i] = float(sp);
		}
		if (sp < 2.0) {
			return 0;
		}
		double q = sp / std::max(walk_speed, 1.0);
		if (GA[i] < -16.0f && sp > 7.0) {
			return 13;
		}
		if (GA[i] > 20.0f && q < 0.8) {
			return 14;
		}
		double ph = phase(i);
		int gait = q < 0.72 ? 0 : (q < 1.3 ? 1 : 2);
		if (gait == 0) {
			ph = fposmod_d(ph * 2.0, 1.0);
		}
		return 1 + gait * 4 + std::min(int(ph * 4.0), 3);
	};
	// Regiment.coat_of (w podwójnej precyzji, jak GDScript - ta sama maść co u konia, który padnie)
	const int ncw = coat_w.size();
	auto coat_of = [&](int i) -> int {
		double u = fposmod_d(std::fabs(double(SJ[i].x) * 91.7 + double(SJ[i].y) * 57.3), 1.0);
		for (int k = 0; k < ncw; k++) {
			u -= double(CWp[k]);
			if (u < 0.0) {
				return k;
			}
		}
		return 0;
	};

	// grupa każdego żołnierza (koń: dwie - jeździec i koń), potem bufory w kolejności indeksów
	std::vector<int> g1(n, -1), g2(n, -1);
	std::vector<int> cnt(poses, 0);
	for (int i = 0; i < n; i++) {
		if (!(plain || ROp[i] == 0)) {
			continue; // sztab ma własne sprite'y
		}
		if (horse) {
			g1[i] = nh;
			int hg = coat_of(i) * hframes + horse_frame(i);
			g2[i] = (hg >= 0 && hg < nh) ? hg : -1;
		} else {
			int gp = nh + anim_pose(i);
			g1[i] = (gp >= 0 && gp < poses) ? gp : -1;
		}
		if (g1[i] >= 0) {
			cnt[g1[i]]++;
		}
		if (g2[i] >= 0) {
			cnt[g2[i]]++;
		}
	}
	std::vector<PackedFloat32Array> bufs(poses);
	std::vector<float *> W(poses, nullptr);
	for (int g = 0; g < poses; g++) {
		if (cnt[g] > 0) {
			bufs[g].resize(cnt[g] * 12);
			W[g] = bufs[g].ptrw();
		}
	}
	float bx0 = INFINITY, by0 = INFINITY, bx1 = -INFINITY, by1 = -INFINITY;
	auto emit = [&](int g, int i) {
		float a = posed ? PAp[i] : SA[i];
		float ca = std::cos(a), sa = std::sin(a);
		float Sg = S * (g < nh ? big_horse : 1.0f); // ciężka jazda: większe konie
		float c = ca * Sg, sn = sa * Sg;
		Vector2 p = posed ? PPp[i] : SP[i];
		if (horse) {
			p += Vector2(ca, sa) * 3.0f; // koń obraca się na zadzie, nie wokół środka
		}
		float shade = 0.92f + std::clamp(SJ[i].x, -1.0f, 1.0f) * 0.08f;
		bx0 = std::min(bx0, p.x);
		by0 = std::min(by0, p.y);
		bx1 = std::max(bx1, p.x);
		by1 = std::max(by1, p.y);
		float *b = W[g];
		b[0] = c;
		b[1] = -sn;
		b[2] = 0.0f;
		b[3] = p.x;
		b[4] = sn;
		b[5] = c;
		b[6] = 0.0f;
		b[7] = p.y;
		b[8] = shade;
		b[9] = shade;
		b[10] = shade;
		b[11] = 1.0f;
		W[g] = b + 12;
	};
	for (int i = 0; i < n; i++) {
		if (g1[i] >= 0) {
			emit(g1[i], i);
		}
		if (g2[i] >= 0) {
			emit(g2[i], i);
		}
	}
	for (int g = 0; g < poses; g++) {
		if (cnt[g] > 0) {
			out[g] = bufs[g];
		}
	}
	if (bx0 <= bx1 && std::isfinite(bx0) && std::isfinite(bx1) && std::isfinite(by0) && std::isfinite(by1)) {
		// zapas: pół przekątnej kwadratu sprite'a (obrócony o dowolny kąt), większy koń ciężkiej jazdy
		float m = S * std::max(1.0f, big_horse) * 0.7072f + 1.0f;
		PackedFloat32Array bb;
		bb.resize(4);
		float *q = bb.ptrw();
		q[0] = bx0 - m;
		q[1] = by0 - m;
		q[2] = bx1 + m;
		q[3] = by1 + m;
		out[poses] = bb;
	}
	if (horse) {
		reg->set(sn_gait_sp, gsp);
		reg->set(sn_gait_acc, gacc);
	}
	return out;
}
