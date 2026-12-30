#pragma once
#include <stddef.h>

typedef struct VoiceTiny VoiceTiny;
VoiceTiny *voice_open(const char *directory);
void voice_close(VoiceTiny *model);
// Each bounded mono block gets one detected language and a fresh context.
// Returns owned UTF-8 JSON (arrays of timed words) or NULL on failure.
char *voice_decode(VoiceTiny *model, const float *audio, size_t count, const char *terms);
// Read exactly the pinned length and require end of stream and a valid CRC.
int voice_unpack(const char *path, unsigned char *bytes, unsigned length);
