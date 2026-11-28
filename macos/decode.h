/* Decodes an audio file to mono float samples at 44.1 kHz with miniaudio.
 * Used by the Mac app instead of AVAudioFile, which does not trim MP3 encoder delay
 * (that would shift every per-key slice by about 13 ms). */
#ifndef MECHKEYS_DECODE_H
#define MECHKEYS_DECODE_H

/* Returns a buffer of *frames samples, or NULL on failure. Free it with mk_decode_free. */
float *mk_decode_file(const char *path, unsigned long long *frames);
void mk_decode_free(float *samples);

#endif
