/* MechKeys shared core for Windows and Linux.
 * Plays embedded mechanical switch recordings for key events.
 * Key codes are Linux evdev codes (KEY_*). The Windows front end translates its scan codes to these. */
#ifndef MECHKEYS_H
#define MECHKEYS_H

#ifdef __cplusplus
extern "C" {
#endif

#define MECHKEYS_VERSION_FALLBACK "0.0.0-dev"

/* Optional: route log lines somewhere other than stdout (the Windows GUI build has no console). */
typedef void (*mk_log_fn)(const char *line);
void mk_set_log(mk_log_fn fn);
void mk_log(const char *fmt, ...);

/* no_device = 1 mixes into memory instead of a sound card (used by the self-test on CI). Returns 0 on success. */
int  mk_init(int no_device);
void mk_uninit(void);

int         mk_pack_count(void);
const char *mk_pack_id(int index);
const char *mk_pack_name(int index);
int         mk_pack_find(const char *id);   /* -1 if unknown */
void        mk_set_pack(int index);
int         mk_get_pack(void);

void  mk_set_volume(float volume);          /* 0..1 */
float mk_get_volume(void);
void  mk_set_release_sounds(int on);
void  mk_set_enabled(int on);

/* down = 1 press, 0 release. now_ms is a monotonic clock in milliseconds.
 * Auto-repeat presses are ignored here, so front ends can pass every event they see. */
void mk_key(int evdev_code, int down, unsigned long long now_ms);

/* Plays one press of the current switch, for previews in menus. */
void mk_preview(void);

/* Loads every pack, checks each key class resolves, mixes a typed phrase offline and checks it is audible.
 * Returns 0 on pass. Call without mk_init. */
int mk_selftest(void);

const char *mk_version(void);

#ifdef __cplusplus
}
#endif
#endif
