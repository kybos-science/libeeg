/* Synthetic Athena packets through acquisition, quality, FFT and normalization. */
#include "eeg_analysis.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum { rate = 256, messages_per_second = rate / 2, cycle = 2 * messages_per_second };
typedef struct {
    uint64_t windows;
    int failed;
} result;

/* Alternate amplitudes every second. The first cycle calibrates both levels. */
static void generate(uint8_t packets[cycle][42]) {
    const double radians = 2 * acos(-1.0) * 10 / rate;
    for (unsigned i = 0; i < cycle; ++i) {
        uint8_t *p = packets[i];
        p[0] = 42;
        p[1] = (uint8_t)i;
        p[9] = 0x12;
        const double amplitude = i < messages_per_second ? 64 : 96;
        for (unsigned frame = 0; frame < 2; ++frame) {
            unsigned value = (unsigned)lround(8192 + amplitude * sin(radians * (2 * i + frame)));
            for (unsigned channel = 0; channel < 8; ++channel) {
                unsigned start = 14 * (frame * 8 + channel);
                for (unsigned bit = 0; bit < 14; ++bit) {
                    unsigned pos = start + bit;
                    p[14 + pos / 8] |= (uint8_t)(((value >> bit) & 1u) << (pos % 8));
                }
            }
        }
    }
}

static void verify(void *ctx, const eeg_features *f) {
    result *r = ctx;
    const uint64_t window = r->windows++;
    const unsigned high = (unsigned)(window % 2);
    const double amplitude = high ? 96 : 64;
    const double power = f->values[EEG_ALPHA];
    if (f->quality != EEG_CLEAN || !f->spectral ||
        f->first.ordinal != window * messages_per_second ||
        f->last.ordinal != (window + 1) * messages_per_second - 1 ||
        !isfinite(power) || fabs(power - amplitude * amplitude / 2) > 64 ||
        !!f->normalized != (window >= 2)) {
        r->failed = 1;
    }
    if (window >= 2 && (f->baseline_count != 2 || !isfinite(f->z[EEG_ALPHA]) ||
                       fabs(f->z[EEG_ALPHA] - (high ? 1 : -1)) > 1e-8)) {
        r->failed = 1;
    }
}

int main(void) {
    uint8_t packets[cycle][42] = {0};
    generate(packets);
    const eeg_driver *driver = eeg_athena();
    if (!driver || driver->abi_version != EEG_ABI_VERSION ||
        eeg_analysis_version() != EEG_ANALYSIS_VERSION) return EXIT_FAILURE;
    eeg_analysis_config config = eeg_athena_config(0);
    config.rate = config.window = rate;
    config.baseline_windows = 2;
    eeg_analyzer *analyzer = eeg_analyzer_open(&config);
    if (!analyzer) return EXIT_FAILURE;

    result r = {0};
    uint64_t n = 0;
    double elapsed;
    const clock_t start = clock();
    do {
        for (unsigned pass = 0; pass < 32; ++pass) {
            for (unsigned i = 0; i < cycle; ++i, ++n) {
                const uint64_t ns = (n + 1) * (1000000000u / messages_per_second);
                eeg_message msg = {1, n, ns, 19, packets[i], sizeof packets[i]};
                if (eeg_analyzer_feed(analyzer, driver, &msg, ns, 1, verify, &r) || r.failed) {
                    fputs("Unexpected feature, quality or decode result\n", stderr);
                    eeg_analyzer_close(analyzer);
                    return EXIT_FAILURE;
                }
            }
        }
        const clock_t end = clock();
        if (start == (clock_t)-1 || end == (clock_t)-1 || end < start) {
            eeg_analyzer_close(analyzer);
            return EXIT_FAILURE;
        }
        elapsed = ((double)end - (double)start) / CLOCKS_PER_SEC;
    } while (elapsed < 0.1);

    const uint64_t frames = eeg_analyzer_samples(analyzer);
    eeg_analyzer_close(analyzer);
    if (frames != 2 * n || r.windows != n / messages_per_second) {
        fputs("Unexpected frame or window count\n", stderr);
        return EXIT_FAILURE;
    }
#ifdef _MSC_VER
    const char *clock_name = "wall";
#else
    const char *clock_name = "CPU";
#endif
    printf("Synthetic Athena 10 Hz at 256 Hz, one analyzed slot, 256-frame windows\n"
           "Decode + quality + FFT + calibration: %.2f ns/message, %.3f %s us/stream second\n",
           elapsed * 1e9 / n, elapsed * 1e6 / r.windows, clock_name);
    return EXIT_SUCCESS;
}
