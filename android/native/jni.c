#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "CTiny.h"

#define METHOD(name) Java_io_github_ilyasyoy_voicedictation_offline_TinyNative_##name

JNIEXPORT jlong JNICALL METHOD(open)(JNIEnv *env, jobject self, jstring folder) {
    const char *path = (*env)->GetStringUTFChars(env, folder, NULL);
    if (!path) return 0;
    VoiceTiny *model = voice_open(path);
    (*env)->ReleaseStringUTFChars(env, folder, path);
    return (jlong)model;
}

JNIEXPORT jbyteArray JNICALL METHOD(decode)(JNIEnv *env, jobject self, jlong handle, jfloatArray audio, jbyteArray context) {
    jsize count = (*env)->GetArrayLength(env, audio);
    jsize size = (*env)->GetArrayLength(env, context);
    char *terms = calloc((size_t)size + 1, 1);
    if (!terms) return NULL;
    (*env)->GetByteArrayRegion(env, context, 0, size, (jbyte *)terms);
    jfloat *samples = (*env)->GetFloatArrayElements(env, audio, NULL);
    if (!samples) { free(terms); return NULL; }
    char *json = voice_decode((VoiceTiny *)handle, samples, count, terms);
    (*env)->ReleaseFloatArrayElements(env, audio, samples, JNI_ABORT);
    free(terms);
    if (!json) return NULL;
    jsize length = (jsize)strlen(json);
    jbyteArray out = (*env)->NewByteArray(env, length);
    if (out) (*env)->SetByteArrayRegion(env, out, 0, length, (const jbyte *)json);
    free(json);
    return out;
}

JNIEXPORT void JNICALL METHOD(close)(JNIEnv *env, jobject self, jlong handle) {
    voice_close((VoiceTiny *)handle);
}
