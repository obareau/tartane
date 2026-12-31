/* SPDX-License-Identifier: GPL-3.0-only */
/* Entre l'app et le firmware. Le fil audio n'attend jamais : il essaie le verrou, et recommence au bloc suivant. */
#include "engine.h"
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <string.h>

/* ---- la file des gestes : plusieurs fils écrivent (sous verrou), le fil audio lit */
enum { EV_BTN, EV_KEY, EV_ENC, EV_MASTER, EV_SELECT, EV_SAVE, EV_KEEP, EV_MIDI, EV_CLOCK, EV_RECORD };
typedef struct { uint32_t kind, id; int32_t value; uint64_t time; } event_t;
#define EVENTS 1024u
static event_t ev[EVENTS];
static _Atomic uint32_t ev_w, ev_r;
static os_unfair_lock ev_lock = OS_UNFAIR_LOCK_INIT;

static void push_at(uint32_t kind, uint32_t id, int32_t value, uint64_t time)
{
    os_unfair_lock_lock(&ev_lock);
    uint32_t w = atomic_load_explicit(&ev_w, memory_order_relaxed);
    if (w - atomic_load_explicit(&ev_r, memory_order_acquire) < EVENTS) {
        ev[w % EVENTS] = (event_t){kind, id, value, time};
        atomic_store_explicit(&ev_w, w + 1u, memory_order_release);
    }
    os_unfair_lock_unlock(&ev_lock);
}

static void push(uint32_t kind, uint32_t id, int32_t value) { push_at(kind, id, value, 0); }

/* l'heure mach du premier échantillon du bloc, ramenée au moment où il est calculé (sans l'avance de la carte son) */
static double samples_per_tick, lead;
static uint64_t block_time;
static _Atomic uint32_t midi_seen;

static void block_starts(uint64_t host)
{
    uint64_t now = mach_absolute_time();
    if (!samples_per_tick) {
        mach_timebase_info_data_t t;
        mach_timebase_info(&t);
        samples_per_tick = (double)t.numer / t.denom * 44100e-9;
    }
    if (!host) {
        block_time = now;
        return;
    }
    double d = (double)(int64_t)(host - now), off = d - lead;
    lead = off * samples_per_tick > 4410 || off * samples_per_tick < -4410 ? d : lead + off * 0.01;   /* autre carte : on repart */
    block_time = host - (int64_t)lead;
}
static uint32_t age_of(uint64_t t, uint32_t done)
{
    double a = ((double)(int64_t)(block_time - t)) * samples_per_tick + done;
    return a <= 0 ? 0 : a > 22050 ? 22050 : (uint32_t)a;
}

/* ---- la sortie MIDI : un anneau, vidé par un fil de l'app */
#define OUTS 1024u
static tm_out_t outs[OUTS];
static _Atomic uint32_t outs_w, outs_r, midi_sent;
static semaphore_t outs_ready;
/* l'heure où sort le premier échantillon du bloc. Celle de la carte son tremble un peu : on la suit doucement */
static double out_time;
static uint64_t out_pos;
static void out_starts(uint64_t host)
{
    uint64_t pos = eng_position();
    double h = (double)(host ? host : mach_absolute_time()), guess = out_time + (double)(pos - out_pos) / samples_per_tick, off = h - guess;
    out_time = !out_time || off * samples_per_tick > 1323 || off * samples_per_tick < -1323 ? h : guess + off * 0.02;    /* 30 ms : on repart */
    out_pos = pos;
}
static void send_out(void)
{
    static eng_out_t e[ENG_OUTS];
    uint32_t n = eng_out(e), i, w = atomic_load_explicit(&outs_w, memory_order_relaxed);
    if (!n)
        return;
    for (i = 0; i < n && w - atomic_load_explicit(&outs_r, memory_order_acquire) < OUTS; i++, w++) {
        outs[w % OUTS] = (tm_out_t){(uint64_t)(out_time + (double)(int64_t)(e[i].at - out_pos) / samples_per_tick), e[i].packet};
        if ((e[i].packet & 15u) == 9u)
            atomic_fetch_add_explicit(&midi_sent, 1u, memory_order_relaxed);
    }
    atomic_store_explicit(&outs_w, w, memory_order_release);
    if (outs_ready)
        semaphore_signal(outs_ready);
}
uint32_t tm_out_read(tm_out_t *o, uint32_t max)
{
    uint32_t r = atomic_load_explicit(&outs_r, memory_order_relaxed), n = atomic_load_explicit(&outs_w, memory_order_acquire) - r, i;
    n = n < max ? n : max;
    for (i = 0; i < n; i++)
        o[i] = outs[(r + i) % OUTS];
    atomic_store_explicit(&outs_r, r + n, memory_order_release);
    return n;
}
void tm_out_wait(uint32_t us)
{
    if (outs_ready)
        semaphore_timedwait(outs_ready, (mach_timespec_t){us / 1000000u, (int)(us % 1000000u) * 1000});
}

/* ---- l'enregistrement */
#define REC_FRAMES (1u << 19)
static float rec_ring[2u * REC_FRAMES], stem_ring[TM_STEMS][2u * REC_FRAMES];
static _Atomic uint32_t rec_w, rec_r, rec_done, rec_lost;
static uint32_t rec_sent;       /* sous rec_lock */
static os_unfair_lock rec_lock = OS_UNFAIR_LOCK_INIT;
static enum { REC_OFF, REC_ARMED, REC_ON } rec;         /* fil audio */

static void rec_block(const float *l0, const float *r0, uint32_t n, uint64_t pos)
{
    uint32_t i = 0, w, k, j;
    if (rec == REC_OFF)
        return;
    if (rec == REC_ARMED) {
        if (!eng_playing())     /* en lecture on part tout de suite, même sur un silence : la mesure est gardée */
            while (i < n && l0[i] < 1e-4f && l0[i] > -1e-4f && r0[i] < 1e-4f && r0[i] > -1e-4f)
                i++;
        if (i == n)
            return;
        rec = REC_ON;
    }
    w = atomic_load_explicit(&rec_w, memory_order_relaxed);
    if (REC_FRAMES - (w - atomic_load_explicit(&rec_r, memory_order_acquire)) < n - i) {
        atomic_fetch_add_explicit(&rec_lost, n - i, memory_order_relaxed);
        return;
    }
    for (k = 0; k < TM_STEMS; k++) {
        const float *l = eng_stem(k, 0), *r = eng_stem(k, 1);
        for (j = i; j < n; j++) {
            uint32_t to = 2u * ((w + j - i) % REC_FRAMES), from = (uint32_t)((pos + j) % ENG_TAP);
            stem_ring[k][to] = l[from];
            stem_ring[k][to + 1u] = r[from];
        }
    }
    for (; i < n; i++, w++) {
        rec_ring[2u * (w % REC_FRAMES)] = l0[i];
        rec_ring[2u * (w % REC_FRAMES) + 1u] = r0[i];
    }
    atomic_store_explicit(&rec_w, w, memory_order_release);
}
uint32_t tm_record(bool on)
{
    os_unfair_lock_lock(&rec_lock);
    uint32_t id = ++rec_sent;
    if (on) {                   /* l'ancien enregistrement est fini : le lecteur repart de zéro */
        atomic_store(&rec_r, atomic_load(&rec_w));
        atomic_store(&rec_lost, 0);
    }
    push(EV_RECORD, id, on);
    os_unfair_lock_unlock(&rec_lock);
    return id;
}
uint32_t tm_record_done(void) { return atomic_load_explicit(&rec_done, memory_order_acquire); }
uint32_t tm_record_lost(void) { return atomic_load_explicit(&rec_lost, memory_order_relaxed); }
uint32_t tm_record_ready(void) { return atomic_load_explicit(&rec_w, memory_order_acquire) - atomic_load_explicit(&rec_r, memory_order_relaxed); }
void tm_record_stem(uint32_t k, float *out, uint32_t frames)
{
    uint32_t r = atomic_load_explicit(&rec_r, memory_order_relaxed), i;
    for (i = 0; k < TM_STEMS && i < frames; i++) {
        out[2u * i] = stem_ring[k][2u * ((r + i) % REC_FRAMES)];
        out[2u * i + 1u] = stem_ring[k][2u * ((r + i) % REC_FRAMES) + 1u];
    }
}
uint32_t tm_record_read(float *out, uint32_t frames)
{
    uint32_t r = atomic_load_explicit(&rec_r, memory_order_relaxed), n = atomic_load_explicit(&rec_w, memory_order_acquire) - r, i;
    n = n < frames ? n : frames;
    for (i = 0; i < n; i++) {
        out[2u * i] = rec_ring[2u * ((r + i) % REC_FRAMES)];
        out[2u * i + 1u] = rec_ring[2u * ((r + i) % REC_FRAMES) + 1u];
    }
    atomic_store_explicit(&rec_r, r + n, memory_order_release);
    return n;
}

/* ---- */
static _Atomic int keep_result = 1;
#define HOLD_MS 24u             /* un contact dure au moins ça : l'écran et ses pages ne lisent qu'une image sur deux */
static uint32_t touched[41];    /* quand chaque bouton, chaque touche a changé pour la dernière fois */

static bool too_soon(uint32_t i)
{
    uint32_t now = eng_now_ms();
    if (touched[i] && now - touched[i] < HOLD_MS)
        return true;
    touched[i] = now ? now : 1u;
    return false;
}
static void take_events(uint32_t done)
{
    uint32_t r = atomic_load_explicit(&ev_r, memory_order_relaxed), w = atomic_load_explicit(&ev_w, memory_order_acquire);
    for (; r != w; r++) {
        event_t e = ev[r % EVENTS];
        /* la même touche, trop vite : ce geste et les suivants attendent, dans l'ordre */
        if ((e.kind == EV_BTN && too_soon(e.id)) || (e.kind == EV_KEY && too_soon(14u + e.id)))
            break;
        if (e.kind == EV_MIDI && !eng_midi_room())
            break;                  /* le firmware jette tout quand son tampon déborde : le reste attend */
        switch (e.kind) {
        case EV_BTN: eng_button(e.id, e.value); break;
        case EV_KEY: eng_key(e.id, e.value); break;
        case EV_ENC: eng_encoder(e.id, e.value); break;
        case EV_MASTER: eng_master((uint32_t)e.value); break;
        case EV_SELECT: eng_select(e.id); break;
        case EV_SAVE: eng_save(e.id); break;
        case EV_KEEP: atomic_store_explicit(&keep_result, eng_keep(), memory_order_release); break;
        case EV_MIDI: eng_midi(e.id, age_of(e.time, done) * 10u / 441u); break;
        case EV_CLOCK: eng_clock(e.value); break;
        case EV_RECORD:
            rec = e.value ? REC_ARMED : REC_OFF;
            atomic_store_explicit(&rec_done, e.id, memory_order_release);
            break;
        }
    }
    atomic_store_explicit(&ev_r, r, memory_order_release);
}

void tm_button(uint32_t b, bool down) { if (b < 14u) push(EV_BTN, b, down); }
void tm_key(uint32_t k, bool down) { if (k < 27u) push(EV_KEY, k, down); }
void tm_encoder(uint32_t e, int32_t steps) { if (e < 7u && steps) push(EV_ENC, e, steps); }
void tm_master(uint32_t v) { push(EV_MASTER, 0, (int32_t)(v > 1023u ? 1023u : v)); }
void tm_select(uint32_t t) { if (t < TM_TRACKS) push(EV_SELECT, t, 0); }
void tm_follow_clock(bool on) { push(EV_CLOCK, 0, on); }
void tm_save(uint32_t slot) { if (slot < 4u) push(EV_SAVE, slot, 0); }
void tm_keep(void) { atomic_store_explicit(&keep_result, 0, memory_order_release); push(EV_KEEP, 0, 0); }
int tm_keep_result(void) { return atomic_load_explicit(&keep_result, memory_order_acquire); }
void tm_midi(uint32_t pkt, uint64_t t)
{
    if ((pkt & 15u) != 15u)
        atomic_fetch_add_explicit(&midi_seen, 1u, memory_order_relaxed);
    push_at(EV_MIDI, pkt, 0, t);
}

/* ---- ce que l'app lit : des copies, refaites toutes les 15 ms de la machine */
static os_unfair_lock out_lock = OS_UNFAIR_LOCK_INIT;
static uint16_t out_fb[TM_LCD * TM_LCD];
static uint8_t out_flash[TM_FLASH];
static bool out_flash_new;
static tm_state_t out;
static tm_slot_t out_slots[4];
static float peak_l, peak_r, now_l, now_r;
static uint32_t frame_no, published, draws, writes, thorough_in;

static void publish(void)       /* sous out_lock */
{
    uint32_t i;
    if (draws != eng_draws()) {
        const uint16_t *s = eng_screen();
        draws = eng_draws();
        for (i = 0; i < TM_LCD * TM_LCD; i++)
            out_fb[i] = (uint16_t)(s[i] << 8 | s[i] >> 8);
        frame_no++;
    }
    if (writes != eng_flash_writes()) {
        writes = eng_flash_writes();
        memcpy(out_flash, eng_flash(), TM_FLASH);
        out_flash_new = true;
        eng_slots(out_slots);
        thorough_in = 0;
    }
    eng_state(&out, !thorough_in);      /* une somme de toute la musique : quelques fois par seconde suffisent */
    thorough_in = thorough_in ? thorough_in - 1u : 16u;
    out.frame = frame_no;
}

void tm_boot(const uint8_t *flash)
{
    if (!outs_ready)
        semaphore_create(mach_task_self(), &outs_ready, SYNC_POLICY_FIFO, 0);
    eng_boot(flash);
    os_unfair_lock_lock(&out_lock);
    memcpy(out_flash, eng_flash(), TM_FLASH);
    writes = eng_flash_writes();
    eng_slots(out_slots);
    publish();
    out_flash_new = writes != 0;
    os_unfair_lock_unlock(&out_lock);
}

void tm_render(float *left, float *right, uint32_t frames, uint64_t host_time)
{
    uint32_t done = 0;
    block_starts(host_time);
    out_starts(host_time);
    while (frames) {
        uint32_t n = frames < 128u ? frames : 128u, i;
        const float *a, *b;
        uint64_t pos;
        take_events(done);
        done += n;
        pos = eng_position();
        a = eng_render(n, 0);
        b = eng_render(n, 1);
        send_out();
        rec_block(a, b, n, pos);
        for (i = 0; i < n; i++) {
            float l = a[i], r = b[i];
            left[i] = l;
            if (right)
                right[i] = r;
            l = l < 0 ? -l : l;
            r = r < 0 ? -r : r;
            now_l = l > now_l ? l : now_l;
            now_r = r > now_r ? r : now_r;
        }
        left += n;
        if (right)
            right += n;
        frames -= n;
        if (os_unfair_lock_trylock(&out_lock)) {
            peak_l = now_l > peak_l ? now_l : peak_l;
            peak_r = now_r > peak_r ? now_r : peak_r;
            now_l = now_r = 0;
            if (eng_now_ms() - published >= 15u) {
                published = eng_now_ms();
                publish();
            }
            os_unfair_lock_unlock(&out_lock);
        }
    }
}

tm_state_t tm_state(void)
{
    os_unfair_lock_lock(&out_lock);
    tm_state_t s = out;
    os_unfair_lock_unlock(&out_lock);
    s.midi_sent = atomic_load_explicit(&midi_sent, memory_order_relaxed);
    s.midi_seen = atomic_load_explicit(&midi_seen, memory_order_relaxed);
    return s;
}
void tm_slots(tm_slot_t slots[4])
{
    os_unfair_lock_lock(&out_lock);
    memcpy(slots, out_slots, sizeof out_slots);
    os_unfair_lock_unlock(&out_lock);
}
void tm_screen(uint16_t *rgb565)
{
    os_unfair_lock_lock(&out_lock);
    memcpy(rgb565, out_fb, sizeof out_fb);
    os_unfair_lock_unlock(&out_lock);
}
void tm_take_peaks(float *l, float *r)
{
    os_unfair_lock_lock(&out_lock);
    *l = peak_l;
    *r = peak_r;
    peak_l = peak_r = 0;
    os_unfair_lock_unlock(&out_lock);
}
bool tm_take_flash(uint8_t *flash)
{
    os_unfair_lock_lock(&out_lock);
    bool n = out_flash_new;
    if (n)
        memcpy(flash, out_flash, TM_FLASH);
    out_flash_new = false;
    os_unfair_lock_unlock(&out_lock);
    return n;
}
