/* MechKeys shared core: decodes the embedded switch recordings once, then plays them
 * through a small voice pool with slight random pitch, volume and stereo variation. */
#define MA_NO_FLAC
#define MA_NO_ENCODING
#define MA_NO_GENERATION
#define MINIAUDIO_IMPLEMENTATION
#include "../third_party/miniaudio/miniaudio.h"

#include "mechkeys.h"
#include "sounds_data.h"

#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#ifndef MECHKEYS_VERSION
#define MECHKEYS_VERSION MECHKEYS_VERSION_FALLBACK
#endif

#define MK_RATE 44100
#define MK_MAX_PACKS 64
#define MK_VOICES 32
#define MK_MAX_CODE 768
#define MK_REPEAT_GAP_MS 1100 /* longer than any OS key-repeat delay, so a gap this big means a fresh press */

/* ---------- logging ---------- */

static mk_log_fn g_log_sink;

void mk_set_log(mk_log_fn fn) { g_log_sink = fn; }

void mk_log(const char *fmt, ...) {
    char line[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    if (g_log_sink) g_log_sink(line);
    else { fputs(line, stdout); fputc('\n', stdout); fflush(stdout); }
}

const char *mk_version(void) { return MECHKEYS_VERSION; }

/* ---------- keyboard layout (evdev codes, left to right per physical row) ---------- */

enum { KIND_GENERIC, KIND_SPACE, KIND_ENTER, KIND_BACKSPACE };

typedef struct { signed char row; signed char kind; float pan; } key_info;

static key_info g_keys[MK_MAX_CODE];

static void add_row(int sound_row, const int *codes, int count) {
    for (int i = 0; i < count; i++) {
        int c = codes[i];
        float x = count > 1 ? (float)i / (float)(count - 1) * 2.0f - 1.0f : 0.0f;
        g_keys[c].row = (signed char)sound_row;
        g_keys[c].pan = x * 0.5f;
        g_keys[c].kind = c == 57 ? KIND_SPACE : c == 28 ? KIND_ENTER : c == 14 ? KIND_BACKSPACE : KIND_GENERIC;
    }
}

static void build_layout(void) {
    for (int i = 0; i < MK_MAX_CODE; i++) { g_keys[i].row = 2; g_keys[i].pan = 0.45f; g_keys[i].kind = KIND_GENERIC; }
    static const int frow[] = {1, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 87, 88};          /* esc F1-F12 */
    static const int nrow[] = {41, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14};             /* ` 1-0 - = backspace */
    static const int r1[]   = {15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 43};     /* tab q..p [ ] \ */
    static const int r2[]   = {58, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 28};         /* caps a..' enter */
    static const int r3[]   = {42, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54};             /* shift z../ rshift */
    static const int r4[]   = {29, 125, 56, 57, 100, 126, 127, 97, 105, 108, 103, 106};     /* ctrl win alt space altgr win menu rctrl arrows */
    add_row(0, frow, (int)(sizeof frow / sizeof *frow));
    add_row(0, nrow, (int)(sizeof nrow / sizeof *nrow));
    add_row(1, r1, (int)(sizeof r1 / sizeof *r1));
    add_row(2, r2, (int)(sizeof r2 / sizeof *r2));
    add_row(3, r3, (int)(sizeof r3 / sizeof *r3));
    add_row(4, r4, (int)(sizeof r4 / sizeof *r4));
    g_keys[96]  = (key_info){4, KIND_ENTER, 0.6f};      /* keypad enter */
    g_keys[111] = (key_info){0, KIND_BACKSPACE, 0.5f};  /* delete */
}

/* ---------- packs ---------- */

/* press slots: 0-4 GENERIC_R0..R4, 5 SPACE, 6 ENTER, 7 BACKSPACE. release slots: 0 GENERIC, 1 SPACE, 2 ENTER, 3 BACKSPACE */
typedef struct {
    const char *id, *name;
    char press[8][96];
    char release[4][96];
    /* Per-key packs: every key's own press and release, as index + 1 into g_slices (0 = none). */
    int per_key;
    const float *keyed_pcm;
    ma_uint64 keyed_frames;
    short key_press[MK_MAX_CODE];
    short key_release[MK_MAX_CODE];
} pack;

static pack g_packs[MK_MAX_PACKS];
static int g_pack_count;
static void *g_pcm[1024];
static int g_pcm_count;
static char g_slices[4096][48]; /* registered names of per-key slices */
static int g_slice_count;

static int press_slot(const char *n) {
    if (!strncmp(n, "GENERIC_R", 9) && n[9] >= '0' && n[9] <= '4' && !n[10]) return n[9] - '0';
    if (!strcmp(n, "SPACE")) return 5;
    if (!strcmp(n, "ENTER")) return 6;
    if (!strcmp(n, "BACKSPACE")) return 7;
    return -1;
}

static int release_slot(const char *n) {
    if (!strcmp(n, "GENERIC")) return 0;
    if (!strcmp(n, "SPACE")) return 1;
    if (!strcmp(n, "ENTER")) return 2;
    if (!strcmp(n, "BACKSPACE")) return 3;
    return -1;
}

#define KEY_J 36 /* a mid-board key: the stand-in for keys a per-key pack has no recording of */

static const char *keyed(const short *table, int code) {
    int i = table[code] ? table[code] : table[KEY_J];
    for (int c = 0; !i && c < MK_MAX_CODE; c++) i = table[c];
    return i ? g_slices[i - 1] : NULL;
}

static const char *pick_press(const pack *p, int code) {
    if (p->per_key) return keyed(p->key_press, code);
    key_info k = g_keys[code];
    const char *generic = p->press[k.row][0] ? p->press[k.row] : p->press[2][0] ? p->press[2] : NULL;
    if (!generic) for (int i = 0; i < 5 && !generic; i++) if (p->press[i][0]) generic = p->press[i];
    int special = k.kind == KIND_SPACE ? 5 : k.kind == KIND_ENTER ? 6 : k.kind == KIND_BACKSPACE ? 7 : -1;
    return special >= 0 && p->press[special][0] ? p->press[special] : generic;
}

static const char *pick_release(const pack *p, int code) {
    if (p->per_key) return keyed(p->key_release, code);
    key_info k = g_keys[code];
    int special = k.kind == KIND_SPACE ? 1 : k.kind == KIND_ENTER ? 2 : k.kind == KIND_BACKSPACE ? 3 : -1;
    if (special >= 0 && p->release[special][0]) return p->release[special];
    return p->release[0][0] ? p->release[0] : NULL;
}

/* ---------- engine ---------- */

static ma_engine g_engine;
static int g_engine_ready;
static ma_sound g_voices[MK_VOICES];
static int g_voice_live[MK_VOICES];
static int g_next_voice;
static int g_current_pack;
static float g_volume = 0.7f;
static int g_release_on = 1;
static int g_enabled = 1;
static unsigned char g_held[MK_MAX_CODE];
static unsigned long long g_last_down[MK_MAX_CODE];
static unsigned long g_plays; /* counted for the self-test */
static unsigned int g_rng = 0x9E3779B9u;

static float rnd(float lo, float hi) {
    g_rng ^= g_rng << 13; g_rng ^= g_rng >> 17; g_rng ^= g_rng << 5;
    return lo + (hi - lo) * (float)(g_rng & 0xFFFFFF) / (float)0xFFFFFF;
}

/* Registers [start_ms, end_ms) of a per-key pack's audio under a name and returns its index + 1 (0 if empty). */
static short register_slice(ma_resource_manager *rm, const pack *p, float start_ms, float end_ms) {
    ma_uint64 a = (ma_uint64)(start_ms * MK_RATE / 1000.0f), b = (ma_uint64)(end_ms * MK_RATE / 1000.0f);
    if (b > p->keyed_frames) b = p->keyed_frames;
    if (b <= a) return 0;
    char name[48]; /* pack index, not id: ids may share a prefix */
    snprintf(name, sizeof name, "p%d/k/%llu-%llu", (int)(p - g_packs), (unsigned long long)a, (unsigned long long)b);
    for (int i = 0; i < g_slice_count; i++) if (!strcmp(g_slices[i], name)) return (short)(i + 1);
    if (g_slice_count == (int)(sizeof g_slices / sizeof *g_slices)) return 0;
    if (ma_resource_manager_register_decoded_data(rm, name, p->keyed_pcm + a, b - a, ma_format_f32, 1, MK_RATE) != MA_SUCCESS) return 0;
    memcpy(g_slices[g_slice_count], name, sizeof name);
    return (short)(++g_slice_count);
}

static int load_packs(ma_resource_manager *rm) {
    ma_decoder_config dc = ma_decoder_config_init(ma_format_f32, 1, MK_RATE);
    for (int i = 0; i < mk_sound_file_count; i++) {
        const mk_sound_file *f = &mk_sound_files[i];
        int pi = -1;
        for (int j = 0; j < g_pack_count; j++) if (!strcmp(g_packs[j].id, f->pack_id)) { pi = j; break; }
        if (pi < 0) {
            if (g_pack_count == MK_MAX_PACKS) continue;
            pi = g_pack_count++;
            memset(&g_packs[pi], 0, sizeof g_packs[pi]);
            g_packs[pi].id = f->pack_id;
            g_packs[pi].name = f->pack_name;
        }
        int slot = f->is_release == 2 ? 0 : f->is_release ? release_slot(f->name) : press_slot(f->name);
        if (slot < 0 || g_pcm_count == (int)(sizeof g_pcm / sizeof *g_pcm)) continue;

        ma_uint64 frames = 0;
        void *pcm = NULL;
        if (ma_decode_memory(f->data, f->size, &dc, &frames, &pcm) != MA_SUCCESS || frames == 0) {
            if (pcm) ma_free(pcm, NULL); /* a zero-frame decode still allocates */
            mk_log("warning: could not decode %s/%s/%s", f->pack_id, f->is_release ? "release" : "press", f->name);
            continue;
        }
        if (f->is_release == 2) { /* per-key pack audio: sliced below, kept whole */
            g_packs[pi].per_key = 1;
            g_packs[pi].keyed_pcm = pcm;
            g_packs[pi].keyed_frames = frames;
            g_pcm[g_pcm_count++] = pcm;
            continue;
        }
        char *dst = f->is_release ? g_packs[pi].release[slot] : g_packs[pi].press[slot];
        snprintf(dst, 96, "%s/%s/%s", f->pack_id, f->is_release ? "release" : "press", f->name);
        if (ma_resource_manager_register_decoded_data(rm, dst, pcm, frames, ma_format_f32, 1, MK_RATE) != MA_SUCCESS) {
            ma_free(pcm, NULL);
            dst[0] = 0;
            continue;
        }
        g_pcm[g_pcm_count++] = pcm;
    }
    /* Per-key packs: register each key's slice as a view into the pack audio (no copy). Keys that share a
     * slice share one registration. */
    for (int i = 0; i < mk_key_slice_count; i++) {
        const mk_key_slice *ks = &mk_key_slices[i];
        int pi = mk_pack_find(ks->pack_id);
        if (pi < 0 || !g_packs[pi].keyed_pcm || ks->code < 0 || ks->code >= MK_MAX_CODE) continue;
        g_packs[pi].key_press[ks->code] = register_slice(rm, &g_packs[pi], ks->press_start, ks->press_end);
        g_packs[pi].key_release[ks->code] = register_slice(rm, &g_packs[pi], ks->release_start, ks->release_end);
    }
    /* Packs without any press sound are useless; drop them. */
    int kept = 0;
    for (int i = 0; i < g_pack_count; i++) {
        int has = 0;
        for (int s = 0; s < 5; s++) has |= g_packs[i].press[s][0] != 0;
        for (int c = 0; c < MK_MAX_CODE && !has; c++) has |= g_packs[i].key_press[c] != 0;
        if (has) g_packs[kept++] = g_packs[i];
    }
    g_pack_count = kept;
    return g_pack_count > 0 ? 0 : -1;
}

int mk_init(int no_device) {
    if (g_engine_ready) return 0;
    build_layout();
    ma_engine_config cfg = ma_engine_config_init();
    cfg.channels = 2;
    if (no_device) { cfg.noDevice = MA_TRUE; cfg.sampleRate = MK_RATE; }
    else cfg.periodSizeInMilliseconds = 10; /* low latency so the click lands with the key */
    if (ma_engine_init(&cfg, &g_engine) != MA_SUCCESS) { mk_log("error: could not open audio output"); return -1; }
    g_engine_ready = 1;
    if (load_packs(ma_engine_get_resource_manager(&g_engine)) != 0) {
        mk_log("error: no sound packs could be loaded");
        mk_uninit();
        return -1;
    }
    return 0;
}

void mk_uninit(void) {
    if (!g_engine_ready) return;
    for (int i = 0; i < MK_VOICES; i++) if (g_voice_live[i]) { ma_sound_uninit(&g_voices[i]); g_voice_live[i] = 0; }
    ma_resource_manager *rm = ma_engine_get_resource_manager(&g_engine);
    for (int i = 0; i < g_pack_count; i++) {
        for (int s = 0; s < 8; s++) if (g_packs[i].press[s][0]) ma_resource_manager_unregister_data(rm, g_packs[i].press[s]);
        for (int s = 0; s < 4; s++) if (g_packs[i].release[s][0]) ma_resource_manager_unregister_data(rm, g_packs[i].release[s]);
    }
    for (int i = 0; i < g_slice_count; i++) ma_resource_manager_unregister_data(rm, g_slices[i]);
    g_slice_count = 0;
    ma_engine_uninit(&g_engine);
    for (int i = 0; i < g_pcm_count; i++) ma_free(g_pcm[i], NULL);
    g_pcm_count = 0;
    g_pack_count = 0;
    g_engine_ready = 0;
}

/* Pitch for one press. Classic packs reuse one recording per row, so each key gets its own fixed tone (as keys
 * at different spots on a plate do) plus a little variation; per-key packs only get the variation. */
static float key_pitch(int code, int per_key) {
    float jitter = rnd(-0.006f, 0.006f);
    if (per_key) return 1.0f + jitter;
    unsigned int h = (unsigned int)(code + 1) * 2654435761u;
    h ^= h >> 15;
    return 1.0f + ((float)(h % 1000) / 1000.0f - 0.5f) * 0.07f + jitter;
}

static void play(const char *name, float pan, float gain, float pitch) {
    if (!g_engine_ready || !name) return;
    /* Prefer a voice that has finished; otherwise cut the oldest one. */
    int v = -1;
    for (int n = 0; n < MK_VOICES; n++) {
        int i = (g_next_voice + n) % MK_VOICES;
        if (!g_voice_live[i] || !ma_sound_is_playing(&g_voices[i])) { v = i; break; }
    }
    if (v < 0) v = g_next_voice;
    g_next_voice = (v + 1) % MK_VOICES;
    if (g_voice_live[v]) { ma_sound_uninit(&g_voices[v]); g_voice_live[v] = 0; }
    if (ma_sound_init_from_file(&g_engine, name, MA_SOUND_FLAG_NO_SPATIALIZATION, NULL, NULL, &g_voices[v]) != MA_SUCCESS) return;
    g_voice_live[v] = 1;
    ma_sound_set_pitch(&g_voices[v], pitch);
    ma_sound_set_volume(&g_voices[v], g_volume * gain * rnd(0.88f, 1.0f));
    ma_sound_set_pan(&g_voices[v], pan);
    ma_sound_start(&g_voices[v]);
    g_plays++;
}

int mk_pack_count(void) { return g_pack_count; }
const char *mk_pack_id(int i) { return i >= 0 && i < g_pack_count ? g_packs[i].id : ""; }
const char *mk_pack_name(int i) { return i >= 0 && i < g_pack_count ? g_packs[i].name : ""; }
int mk_pack_find(const char *id) {
    /* Switches from 1.0 that were replaced by per-key recordings, so saved settings and --switch still work. */
    static const char *legacy[][2] = {{"mxblue", "mxblue-pbt"}, {"mxbrown", "mxbrown-pbt"}, {"mxblack", "mxblack-pbt"}, {"topre", "topre-purple"}};
    for (size_t l = 0; id && l < sizeof legacy / sizeof *legacy; l++) if (!strcmp(id, legacy[l][0])) id = legacy[l][1];
    for (int i = 0; id && i < g_pack_count; i++) if (!strcmp(g_packs[i].id, id)) return i;
    return -1;
}
void mk_set_pack(int i) { if (i >= 0 && i < g_pack_count) g_current_pack = i; }
int mk_get_pack(void) { return g_current_pack; }
void mk_set_volume(float v) { g_volume = v < 0 ? 0 : v > 1 ? 1 : v; }
float mk_get_volume(void) { return g_volume; }
void mk_set_release_sounds(int on) { g_release_on = on; }
void mk_set_enabled(int on) { g_enabled = on; }

void mk_key(int code, int down, unsigned long long now_ms) {
    if (code < 0 || code >= MK_MAX_CODE || g_pack_count == 0) return;
    const pack *p = &g_packs[g_current_pack];
    key_info k = g_keys[code];
    if (down) {
        int repeat = g_held[code] && now_ms - g_last_down[code] < MK_REPEAT_GAP_MS;
        g_last_down[code] = now_ms;
        if (repeat) return; /* a held key clicks once, like a real switch */
        g_held[code] = 1;
        if (g_enabled) play(pick_press(p, code), k.pan, 1.0f, key_pitch(code, p->per_key));
    } else {
        int was_held = g_held[code];
        g_held[code] = 0;
        if (was_held && g_enabled && g_release_on) play(pick_release(p, code), k.pan, 0.8f, key_pitch(code, p->per_key));
    }
}

void mk_preview(void) {
    if (g_pack_count) play(pick_press(&g_packs[g_current_pack], KEY_J), 0.0f, 1.0f, 1.0f);
}

/* ---------- self-test ---------- */

static float mix_peak(ma_uint64 frames) {
    float buf[2 * 512];
    float peak = 0;
    while (frames > 0) {
        ma_uint64 chunk = frames < 512 ? frames : 512, got = 0;
        ma_engine_read_pcm_frames(&g_engine, buf, chunk, &got);
        for (ma_uint64 i = 0; i < got * 2; i++) { float a = buf[i] < 0 ? -buf[i] : buf[i]; if (a > peak) peak = a; }
        if (got == 0) break;
        frames -= got;
    }
    return peak;
}

int mk_selftest(void) {
    mk_log("MechKeys %s self-test", mk_version());
    if (mk_init(1) != 0) { mk_log("selftest FAILED: init"); return 1; }
    int failed = 0;
    mk_log("packs loaded: %d", g_pack_count);

    static const int probe[] = {1, 16, 30, 44, 29, 57, 28, 14, 96, 102};
    for (int i = 0; i < g_pack_count; i++) {
        int presses = 0, releases = 0;
        for (int s = 0; s < 8; s++) presses += g_packs[i].press[s][0] != 0;
        for (int s = 0; s < 4; s++) releases += g_packs[i].release[s][0] != 0;
        if (g_packs[i].per_key) {
            int keys = 0;
            for (int c = 0; c < MK_MAX_CODE; c++) keys += g_packs[i].key_press[c] != 0;
            mk_log("  %s [%s] per-key: %d keys", g_packs[i].id, g_packs[i].name, keys);
            /* Different keys must really play different recordings. */
            if (pick_press(&g_packs[i], 30) == pick_press(&g_packs[i], 38)) {
                mk_log("  FAIL %s: A and L share one sound", g_packs[i].id);
                failed = 1;
            }
            /* Ground truth, independent of the generated tables: these keys (Linux evdev codes) must play the
             * slice the pack's config gives under the key's Mechvibes name. */
            static const struct { const char *name; int code; } check[] = {{"KeyA", 30}, {"KeyS", 31}, {"Space", 57}, {"ShiftLeft", 42}};
            for (size_t c = 0; c < sizeof check / sizeof *check; c++) {
                const mk_key_slice *ks = NULL;
                for (int x = 0; x < mk_key_slice_count; x++)
                    if (mk_key_slices[x].pack_id && !strcmp(mk_key_slices[x].pack_id, g_packs[i].id) && !strcmp(mk_key_slices[x].key_name, check[c].name)) ks = &mk_key_slices[x];
                const char *got = pick_press(&g_packs[i], check[c].code);
                const char *slash = got ? strchr(got, '/') : NULL;
                char want[32];
                if (ks) snprintf(want, sizeof want, "/k/%llu-%llu", (unsigned long long)(ks->press_start * MK_RATE / 1000.0f),
                                 (unsigned long long)(ks->press_end * MK_RATE / 1000.0f));
                if (!ks || !slash || strcmp(slash, want)) {
                    mk_log("  FAIL %s: %s plays the wrong recording", g_packs[i].id, check[c].name);
                    failed = 1;
                }
            }
        } else {
            mk_log("  %s [%s] press=%d release=%d", g_packs[i].id, g_packs[i].name, presses, releases);
        }
        for (size_t j = 0; j < sizeof probe / sizeof *probe; j++) {
            if (!pick_press(&g_packs[i], probe[j]) || !pick_release(&g_packs[i], probe[j])) {
                mk_log("  FAIL %s: key %d has no sound", g_packs[i].id, probe[j]);
                failed = 1;
            }
        }
    }

    /* Type "hello world" + Enter on every pack and check the mix is audible. */
    static const int phrase[] = {35, 18, 38, 38, 24, 57, 17, 24, 19, 38, 32, 28, 42, 14};
    unsigned long long t = 0;
    for (int i = 0; i < g_pack_count; i++) {
        mk_set_pack(i);
        float peak = 0;
        for (size_t j = 0; j < sizeof phrase / sizeof *phrase; j++) {
            mk_key(phrase[j], 1, t += 60);
            float a = mix_peak(MK_RATE / 20);
            mk_key(phrase[j], 0, t += 60);
            float b = mix_peak(MK_RATE / 20);
            if (a > peak) peak = a;
            if (b > peak) peak = b;
        }
        if (peak < 0.01f) { mk_log("  FAIL %s: mix is silent (peak %.4f)", g_packs[i].id, peak); failed = 1; }
    }

    /* Classic packs: each key's fixed tone must be stable for that key and differ between keys. */
    {
        static const int tone_keys[] = {30, 38, 57};
        int bucket[3];
        for (int k = 0; k < 3; k++) {
            float lo = 9, hi = 0, sum = 0;
            for (int r = 0; r < 20; r++) { float v = key_pitch(tone_keys[k], 0); lo = v < lo ? v : lo; hi = v > hi ? v : hi; sum += v; }
            if (hi - lo > 0.013f) { mk_log("  FAIL tone for key %d is not stable", tone_keys[k]); failed = 1; }
            bucket[k] = (int)(sum / 20 * 1000);
        }
        if (bucket[0] == bucket[1] || bucket[1] == bucket[2] || bucket[0] == bucket[2]) { mk_log("  FAIL keys do not get different tones"); failed = 1; }
    }

    /* Key repeat: held key clicks once; a press after a long silent gap counts as new (lost key-up). */
    mk_set_pack(0);
    unsigned long before = g_plays;
    mk_key(30, 1, t += 100);
    mk_key(30, 1, t += 30);
    mk_key(30, 1, t += 30);
    if (g_plays - before != 1) { mk_log("  FAIL repeat: %lu plays for one held key", g_plays - before); failed = 1; }
    before = g_plays;
    mk_key(30, 1, t += 5000);
    if (g_plays - before != 1) { mk_log("  FAIL stuck key: press after gap did not play"); failed = 1; }
    before = g_plays;
    mk_key(30, 0, t += 50);
    mk_key(30, 0, t += 50);
    if (g_plays - before != 1) { mk_log("  FAIL release: %lu plays for one release", g_plays - before); failed = 1; }
    before = g_plays;
    mk_set_enabled(0);
    mk_key(31, 1, t += 50);
    mk_set_enabled(1);
    if (g_plays != before) { mk_log("  FAIL disabled: sound played while off"); failed = 1; }

    mk_uninit();
    mk_log(failed ? "selftest FAILED" : "selftest done");
    return failed;
}
