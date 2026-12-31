/* SPDX-License-Identifier: GPL-3.0-only */
/* Ce que bridge.c demande au firmware ; tout se passe dans le fil audio. */
#pragma once
#include "CTartane.h"
typedef struct { uint64_t at; uint32_t packet; } eng_out_t;     /* at : le numéro de l'échantillon où la note s'entend */

void eng_boot(const uint8_t *flash);
const float *eng_render(uint32_t frames, uint32_t side);        /* side 0 fait avancer la machine (128 au plus) et rend la gauche ; 1 rend la droite */
uint64_t eng_position(void);            /* le numéro du prochain échantillon à sortir */
uint32_t eng_now_ms(void);
int eng_playing(void);
void eng_button(uint32_t b, int down);
void eng_key(uint32_t k, int down);
void eng_encoder(uint32_t e, int32_t steps);
void eng_master(uint32_t v);
void eng_select(uint32_t t);
void eng_clock(int on);
void eng_save(uint32_t slot);
int eng_keep(void);
int eng_midi_room(void);
void eng_midi(uint32_t packet, uint32_t age_ms);
uint32_t eng_out(eng_out_t *o);         /* au plus ENG_OUTS, dans l'ordre */
#define ENG_OUTS 256u

#define ENG_TAP 4096u                   /* un anneau, rangé au numéro de l'échantillon */
const float *eng_stem(uint32_t k, uint32_t side);

uint32_t eng_flash_writes(void);
const uint8_t *eng_flash(void);
uint32_t eng_draws(void);
const uint16_t *eng_screen(void);       /* l'ordre d'octets de l'écran */
void eng_state(tm_state_t *s, int thorough);    /* thorough : aussi ce qui coûte une somme de toute la musique */
void eng_slots(tm_slot_t s[4]);
