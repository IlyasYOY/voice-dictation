#include "CTiny.h"
#include "tinyasr.h"
#include "tinylid.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>

struct VoiceTiny {
    tinyasr_models *asr;
    TinylidModel *lid;
};

void voice_close(VoiceTiny *m) {
    if (m) {
        tinylid_free(m->lid);
        tinyasr_free(m->asr);
        free(m);
    }
}

static unsigned char *read_model(const char *path, size_t length) {
    FILE *file = fopen(path, "rb");
    if (!file) return NULL;
    unsigned char *data = malloc(length);
    if (data && (fread(data, 1, length, file) != length || fgetc(file) != EOF)) {
        free(data);
        data = NULL;
    }
    fclose(file);
    return data;
}

VoiceTiny *voice_open(const char *dir) {
    if (!dir || strlen(dir) + 32 >= PATH_MAX || tinyasr_version() != 10) return NULL;
    char asr[PATH_MAX], vad[PATH_MAX], lid[PATH_MAX];
    snprintf(asr, sizeof asr, "%s/en-ru-uk.tzf", dir);
    snprintf(vad, sizeof vad, "%s/silero_vad.onnx", dir);
    snprintf(lid, sizeof lid, "%s/tinylid.bin", dir);
    VoiceTiny *m = calloc(1, sizeof *m);
    if (!m) return NULL;
    m->asr = tinyasr_load_file(asr, vad, NULL, 0);
    const size_t lid_size = 4443098, vad_size = 2204103;
    unsigned char *l = read_model(lid, lid_size);
    unsigned char *v = read_model(vad, vad_size);
    if (l) m->lid = tinylid_load(l, lid_size);
    int valid = m->asr && m->lid && v && tinylid_set_vad(m->lid, v, vad_size) == 0;
    free(l);
    free(v);
    if (!valid) {
        voice_close(m);
        return NULL;
    }
    tinyasr_set_threads(m->asr, 2);
    return m;
}

char *voice_decode(VoiceTiny *m, const float *pcm, size_t n, const char *terms) {
    if (!m || !pcm || !n || n > 30 * 16000) return NULL;
    char lang[32];
    int detected = tinylid_detect(m->lid, pcm, n, "ru,en,uk", lang, sizeof lang, NULL);
    if (detected <= 0) return detected == 0 ? strdup("[]") : NULL;
    tinyasr_file *f = tinyasr_file_new(m->asr, lang, 0, NULL, 0);
    if (!f) return NULL;
    if (terms && *terms) tinyasr_file_set_context(f, NULL, terms, NULL, 0);
    tinyasr_file_push(f, pcm, n);
    tinyasr_file_finish(f);
    size_t used = 1;
    char *out = strdup("[]");
    const char *part;
    while (out && (part = tinyasr_file_next(f))) {
        size_t length = strlen(part);
        char *next = realloc(out, used + length + 3);
        if (!next) { free(out); out = NULL; break; }
        out = next;
        if (used > 1) out[used++] = ',';
        memcpy(out + used, part, length);
        used += length;
        out[used] = ']';
        out[used + 1] = 0;
    }
    tinyasr_file_free(f);
    return out;
}

#ifdef __APPLE__
#include <zlib.h>
int voice_unpack(const char *path, unsigned char *bytes, unsigned length) {
    gzFile stream = gzopen(path, "rb");
    if (!stream) return 0;
    int ok = gzread(stream, bytes, length) == (int)length && gzgetc(stream) == -1 && gzeof(stream);
    return gzclose(stream) == Z_OK && ok;
}
#endif
