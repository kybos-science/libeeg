#include <jni.h>
#include "eeg.h"

JNIEXPORT jint JNICALL Java_science_kybos_libeeg_AthenaNative_encode(
    JNIEnv *env, jclass type, jint index, jbyteArray out, jintArray delay) {
    (void)type;
    uint8_t bytes[7];
    uint32_t ms;
    if (index < 0 || !out || !delay || (*env)->GetArrayLength(env, out) < 7 ||
        (*env)->GetArrayLength(env, delay) < 1) return -1;
    int n = eeg_athena_command((uint32_t)index, bytes, sizeof bytes, &ms);
    if (n > 0) {
        jint value = (jint)ms;
        (*env)->SetByteArrayRegion(env, out, 0, n, (const jbyte *)bytes);
        (*env)->SetIntArrayRegion(env, delay, 0, 1, &value);
    }
    return n;
}

typedef struct {
    JNIEnv *env;
    jobject sink;
    jmethodID block;
    int frames;
} Receiver;

static void receive(void *context, const eeg_event *event) {
    Receiver *r = context;
    if (event->kind != EEG_SAMPLES) return;
    r->frames += (int)event->frames;
    JNIEnv *env = r->env;
    if (!r->sink || (*env)->ExceptionCheck(env)) return;
    jsize n = (jsize)(event->frames * event->channels);
    jintArray counts = (*env)->NewIntArray(env, n);
    if (!counts) return;
    (*env)->SetIntArrayRegion(env, counts, 0, n, (const jint *)event->counts);
    if (!(*env)->ExceptionCheck(env))
        (*env)->CallVoidMethod(env, r->sink, r->block, (jint)event->sequence,
                              (jint)event->offset, (jint)event->channels, counts);
    (*env)->DeleteLocalRef(env, counts);
}

JNIEXPORT jint JNICALL Java_science_kybos_libeeg_AthenaNative_decode(
    JNIEnv *env, jclass type, jbyteArray data, jobject sink) {
    (void)type;
    if (!data) return -1;
    jsize length = (*env)->GetArrayLength(env, data);
    uint8_t bytes[512]; // Maximum GATT attribute value.
    if (length <= 0 || (size_t)length > sizeof bytes) return -1;
    (*env)->GetByteArrayRegion(env, data, 0, length, (jbyte *)bytes);
    if ((*env)->ExceptionCheck(env)) return -1;
    Receiver r = {env, sink, NULL, 0};
    if (sink) {
        jclass cls = (*env)->GetObjectClass(env, sink);
        if (!cls) return -1;
        r.block = (*env)->GetMethodID(env, cls, "block", "(III[I)V");
        if (!r.block) return -1;
    }
    eeg_message message = {.bytes = bytes, .len = (size_t)length};
    return eeg_athena()->decode(&message, receive, &r) == EEG_OK ? r.frames : -1;
}
