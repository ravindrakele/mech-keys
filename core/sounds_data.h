/* Embedded switch recordings, generated into build/ by scripts/embed_sounds.py. */
#ifndef MECHKEYS_SOUNDS_DATA_H
#define MECHKEYS_SOUNDS_DATA_H

typedef struct {
    const char *pack_id;
    const char *pack_name;
    int is_release;               /* 0 = press, 1 = release */
    const char *name;             /* GENERIC_R0..R4, GENERIC, SPACE, ENTER, BACKSPACE */
    const unsigned char *data;    /* encoded mp3/wav bytes */
    unsigned int size;
} mk_sound_file;

extern const int mk_sound_file_count;
extern const mk_sound_file mk_sound_files[];

#endif
