/* Embedded switch recordings, generated into build/ by scripts/embed_sounds.py. */
#ifndef MECHKEYS_SOUNDS_DATA_H
#define MECHKEYS_SOUNDS_DATA_H

typedef struct {
    const char *pack_id;
    const char *pack_name;
    int is_release;               /* 0 = press, 1 = release, 2 = per-key pack audio (sliced by mk_key_slices) */
    const char *name;             /* GENERIC_R0..R4, GENERIC, SPACE, ENTER, BACKSPACE, or KEYED */
    const unsigned char *data;    /* encoded mp3/wav bytes */
    unsigned int size;
} mk_sound_file;

/* One key of a per-key pack: where its press and release sit in the pack audio, in ms (release 0,0 if none). */
typedef struct {
    const char *pack_id;
    const char *key_name;         /* Mechvibes key name, e.g. KeyA (kept for the self-test) */
    int code;                     /* Linux evdev key code */
    float press_start, press_end, release_start, release_end;
} mk_key_slice;

extern const int mk_sound_file_count;
extern const mk_sound_file mk_sound_files[];
extern const int mk_key_slice_count;
extern const mk_key_slice mk_key_slices[];

#endif
