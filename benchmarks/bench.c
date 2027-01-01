/* Compile separately from the library, without LTO. All signals are synthetic. */
#include "eeg.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum { rate = 256, counts_per_second = 8 * rate, bytes_per_second = counts_per_second / 4 * 7 };

static double elapsed(clock_t start) {
    const clock_t end = clock();
    if (start == (clock_t)-1 || end == (clock_t)-1 || end < start) {
        fputs("clock() unavailable or wrapped\n", stderr);
        exit(EXIT_FAILURE);
    }
    return ((double)end - (double)start) / CLOCKS_PER_SEC;
}

/* Independent bit-by-bit oracle. Keep verification outside timed loops. */
static unsigned reference(const uint8_t *input, size_t i) {
    unsigned value = 0;
    for (unsigned j = 0; j < 14; ++j) {
        const size_t bit = i * 14 + j;
        value |= ((input[bit / 8] >> (bit % 8)) & 1u) << j;
    }
    return value;
}

static int measure_unpack(const uint8_t *input, size_t bytes) {
    uint16_t output[counts_per_second];
    const size_t counts = bytes / 7 * 4;
    size_t seconds = 0;
    double duration;
    const clock_t start = clock();
    do {
        for (size_t i = 0; i < 256; ++i) {
            for (size_t off = 0; off < bytes_per_second; off += bytes) {
                if (eeg_unpack_u14le(input + off, bytes, output + off / 7 * 4, counts))
                    return -1;
            }
        }
        seconds += 256;
        duration = elapsed(start);
    } while (duration < 0.1);

    for (size_t i = 0; i < counts_per_second; ++i)
        if (output[i] != reference(input, i)) return -1;
    printf("%4zu bytes/call  %3zu calls/s  %.3f ns/count  %.3f us/s\n",
           bytes, bytes_per_second / bytes, duration * 1e9 / seconds / counts_per_second,
           duration * 1e6 / seconds);
    return 0;
}

typedef struct {
    const char *name;
    uint8_t tag;
    int with_motion, invalid_tail;
} profile;

typedef struct {
    const profile *p;
    const eeg_message *msg;
    size_t offset;
    int failed;
} check;

static void verify(void *ctx, const eeg_event *event) {
    check *c = ctx;
    const uint8_t *wire = c->msg->bytes;
    if (event->message != c->msg || event->offset != c->offset ||
        c->offset >= c->msg->len) {
        c->failed = 1;
        return;
    }
    const unsigned tag = wire[c->offset];
    if (tag == 0xff) {
        if (event->kind != EEG_REJECTED || event->length != 5) c->failed = 1;
        c->offset += 5;
    } else if (tag == 0x47) {
        if (event->kind != EEG_AUX || event->tag != tag || event->length != 41)
            c->failed = 1;
        c->offset += 41;
    } else {
        const unsigned channels = tag == 0x11 ? 4 : 8;
        if (event->kind != EEG_SAMPLES || !event->counts || event->length != 33 ||
            event->tag != c->p->tag || event->sequence != wire[1] ||
            event->channels != channels || event->frames != 16 / channels) {
            c->failed = 1;
            return;
        }
        for (unsigned i = 0; i < 16; ++i)
            if (event->counts[i] != (int32_t)reference(wire + c->offset + 5, i))
                c->failed = 1;
        c->offset += 33;
    }
}

/* Timed consumer reads every count and keeps only a checksum. */
static void consume(void *ctx, const eeg_event *event) {
    uint64_t *sum = ctx;
    *sum += event->kind;
    for (size_t i = 0; i < event->channels * event->frames; ++i)
        *sum += (uint32_t)event->counts[i];
}

static int measure_driver(const uint8_t *input, const profile *p) {
    enum { batch = 64 };
    uint8_t packets[batch][121] = {0};
    eeg_message messages[batch];
    const eeg_driver *driver = eeg_athena();
    const unsigned frames = p->tag == 0x11 ? 8 : 4;
    for (size_t i = 0; i < batch; ++i) {
        uint8_t *b = packets[i];
        b[1] = (uint8_t)(240 + i); /* include counter wrap */
        b[9] = p->tag;
        memcpy(b + 14, input + i * 56, 28);
        size_t off = 42;
        if (p->with_motion) {
            b[off] = 0x47;
            memcpy(b + off + 5, input + i * 56, 36);
            off += 41;
        }
        b[off] = p->tag;
        memcpy(b + off + 5, input + i * 56 + 28, 28);
        off += 33;
        if (p->invalid_tail) {
            b[off] = 0xff;
            off += 5;
        }
        b[0] = (uint8_t)off;
        messages[i] = (eeg_message){1, i, 0, 19, b, off};
        check c = {p, &messages[i], 9, 0};
        const int status = driver->decode(&messages[i], verify, &c);
        if ((status != EEG_OK) != p->invalid_tail || c.failed || c.offset != off)
            return -1;
    }

    uint64_t sum = 0, n = 0;
    double duration;
    const clock_t start = clock();
    do {
        for (int pass = 0; pass < 256; ++pass)
            for (size_t i = 0; i < batch; ++i)
                driver->decode(&messages[i], consume, &sum);
        n += 256 * batch;
        duration = elapsed(start);
    } while (duration < 0.1);
    const double ns = duration * 1e9 / n;
    printf("%-22s %3u messages/s  %.2f ns/message  %.3f us/s\n",
           p->name, rate / frames, ns, ns * rate / frames / 1000);
    return sum == 0 ? -1 : 0;
}

int main(void) {
    uint8_t input[bytes_per_second];
    uint32_t state = 1;
    for (size_t i = 0; i < sizeof input; ++i) {
        state = state * 1664525u + 1013904223u;
        input[i] = (uint8_t)(state >> 24);
    }
#ifdef _MSC_VER
    puts("clock() wall time per second of synthetic input at 256 Hz");
#else
    puts("clock() CPU time per second of synthetic input at 256 Hz");
#endif
    puts("Unpack only, eight channels");
    for (size_t bytes = 28; bytes <= bytes_per_second; bytes *= 2) {
        if (measure_unpack(input, bytes)) {
            fprintf(stderr, "Unpack failed at %zu bytes per call\n", bytes);
            return EXIT_FAILURE;
        }
    }
    const profile profiles[] = {
        {"4ch", 0x11, 0, 0},
        {"8ch", 0x12, 0, 0},
        {"8ch + motion", 0x12, 1, 0},
        {"8ch + motion + error", 0x12, 1, 1},
    };
    puts("Driver with checksum callback, two EEG blocks per message");
    for (size_t i = 0; i < sizeof profiles / sizeof profiles[0]; ++i) {
        if (measure_driver(input, &profiles[i])) {
            fprintf(stderr, "Driver failed for %s\n", profiles[i].name);
            return EXIT_FAILURE;
        }
    }
    return EXIT_SUCCESS;
}
