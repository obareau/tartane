/* SPDX-License-Identifier: GPL-3.0-only */
/* Felucca d'origine, d'un seul tenant (comme son émulateur de navigateur), et ce que l'app doit y lire.
 * Ses sources ne sont pas touchées. Trois points d'écoute y sont posés par des macros, qui collent un mot à un
 * argument : l'appel et la définition n'ont pas le même premier mot, donc seul l'appel est détourné ; la définition
 * garde un nom à elle (terminé par _), que le détour appelle. */
#include <stdint.h>
#include "version.h"
struct track;
static uint32_t eng_part(struct track *t, int32_t *b, uint32_t n);
static void eng_buses(const int32_t *c, const int32_t *d, const int32_t *r, int32_t *wet, uint32_t n);
static void eng_scene(const int32_t *ml, const int32_t *mr, int32_t *sd, int32_t *sr, uint32_t n);
static void eng_midi_in(uint32_t st, uint32_t ch, uint32_t d1, uint32_t d2);
static void eng_mixed(int32_t v, uint32_t side);

/* une piste va être ajoutée au mix : ce qui y est déjà appartient aux précédentes */
#define track_render(a, b, c) TR_##a, b, c)
#define TR_t eng_part(t
#define TR_track_t track_render_(track_t
/* toutes les pistes y sont */
#define perf_pre(a, b, c, d, e) PP_##a, b, c, d, e)
#define PP_mix_l eng_scene(mix_l
#define PP_const perf_pre_(const
#define fx_buses(a, b, c, d, e) FB_##a, b, c, d, e)
#define FB_send_c eng_buses(send_c
#define FB_const fx_buses_(const
/* le mix complet, juste avant son limiteur : la valeur est lue une fois l'affectation faite */
#define dc_block(a, b, c) dc_block(a, b, c##_X)
#define err_X err
#define dce_l_X dce_l), eng_mixed(*l, 0
#define dce_r_X dce_r), eng_mixed(*r, 1
/* une note reçue : elle ne doit pas repartir */
#define midi_event(a, b, c, d) ME_##a, b, c, d)
#define ME_st eng_midi_in(st
#define ME_uint32_t midi_event_(uint32_t

#include "upstream/web/emu/felucca_web.c"

#undef track_render
#undef perf_pre
#undef fx_buses
#undef dc_block
#undef midi_event
#include "engine.h"

/* ---- les pistes séparées */
static float tap[TM_STEMS][2][ENG_TAP];
static uint32_t tap_w;                          /* l'échantillon en cours de mixage */
static int32_t before[2][CTL], (*part_of)[CTL];
static int part_open = -1;
static float part_dc[NTRK][2];

static float master_gain(void) { return (float)(fx_usb_fixed ? MASTER_FULL : (int32_t)song.master_q12) / 4096.0f; }
static void part_close(void)
{
    uint32_t i, s;
    if (part_open < 0)
        return;
    for (s = 0; s < 2u; s++) {
        const int32_t *m = s ? mix_r : mix_l;
        float *o = tap[part_open][s], g = master_gain() / 65536.0f, dc = part_dc[part_open][s];
        for (i = 0; i < CTL; i++) {             /* le même filtre anti-continu que le mix */
            float x = (float)(m[i] - before[s][i]) * g;
            dc += (x - dc) / 4096.0f;
            o[(tap_w + i) % ENG_TAP] = x - dc;
        }
        part_dc[part_open][s] = dc;
    }
    part_open = -1;
}
static uint32_t eng_part(track_t *t, int32_t *b, uint32_t n)
{
    part_close();
    memcpy(before[0], mix_l, sizeof before[0]);
    memcpy(before[1], mix_r, sizeof before[1]);
    part_open = (int)(t - trk);
    return track_render_(t, b, n);
}
static void eng_mixed(int32_t v, uint32_t side)
{
    uint32_t k, i = tap_w % ENG_TAP;
    float x = (float)v / 65536.0f;
    for (k = 0; k < NTRK; k++)
        x -= tap[k][side][i];
    tap[NTRK][side][i] = x;                     /* le reste : délai, réverbe, chorus, effets de scène */
    tap_w += side;
}
const float *eng_stem(uint32_t k, uint32_t side) { return tap[k][side]; }

/* ---- la sortie MIDI. Felucca n'envoie que ses touches. Ici on regarde ses voix, bloc après bloc : une voix lancée ou
 * qui change de hauteur est une note, une voix lâchée la ferme. Accords, arpège, séquenceur : tout y passe. */
static eng_out_t outs[ENG_OUTS];
static uint32_t outs_n, voice_age[NTRK][NVOICE], out_ch[NTRK];
static uint8_t voice_note[NTRK][NVOICE], foreign[NTRK][NVOICE], open_notes[NTRK][128];

static void out_put(uint32_t st, uint32_t ch, uint32_t note, uint32_t vel)
{
    if (outs_n < ENG_OUTS)
        outs[outs_n++] = (eng_out_t){tap_w, st >> 4 | (st | ch) << 8 | note << 16 | vel << 24};
}
static void out_scan(int from_midi)
{
    uint32_t k, i, n;
    for (k = 0; k < NTRK; k++) {
        const track_t *t = &trk[k];
        uint8_t held[128] = {0};
        uint32_t unison = trk_vmode(t) == V_UNISON, nv = unison ? trk_nvoice(t) : NVOICE;
        for (i = 0; i < NVOICE; i++) {
            const voice_t *v = &t->v[i];
            uint32_t fresh = v->age != voice_age[k][i], moved = v->note != voice_note[k][i], note = v->note & 127u;
            if (fresh || moved)
                foreign[k][i] = (uint8_t)from_midi;
            voice_age[k][i] = v->age;
            voice_note[k][i] = v->note;
            if (!v->active || !v->gate || foreign[k][i])
                continue;
            held[note] = 1;
            if ((fresh || moved || !open_notes[k][note]) && !(unison && i)) {   /* UNISON : une note, pas huit */
                uint32_t vel = !unison ? v->vel : nv >= NVOICE ? v->vel * 100u / 36u : v->vel * 2u;
                if (open_notes[k][note])
                    out_put(0x80u, out_ch[k], note, 0);
                else
                    out_ch[k] = trk_midi_ch(k) & 15u;
                open_notes[k][note] = 1;
                out_put(0x90u, out_ch[k], note, vel < 1u ? 1u : vel > 127u ? 127u : vel);
            }
        }
        for (n = 0; n < 128u; n++)
            if (open_notes[k][n] && !held[n]) {
                open_notes[k][n] = 0;
                out_put(0x80u, out_ch[k], n, 0);
            }
    }
}
uint32_t eng_out(eng_out_t *o)
{
    uint32_t n = outs_n;
    memcpy(o, outs, n * sizeof *o);
    outs_n = 0;
    return n;
}
static void eng_midi_in(uint32_t st, uint32_t ch, uint32_t d1, uint32_t d2)
{
    out_scan(0);
    midi_event_(st, ch, d1, d2);
    out_scan(1);
}
static void eng_scene(const int32_t *ml, const int32_t *mr, int32_t *sd, int32_t *sr, uint32_t n)
{
    part_close();
    perf_pre_(ml, mr, sd, sr, n);
}
static void eng_buses(const int32_t *c, const int32_t *d, const int32_t *r, int32_t *w, uint32_t n)
{
    part_close();
    out_scan(0);
    fx_buses_(c, d, r, w, n);
}

/* ---- la machine */
void eng_boot(const uint8_t *flash)
{
    if (flash)
        memcpy(nor, flash, sizeof nor);
    else
        web_nor_erase();
    web_boot();
}
const float *eng_render(uint32_t n, uint32_t side)
{
    if (!side)
        web_render(n);
    return side ? out_r : out_l;
}
/* tap_w et ring_w avancent ensemble, un échantillon mixé pour un sorti */
uint64_t eng_position(void) { return ring_r; }
uint32_t eng_now_ms(void) { return fm1_ms; }
int eng_playing(void) { return song.playing != 0; }
void eng_button(uint32_t b, int down) { web_buttons(down ? web_btn_labels | 1u << b : web_btn_labels & ~(1u << b)); }
void eng_key(uint32_t k, int down) { web_keys(down ? web_key_mask | 1u << k : web_key_mask & ~(1u << k)); }
void eng_encoder(uint32_t e, int32_t n) { web_enc(e, n); }
void eng_master(uint32_t v) { web_master(v); }
void eng_select(uint32_t t) { web_enc(EN_ALGO, (int32_t)t - (int32_t)song.sel); }
void eng_clock(int on) { song.g[G_CLOCK] = on ? 1 : 0; ui.force = 1; }
void eng_save(uint32_t slot) { project_save(slot & 3u); ui.force = 1; }
int eng_keep(void)
{
    if ((ui_prefs & PREF_RESTORE_OFF) || !flash_ok)
        return -1;
    seq_stop();
    transport_req = 0;
    if (autosave_sig() == as.saved)
        return 1;
    project_capture(&proj_scratch);
    proj_wire_gen++;
    if (!proj_pack(&proj_wire, &proj_scratch) || st_save(OBJ_AUTOSAVE, &proj_wire, sizeof proj_wire))
        return -1;
    as.saved = as.seen = autosave_sig();
    return 1;
}
int eng_midi_room(void) { return mi_w - mi_r < MQ - 1u; }
void eng_midi(uint32_t p, uint32_t age)
{
    uint32_t at = mi_w % MQ;
    if (midi_enqueue(p, 1u))
        midi_in_ms[at] = fm1_ms - age;          /* l'horloge se mesure à l'heure d'arrivée */
}

uint32_t eng_flash_writes(void) { return web_flash_writes; }
const uint8_t *eng_flash(void) { return nor; }
uint32_t eng_draws(void) { return web_draws; }
const uint16_t *eng_screen(void) { return web_fb; }

static uint32_t breath(uint32_t top)            /* 2,4 s, par paliers : inutile de redessiner soixante fois par seconde */
{
    uint32_t x = fm1_ms % 2400u;
    x = (x < 1200u ? x : 2400u - x) * 12u / 1200u;
    return 26u + (top - 26u) * x / 12u;
}
void eng_state(tm_state_t *s, int thorough)
{
    const uint8_t *anim = web_anim_levels();
    uint32_t dim = web_dim_lo ? 18u : 34u, i, k,
             lit[2] = {web_lit_buttons(), web_lit_keys()}, mid[2] = {led_buttons(fm1_led_mid), web_mid_keys()},
             br[2] = {web_breath_buttons(), web_breath_keys()}, low[2] = {web_dim_buttons(), web_dim_keys()};
    lit[0] |= ((lit[0] >> 14) & 1u) << B_PLAY;  /* sa diode verte : ici il n'y a qu'une couleur */
    for (i = 0; i < 41u; i++) {
        uint32_t g = i >= 14u, b = g ? i - 14u : i;
        if (anim) {
            uint32_t v = (anim[i] & 127u) * 255u / 64u, floor = anim[i] & 128u ? dim : 0u;
            s->light[i] = (uint8_t)(v > floor ? v > 255u ? 255u : v : floor);
        } else
            s->light[i] = (uint8_t)((lit[g] >> b) & 1u ? 255u : (br[g] >> b) & 1u ? breath(web_dim_lo ? 80u : 150u) : (mid[g] >> b) & 1u ? 90u : (low[g] >> b) & 1u ? dim : 0u);
    }
    s->playing = song.playing != 0;
    s->track = song.sel;
    s->clock = (uint8_t)song.g[G_CLOCK];
    s->bpm = s->clock && midi_beat_samples ? (60u * FS + midi_beat_samples / 2u) / midi_beat_samples : (uint32_t)song.g[G_BPM];
    s->slot = proj_cur < 4u ? proj_cur : -1;
    s->restores = !(ui_prefs & PREF_RESTORE_OFF);
    s->muted = 0;
    for (k = 0; k < NTRK; k++) {
        s->muted |= (uint8_t)((trk[k].p[P_MUTE] != 0) << k);
        str_cpy(s->engine[k], ENGINES[eng_idx(trk[k].eng_req)]->name, sizeof s->engine[k]);
    }
    if (thorough) {
        s->changed = proj_changed() != 0;
        str_cpy(s->name, proj_name, sizeof s->name);
    }
}
void eng_slots(tm_slot_t s[4])
{
    uint32_t k;
    for (k = 0; k < 4u; k++)
        s[k].filled = project_name(k, s[k].name) != 0;
}
const char *tm_version(void) { return FELUCCA_VERSION; }
void tm_test_song(void) { web_test_heavy(); }
void tm_test_mono(uint32_t t, uint32_t mode) { trk[t & 3u].p[P_VOICE] = (int16_t)mode; }
