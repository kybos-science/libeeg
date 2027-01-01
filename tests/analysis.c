#include "eeg_analysis.h"
#include <stdio.h>
#include <stdlib.h>

/* Keep checks and the calls they exercise enabled under NDEBUG. */
#define CHECK(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #expr); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

static eeg_analysis_config config(void) {
    eeg_analysis_config c = eeg_athena_config(0);
    c.rate = c.window = 256;
    c.baseline_windows = 2;
    c.max_step = 128;
    c.min_rms = 1;
    c.max_rms = 250;
    return c;
}

/* Quarter cycle of round(100 * sin(2*pi*i/128)). A stride of five
   gives exactly 10 Hz at 256 Hz. Integer scaling preserves the expected
   1:2:3 RMS and 1:4:9 power ratios without any platform math dependency. */
static int sine(unsigned i) {
    static const int quarter[] = {
        0, 5, 10, 15, 20, 24, 29, 34, 38, 43, 47, 51, 56, 60, 63, 67, 71,
        74, 77, 80, 83, 86, 88, 90, 92, 94, 96, 97, 98, 99, 100, 100, 100
    };
    unsigned phase = (5 * i) % 128;
    unsigned half = phase % 64;
    int x = quarter[half <= 32 ? half : 64 - half];
    return phase < 64 ? x : -x;
}

static eeg_features window(eeg_analyzer *a, int scale, uint32_t quality) {
    eeg_features f = {0};
    for (unsigned i = 0; i < 256; ++i) {
        int result = eeg_analyzer_push(a, 8192 + scale * sine(i), 1, &f);
        CHECK(result == (i == 255));
    }
    CHECK(f.quality == quality);
    return f;
}

static void quality_checks(void) {
    eeg_analysis_config c = config();
    eeg_analyzer *a = eeg_analyzer_open(&c);
    CHECK(a);
    eeg_features f;
    CHECK(eeg_analyzer_push(a, 8192, 1, &f) == 0);
    CHECK(eeg_analyzer_push(a, c.low, 1, &f) == 1 && f.quality == EEG_RAIL);
    CHECK(eeg_analyzer_push(a, 8192, 1, &f) == 0);
    CHECK(eeg_analyzer_push(a, c.high, 1, &f) == 1 && f.quality == EEG_RAIL);
    CHECK(eeg_analyzer_push(a, 8192, 1, &f) == 0);
    CHECK(eeg_analyzer_push(a, 8192 + 129, 1, &f) == 1 && f.quality == EEG_STEP);
    CHECK(eeg_analyzer_push(a, 8192, 1, &f) == 0);
    CHECK(eeg_analyzer_push(a, 8192, 0, &f) == 1 && f.quality == EEG_CONTACT);
    window(a, 0, EEG_FLAT);
    window(a, 4, EEG_EXCESS_POWER);
    f = window(a, 1, EEG_CLEAN);
    CHECK(f.baseline_count == 1 && !f.normalized);
    eeg_analyzer_close(a);
}

static void calibration(void) {
    eeg_analysis_config c = config();
    eeg_analyzer *a = eeg_analyzer_open(&c);
    CHECK(a);
    eeg_features first = window(a, 1, EEG_CLEAN);
    CHECK(first.spectral && first.baseline_count == 1 && !first.normalized);
    CHECK(first.values[EEG_ALPHA] > 4997 && first.values[EEG_ALPHA] < 4998);
    CHECK(first.values[EEG_RMS] > 70 && first.values[EEG_RMS] < 71);
    for (int band = EEG_DELTA; band <= EEG_GAMMA; ++band) {
        if (band != EEG_ALPHA) CHECK(first.values[band] >= 0 && first.values[band] < 1);
    }
    eeg_features second = window(a, 2, EEG_CLEAN);
    CHECK(second.baseline_count == 2 && !second.normalized);
    CHECK(second.mean[EEG_ALPHA] > 12490 && second.mean[EEG_ALPHA] < 12500);
    CHECK(second.deviation[EEG_ALPHA] > 7490 && second.deviation[EEG_ALPHA] < 7500);
    CHECK(second.recent_count == 2 && second.recent_mean[0] == second.mean[0]);
    eeg_analyzer_reset(a, 0);
    eeg_features third = window(a, 3, EEG_CLEAN);
    CHECK(third.recent_count == 1 && third.recent_deviation[0] == 0);
    CHECK(third.normalized && third.baseline_count == 2);
    CHECK(third.mean[EEG_ALPHA] == second.mean[EEG_ALPHA]);
    CHECK(third.z[EEG_RMS] > 2.99999 && third.z[EEG_RMS] < 3.00001);
    CHECK(third.z[EEG_ALPHA] > 4.33333 && third.z[EEG_ALPHA] < 4.33334);
    eeg_analyzer_reset(a, 1);
    eeg_features fresh = window(a, 2, EEG_CLEAN);
    CHECK(!fresh.normalized && fresh.baseline_count == 1);
    eeg_analyzer_close(a);
}

/* Prove that validation precedes calibration, even for mixed notifications. */
typedef struct {
    eeg_features last;
    unsigned events;
} capture;

static void save(void *opaque, const eeg_features *f) {
    capture *c = opaque;
    c->last = *f;
    ++c->events;
}

static void messages(void) {
    eeg_analysis_config c = config();
    c.window = 2;
    eeg_analyzer *a = eeg_analyzer_open(&c);
    CHECK(a);
    const eeg_driver *driver = eeg_athena();
    capture out = {0};
    uint8_t bytes[92] = {[0]=42, [1]=255, [9]=0x12, [14]=20, [28]=60,
                         [42]=50, [43]=0, [51]=0x47};
    eeg_message m = {1, 0, 100, 19, bytes, sizeof bytes};
    /* Negative gyro Y in the last motion frame. */
    bytes[42+14+24+9] = 0x80;
    CHECK(eeg_analyzer_feed(a, driver, &m, 100, 1, save, &out) == 0);
    CHECK(out.events == 1 && out.last.quality == EEG_MOTION_ARTIFACT);
    CHECK(eeg_analyzer_samples(a) == 0);
    bytes[42+14+24+9] = 0;
    ++m.ordinal;
    CHECK(eeg_analyzer_feed(a, driver, &m, 100, 1, save, &out) == 0);
    CHECK(out.events == 2 && out.last.quality == EEG_CLEAN && !out.last.spectral);
    CHECK(out.last.first.offset == 9 && out.last.last.index == 1);
    CHECK(out.last.baseline_count == 1 && eeg_analyzer_samples(a) == 2);
    m.len = 42;
    ++m.ordinal;
    bytes[1] = 2;
    CHECK(eeg_analyzer_feed(a, driver, &m, 100, 1, save, &out) == 0);
    CHECK(out.last.quality == EEG_COUNTER_GAP && out.last.baseline_count == 1);
    ++m.ordinal;
    m.len = 43;
    CHECK(eeg_analyzer_feed(a, driver, &m, 100, 1, save, &out) == 0);
    CHECK(out.last.quality == EEG_MALFORMED && eeg_analyzer_samples(a) == 2);
    ++m.epoch;
    m.ordinal = 0;
    m.len = 42;
    CHECK(eeg_analyzer_feed(a, driver, &m, 100, 1, save, &out) == 0);
    CHECK(out.last.quality == EEG_CLEAN && out.last.baseline_count == 1);
    CHECK(!eeg_analyzer_tick(a, 100+c.stale_ns-1));
    CHECK(eeg_analyzer_tick(a, 100+c.stale_ns));
    CHECK(!eeg_analyzer_tick(a, 100+c.stale_ns));
    eeg_analyzer_close(a);
}

int main(void) {
    CHECK(eeg_analysis_version() == EEG_ANALYSIS_VERSION);
    eeg_analysis_config c = config();
    c.baseline_windows = 1;
    CHECK(!eeg_analyzer_open(&c));
    c.baseline_windows = 0;
    c.window = 1;
    CHECK(!eeg_analyzer_open(&c));
    c.window = 1025;
    CHECK(!eeg_analyzer_open(&c));
    quality_checks();
    calibration();
    messages();
    return EXIT_SUCCESS;
}
