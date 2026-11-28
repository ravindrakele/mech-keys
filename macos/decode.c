#define MA_NO_DEVICE_IO
#define MA_NO_ENGINE
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_GENERATION
#define MA_NO_ENCODING
#define MA_NO_FLAC
#define MINIAUDIO_IMPLEMENTATION
#include "../third_party/miniaudio/miniaudio.h"
#include "decode.h"

float *mk_decode_file(const char *path, unsigned long long *frames) {
    ma_decoder_config cfg = ma_decoder_config_init(ma_format_f32, 1, 44100);
    ma_uint64 n = 0;
    void *pcm = NULL;
    if (ma_decode_file(path, &cfg, &n, &pcm) != MA_SUCCESS || n == 0) {
        if (pcm) ma_free(pcm, NULL);
        return NULL;
    }
    *frames = n;
    return (float *)pcm;
}

void mk_decode_free(float *samples) { ma_free(samples, NULL); }
