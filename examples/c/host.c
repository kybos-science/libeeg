/* Replace the synthetic packet with one notification from your transport. */
#include "eeg.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static void receive(void *context, const eeg_event *event) {
    size_t *frames = context;
    if (event->kind == EEG_REJECTED) {
        fprintf(stderr, "Rejected data at byte %zu (reason %" PRIu32 ")\n",
                event->offset, event->reason);
        return;
    }
    if (event->kind != EEG_SAMPLES) return;

    /* Consume the borrowed values before this callback returns. */
    for (size_t i = 0; i < event->frames; ++i) {
        const int32_t *frame = event->counts + i * event->channels;
        printf("Frame %zu", (*frames)++);
        for (size_t channel = 0; channel < event->channels; ++channel)
            printf(" %" PRId32, frame[channel]);
        putchar('\n');
    }
}

int main(void) {
    const eeg_driver *driver = eeg_athena();
    if (!driver || driver->abi_version != EEG_ABI_VERSION) return EXIT_FAILURE;
    const uint8_t bytes[42] = {
        [0] = 42, [1] = 94, [9] = 0x12, [14] = 7, [28] = 8
    };
    const eeg_message message = {
        .epoch = 1, .ordinal = 0, .arrival_ns = 1234, .source = 19,
        .bytes = bytes, .len = sizeof bytes
    };
    size_t frames = 0;
    int result = driver->decode(&message, receive, &frames);
    return result == EEG_OK && frames == 2 ? EXIT_SUCCESS : EXIT_FAILURE;
}
