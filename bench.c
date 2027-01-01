/* Synthetic throughput benchmark. Compile separately from the library, without LTO. */
#include "eeg.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum {
    counts_per_second = 8 * 256,
    bytes_per_second = counts_per_second / 4 * 7
};

static int measure(const uint8_t *input, size_t bytes) {
    uint16_t output[counts_per_second];
    const size_t counts = bytes / 7 * 4;
    size_t seconds = 0;
    double elapsed;
    const clock_t start = clock();
    if (start == (clock_t)-1) return -1;
    do {
        for (size_t i = 0; i < 256; ++i) {
            for (size_t off = 0; off < bytes_per_second; off += bytes) {
                if (eeg_unpack_u14le(input + off, bytes, output + off / 7 * 4, counts))
                    return -1;
            }
        }
        seconds += 256;
        const clock_t end = clock();
        if (end == (clock_t)-1 || end < start) return -1;
        elapsed = (double)(end - start) / CLOCKS_PER_SEC;
    } while (elapsed < 0.1);

    /* Check every output against an independent bit-by-bit interpretation. */
    for (size_t i = 0; i < counts_per_second; ++i) {
        unsigned expected = 0;
        for (unsigned j = 0; j < 14; ++j) {
            const size_t bit = i * 14 + j;
            expected |= ((input[bit / 8] >> (bit % 8)) & 1u) << j;
        }
        if (output[i] != expected) return -1;
    }
    printf("%4zu bytes/call  %3zu calls/s  %.3f ns/count  %.3f CPU us/s\n",
           bytes, bytes_per_second / bytes, elapsed * 1e9 / seconds / counts_per_second,
           elapsed * 1e6 / seconds);
    return 0;
}

static int driver_benchmark(void);
int main(void) {
    uint8_t input[bytes_per_second];
    uint32_t state = 1;
    for (size_t i = 0; i < sizeof input; ++i) {
        state = state * 1664525u + 1013904223u;
        input[i] = (uint8_t)(state >> 24);
    }
    puts("Synthetic 8-channel stream at 256 Hz, one second per buffer");
    for (size_t bytes = 28; bytes <= bytes_per_second; bytes *= 2) {
        if (measure(input, bytes)) {
            fprintf(stderr, "Benchmark failed at %zu bytes per call\n", bytes);
            return EXIT_FAILURE;
        }
    }
    return driver_benchmark();
}

static void consume(void *ctx, const eeg_event *event) {
    *(uint64_t *)ctx += event->frames;
}

static int driver_benchmark(void) {
    uint8_t bytes[75] = { [0]=75, [9]=0x12, [42]=0x12 };
    eeg_message m = {1, 0, 0, 19, bytes, sizeof bytes};
    const eeg_driver *driver = eeg_athena();
    uint64_t frames = 0;
    const unsigned n = 4000000;
    clock_t start = clock();
    for (unsigned i=0; i<n; i++) {
        bytes[1] = (uint8_t)i;
        m.ordinal = i;
        if (driver->decode(&m, consume, &frames)) return EXIT_FAILURE;
    }
    double ns = (double)(clock()-start) * 1e9 / CLOCKS_PER_SEC / n;
    printf("Driver, two EEG blocks per message: %.2f ns/message, %.3f CPU us/s at 256 Hz\n", ns, ns * 64 / 1000);
    return frames == 4ULL*n ? EXIT_SUCCESS : EXIT_FAILURE;
}
