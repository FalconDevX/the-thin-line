// SoldierKernel: szybka pętla żołnierzy pułku (ruch, zwrot, walka wręcz, teren, rozpychanie, sprite'y).
// Logika gry, która potrzebuje reszty świata (strzał, utonięcie), wraca do GDScript jako lista zdarzeń;
// cios wręcz woła Regiment._melee_strike od razu (jak wersja GDScript), żeby nikt nie bił już poległego.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <cstdint>

namespace godot {

class SoldierKernel : public RefCounted {
	GDCLASS(SoldierKernel, RefCounted)

	// teren (kopie tablic z Terrain, ustawiane raz na bitwę)
	PackedByteArray feat, ford, lake, mount, ravine, swamp, forest;
	// surowe wskaźniki do tych tablic (operator[] w godot-cpp to wywołanie przez interfejs silnika - wolne)
	const uint8_t *feat_p = nullptr, *ford_p = nullptr, *lake_p = nullptr, *mount_p = nullptr, *ravine_p = nullptr,
				  *swamp_p = nullptr, *forest_p = nullptr;
	int64_t ford_n = 0, lake_n = 0;
	int w = 0, h = 0, fw = 0, fh = 0;
	float cell = 16.0f, feat_sz = 8.0f;
	float lake_t = 0.82f, mount_t = 0.78f, swamp_t = 0.8f, forest_t = 0.64f;
	Vector2 map_size;
	float no_go = 285.0f;

	// stałe z regiment.gd (ustawiane raz)
	float soldier_accel = 16.0f, soldier_turn = 4.0f, soldier_arc = 0.61f, melee_reach = 7.0f;
	float horse_r = 9.0f, horse_pivot = 0.75f, horse_volte = 6.5f, horse_max_turn = 2.6f;
	float horse_dress = 11.0f, horse_dress_speed = 8.0f, horse_sidestep = 1.0f, drown_rate = 0.035f;
	float step_cycle = 16.0f, gallop_cycle = 22.0f, gallop_cycle_charge = 13.0f, rider_stuck = 0.3f;

	// nazwy właściwości Regiment (StringName tworzone raz, nie przy każdym get/set)
	StringName sn_s_pos, sn_s_vel, sn_s_aim, sn_s_hp, sn_s_reload, sn_s_cool, sn_s_jit, sn_s_block, sn_step,
			sn_react, sn_s_tgt_reg, sn_s_tgt_idx, sn_path_trail, sn_melee_enemies, sn_kind, sn_dead, sn_s_role,
			sn_melee_strike, sn_cav_fuss, sn_cav_slots, sn_cav_aims, sn_pose_pos, sn_pose_aim, sn_gait_sp, sn_gait_acc;

	// własny szybki generator liczb losowych (xorshift), ziarno z globalnego randi() raz na wywołanie
	uint64_t rng = 0x9E3779B97F4A7C15ull;
	void reseed();
	inline float rnd() {
		rng ^= rng << 13;
		rng ^= rng >> 7;
		rng ^= rng << 17;
		return float((rng >> 40) & 0xFFFFFF) / 16777216.0f;
	}
	inline float rnd_range(float a, float b) { return a + (b - a) * rnd(); }

protected:
	static void _bind_methods();

public:
	SoldierKernel();

	void set_terrain(const Dictionary &d);
	void set_constants(const Dictionary &d);

	int cell_at(const Vector2 &p) const;
	bool is_deep(const Vector2 &p) const;
	bool is_mountain(const Vector2 &p) const;
	bool is_water(const Vector2 &p) const;

	// Jeden przebieg żołnierzy pułku (piechota / jazda). f = parametry pułku na ten krok (indeksy U_* w .cpp).
	// Zwraca [fire: PackedInt32Array, drown: PackedInt32Array, cohesion_sum, blocked, wet, momentum].
	Array update(Object *reg, const PackedFloat32Array &f, const PackedFloat32Array &mt, const PackedVector2Array &slots,
			const PackedFloat32Array &slot_aims);
	// Stojący gotowy szyk: celowanie, ładowanie, zwrot. Zwraca żołnierzy, którzy teraz strzelają.
	PackedInt32Array rest(Object *reg, const PackedFloat32Array &f, const PackedFloat32Array &aims);
	// Stojąca jazda: kto jeszcze równa do miejsca w szeregu (Regiment._cav_settle, pętla po koniach).
	void cav_settle(Object *reg, const PackedFloat32Array &f, const PackedVector2Array &wedge_slots);
	// Rozpychanie wewnątrz pułku (zwarcie / ucieczka) i owalne konie w marszu.
	void separate(Object *reg, float min_d);
	void separate_horses(Object *reg);
	// Rozpychanie dwóch wrogich pułków w strefie styku.
	void separate_pair(Object *a, Object *b, float min_d, float share_a, float pad);
	// Pomocnicze zapytania dla _think i _remove_dead.
	float min_dist_sq(const PackedVector2Array &pa, const PackedVector2Array &pb, float limit_sq, int step) const;
	int contact_count(const PackedVector2Array &pa, const PackedFloat32Array &ha, const PackedVector2Array &pb,
			float limit_sq, int enough) const;
	bool has_dead(const PackedFloat32Array &hp) const;
	Vector2 centroid(const PackedVector2Array &p) const;
	// Bufory MultiMesh (12 floatów na żołnierza) dla każdej grupy sprite'ów pułku (Regiment._draw_sprites).
	Array build_sprites(Object *reg, const PackedFloat32Array &f, const PackedFloat32Array &coat_w);
};

} // namespace godot
