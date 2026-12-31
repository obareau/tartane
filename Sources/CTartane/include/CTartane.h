/* SPDX-License-Identifier: GPL-3.0-only */
#pragma once
#include <stdint.h>
#include <stdbool.h>

/* Le firmware tourne dans le fil audio (tm_render). Le reste de l'app lui parle par une file, et lit des copies. */

enum { TM_LCD = 240, TM_FLASH = 0x100000, TM_TRACKS = 4, TM_STEMS = 5 };

/* L'ordre des boutons et encodeurs est celui de panel.c. */
enum { TB_FX, TB_SCL, TB_ENV, TB_LFO, TB_EDIT, TB_GLO, TB_HOME, TB_SAVE, TB_ARP, TB_SEQ, TB_PLAY, TB_REC, TB_OCTDN, TB_OCTUP };
enum { TE_SELECT, TE_ALGO, TE_PRESET, TE_K1, TE_K2, TE_K3, TE_K4 };

typedef struct {
    uint8_t light[41];          /* 0..255 : les 14 boutons, puis les 27 touches */
    char name[13];              /* le nom du projet, vide s'il n'en a pas */
    char engine[4][12];         /* le moteur de chaque piste */
    int32_t slot;               /* le projet chargé ou enregistré en dernier, 0..3 ; -1 aucun */
    bool changed;               /* modifié depuis */
    bool restores;              /* MENU > RESTORE LAST : la musique revient au rallumage */
    bool playing;
    uint8_t track;              /* la piste choisie, 0..3 */
    uint8_t muted;              /* un bit par piste */
    uint8_t clock;              /* 0 : son propre tempo ; 1 : l'horloge MIDI du Mac */
    uint32_t bpm;
    uint32_t frame;             /* change à chaque nouvelle image de l'écran */
    uint32_t midi_seen;         /* messages MIDI reçus depuis l'ouverture (hors horloge) */
    uint32_t midi_sent;         /* notes envoyées */
} tm_state_t;

void tm_boot(const uint8_t *flash);     /* une seule fois, avant tm_render ; NULL : mémoire neuve */
void tm_render(float *left, float *right, uint32_t frames, uint64_t host_time);     /* un seul fil à la fois ; right peut être NULL ;
                                           host_time : quand ce bloc sera entendu (mach), 0 inconnu */

void tm_button(uint32_t button, bool down);
void tm_key(uint32_t key, bool down);
void tm_encoder(uint32_t encoder, int32_t steps);
void tm_master(uint32_t value);         /* 0..1023 */
void tm_select(uint32_t track);
void tm_midi(uint32_t usb_packet, uint64_t host_time);      /* un paquet USB-MIDI, et son heure d'arrivée (mach) */
void tm_follow_clock(bool on);
void tm_save(uint32_t slot);            /* le projet, dans A..D ; en lecture la machine répond STOP TO SAVE */
/* Avant de quitter : arrête la lecture et range la musique là où la machine la reprend au rallumage. */
void tm_keep(void);
int tm_keep_result(void);               /* 0 en cours, 1 fait, -1 refusé (RESTORE LAST coupé, ou écriture ratée) */

typedef struct { char name[13]; bool filled; } tm_slot_t;
void tm_slots(tm_slot_t slots[4]);

/* La sortie MIDI : chaque note entendue, sur le canal de sa piste, sauf celles que du MIDI reçu a jouées. */
typedef struct { uint64_t time; uint32_t packet; } tm_out_t;       /* time (mach) : quand cette note s'entendra */
uint32_t tm_out_read(tm_out_t *out, uint32_t max);     /* un seul lecteur */
void tm_out_wait(uint32_t microseconds);                /* rend la main dès qu'un message est prêt */

/* L'enregistrement : le fil audio remplit un anneau de 12 s, un autre fil le vide. */
uint32_t tm_record(bool on);            /* armer (attend le premier son ou PLAY) ou arrêter ; rend le numéro de l'ordre */
uint32_t tm_record_done(void);          /* le dernier ordre exécuté par le fil audio */
uint32_t tm_record_ready(void);         /* trames en attente */
void tm_record_stem(uint32_t k, float *stereo, uint32_t frames);     /* 0..3 les pistes, 4 les effets ; au plus tm_record_ready() ; avant le tm_record_read des mêmes trames */
uint32_t tm_record_read(float *stereo, uint32_t frames);        /* un seul lecteur */
uint32_t tm_record_lost(void);          /* trames perdues depuis l'armement, faute de lecteur */

tm_state_t tm_state(void);
void tm_screen(uint16_t *rgb565);       /* 240 x 240 */
void tm_take_peaks(float *left, float *right);  /* le plus fort depuis le dernier appel */
bool tm_take_flash(uint8_t *flash);     /* vrai si la mémoire a changé depuis le dernier appel : elle est copiée */
const char *tm_version(void);

/* pour les vérifications seulement, sans fil audio en marche */
void tm_test_song(void);                /* le morceau lourd de l'émulateur d'origine : FM6, PHYS, GRAIN, DRUM */
void tm_test_mono(uint32_t track, uint32_t mode);
