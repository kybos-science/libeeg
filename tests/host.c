#include "eeg.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Keep all checks and all calls active in release builds. */
#define CHECK(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #expr); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

enum { BOTH = EEG_HAS_SEQUENCE | EEG_HAS_TAG };

typedef struct {
    const eeg_message *message;
    const eeg_event *expected;
    size_t remaining;
} replay;

static void collect(void *ctx, const eeg_event *event) {
    replay *r = ctx;
    CHECK(r && r->remaining > 0);
    const eeg_event *want = r->expected++;
    --r->remaining;
    CHECK(event->message == r->message);
    CHECK(event->kind == want->kind);
    CHECK(event->packet_offset == want->packet_offset);
    CHECK(event->offset == want->offset);
    CHECK(event->length == want->length);
    CHECK(event->flags == want->flags);
    CHECK(event->reason == want->reason);
    if (want->flags & EEG_HAS_SEQUENCE) CHECK(event->sequence == want->sequence);
    if (want->flags & EEG_HAS_TAG) CHECK(event->tag == want->tag);
    CHECK(event->channels == want->channels && event->frames == want->frames);
    if (want->kind == EEG_SAMPLES) {
        CHECK(event->counts != NULL);
        for (size_t i = 0; i < want->channels * want->frames; ++i)
            CHECK(event->counts[i] == want->counts[i]);
    } else {
        CHECK(event->counts == NULL);
    }
}

static void check_decode(const uint8_t *bytes, size_t length, int status,
                         const eeg_event *expected, size_t count) {
    const eeg_message message = {9, 0, 1234, 19, bytes, length};
    replay r = {&message, expected, count};
    int result = eeg_athena()->decode(&message, collect, &r);
    CHECK(result == status);
    CHECK(r.remaining == 0);
}

static void mixed_packets(void) {
    /* EEG and motion in packet one, unknown tag in packet two, EEG after wrap. */
    uint8_t bytes[139] = {
        [0] = 83, [1] = 254, [9] = 0x11, [42] = 0x47,
        [83] = 14, [84] = 255, [92] = 0xff,
        [97] = 42, [98] = 0, [106] = 0x12
    };
    const uint8_t packed[28] = {
        0, 64, 0, 240, 255, 1, 128, 255, 127, 85, 165, 170, 2, 16,
        7, 64, 4, 16, 2, 4, 1, 129, 64, 64, 16, 32, 4, 16
    };
    const int32_t raw[16] = {
        0, 1, 8191, 8192, 16383, 0x1555, 0x2aaa, 1024,
        7, 17, 33, 65, 129, 257, 513, 1025
    };
    memcpy(bytes + 14, packed, sizeof packed);
    memcpy(bytes + 111, packed, sizeof packed);
    const eeg_event expected[] = {
        {.kind = EEG_SAMPLES, .offset = 9, .length = 33, .sequence = 254,
         .flags = BOTH, .tag = 0x11, .channels = 4, .frames = 4, .counts = raw},
        {.kind = EEG_AUX, .offset = 42, .length = 41, .sequence = 254,
         .flags = BOTH, .tag = 0x47},
        {.kind = EEG_REJECTED, .packet_offset = 83, .offset = 92, .length = 5,
         .sequence = 255, .flags = BOTH, .tag = 0xff, .reason = EEG_UNKNOWN_TAG},
        {.kind = EEG_SAMPLES, .packet_offset = 97, .offset = 106, .length = 33,
         .sequence = 0, .flags = BOTH, .tag = 0x12, .channels = 8, .frames = 2,
         .counts = raw}
    };
    check_decode(bytes, 83, EEG_OK, expected, 2);
    check_decode(bytes, sizeof bytes, EEG_LENGTH, expected, 4);

    /* A partial second header belongs to the first packet. */
    bytes[0] = 43;
    const eeg_event short_header[] = {
        expected[0],
        {.kind = EEG_REJECTED, .offset = 42, .length = 1, .sequence = 254,
         .flags = BOTH, .tag = 0x47, .reason = EEG_TRUNCATED_HEADER}
    };
    check_decode(bytes, 43, EEG_LENGTH, short_header, 2);
}

static void bad_lengths(void) {
    uint8_t bytes[14] = {[0] = 42, [1] = 94, [9] = 0x12};
    eeg_event expected = {.kind = EEG_REJECTED, .reason = EEG_TRUNCATED_PACKET,
                          .sequence = 94, .tag = 0x12};
    for (size_t len = 1; len <= sizeof bytes; ++len) {
        expected.length = len;
        expected.flags = len >= 10 ? BOTH : (len >= 2 ? EEG_HAS_SEQUENCE : 0);
        check_decode(bytes, len, EEG_LENGTH, &expected, 1);
    }
    bytes[0] = 14;
    expected.reason = EEG_TRUNCATED_PAYLOAD;
    expected.offset = 9;
    expected.length = 5;
    check_decode(bytes, sizeof bytes, EEG_LENGTH, &expected, 1);

    bytes[0] = 0;
    expected.reason = EEG_INVALID_PACKET_LENGTH;
    expected.flags = 0;
    expected.offset = 0;
    expected.length = sizeof bytes;
    check_decode(bytes, sizeof bytes, EEG_LENGTH, &expected, 1);
}

int main(void) {
    const eeg_driver *d = eeg_athena();
    CHECK(d && d->abi_version == EEG_ABI_VERSION && d->nominal_hz == 256);
    uint8_t cmd[7];
    uint32_t delay;
    int n = d->command(3, cmd, sizeof cmd, &delay);
    CHECK(n == 7 && !memcmp(cmd, "\006p1041\n", 7) && delay == 200);
    const eeg_message empty = {0};
    CHECK(d->decode(NULL, collect, NULL) == EEG_NULL);
    CHECK(d->decode(&empty, NULL, NULL) == EEG_NULL);
    check_decode(NULL, 0, EEG_LENGTH, NULL, 0);
    mixed_packets();
    bad_lengths();
    return EXIT_SUCCESS;
}
