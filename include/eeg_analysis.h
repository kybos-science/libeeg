#ifndef LIBEEG_ANALYSIS_H
#define LIBEEG_ANALYSIS_H
#include "eeg.h"
#ifdef __cplusplus
extern "C" {
#endif

/* Independent of the raw driver ABI. One serialized analyzer per slot. */
#define EEG_ANALYSIS_VERSION 1
typedef struct eeg_analyzer eeg_analyzer;
enum { EEG_RMS, EEG_DELTA, EEG_THETA, EEG_ALPHA, EEG_BETA, EEG_GAMMA };
enum {
    EEG_CLEAN, EEG_RAIL, EEG_STEP, EEG_FLAT, EEG_EXCESS_POWER, EEG_CONTACT,
    EEG_MALFORMED, EEG_COUNTER_GAP, EEG_ARRIVAL_GAP, EEG_STALE, EEG_LATE,
    EEG_EPOCH_CHANGE, EEG_LAYOUT_CHANGE, EEG_MISSING_SLOT, EEG_REORDERED, EEG_MOTION_ARTIFACT
};
typedef struct {
    uint32_t rate, slot, window, baseline_windows;
    int32_t low, high;
    double max_step, min_rms, max_rms;
    uint64_t stale_ns;
    uint32_t counter_modulus; /* 0 disables, e.g. 256 for Athena */
} eeg_analysis_config;
typedef struct {
    uint64_t epoch, ordinal;
    size_t offset;
    uint32_t index;
} eeg_sample_ref;
typedef struct {
    uint32_t quality, spectral, baseline_count, normalized;
    eeg_sample_ref first, last;
    /* RMS in counts, then five integrated band powers in counts squared.
       All arrays use the same order. Check normalized before using z. */
    double values[6], mean[6], deviation[6], z[6];
    /* Last eight clean windows, including this window. Cleared on gaps. */
    uint32_t recent_count;
    double recent_mean[6], recent_deviation[6];
} eeg_features;
typedef void (*eeg_feature_callback)(void *, const eeg_features *);

uint32_t eeg_analysis_version(void);
const char *eeg_athena_slot_name(uint32_t slot);
eeg_analysis_config eeg_athena_config(uint32_t slot);
eeg_analyzer *eeg_analyzer_open(const eeg_analysis_config *config);
void eeg_analyzer_close(eeg_analyzer *);
void eeg_analyzer_reset(eeg_analyzer *, int clear_baseline);
/* Input paths are alternatives. Push a single already sequenced count, or
   feed complete driver messages. Supply 0 for contact_ok to veto bad input.
   Push returns 1 for a feature or a quality failure, 0 while accumulating,
   -1 on invalid arguments. A clean calibration window is included in mean
   and deviation but is never normalized against itself. */
int eeg_analyzer_push(eeg_analyzer *, int32_t count, int contact_ok, eeg_features *out);
/* Decoder must be deterministic and synchronous. Each callback borrows the
   feature only until return. No reentry. Returns 0 on success or -1 on
   invalid arguments. A quality failure is delivered as an event. */
int eeg_analyzer_feed(eeg_analyzer *, const eeg_driver *, const eeg_message *,
                      uint64_t now_ns, int contact_ok, eeg_feature_callback, void *ctx);
/* Call even during silence. 1 = invalidated by timeout, 0 = unchanged. */
int eeg_analyzer_tick(eeg_analyzer *, uint64_t now_ns);
uint64_t eeg_analyzer_samples(const eeg_analyzer *);
#ifdef __cplusplus
}
#endif
#endif
