#include "eeg.h"
#include <assert.h>
#include <string.h>

static void collect(void *ctx, const eeg_event *e) {
    unsigned *seen = ctx;
    assert(e->message->epoch == 9 && e->message->arrival_ns == 1234);
    assert(e->offset + e->length <= e->message->len);
    if ((*seen)++ == 0) {
        assert(e->kind == EEG_REJECTED && !e->counts && e->length == 5);
    } else {
        assert(e->kind == EEG_SAMPLES && e->sequence == 255);
        assert(e->channels == 8 && e->frames == 2 && e->tag == 0x12);
        for (int i = 0; i < 16; ++i) assert(e->counts[i] == 16383);
    }
}

int main(void) {
    const eeg_driver *d = eeg_athena();
    assert(d->abi_version == 1 && d->nominal_hz == 256);
    uint8_t cmd[7];
    uint32_t delay;
    assert(d->command(3, cmd, sizeof cmd, &delay) == 7);
    assert(!memcmp(cmd, "\006p1041\n", 7) && delay == 200);
    uint8_t bytes[56] = { [0]=14, [9]=0xff, [14]=42, [15]=255, [23]=0x12 };
    memset(bytes + 28, 255, 28);
    eeg_message m = {9, 0, 1234, 19, bytes, sizeof bytes};
    unsigned seen = 0;
    assert(d->decode(NULL, collect, &seen) == EEG_NULL);
    assert(d->decode(&m, NULL, &seen) == EEG_NULL);
    assert(d->decode(&m, collect, &seen) == EEG_LENGTH);
    assert(seen == 2);
    m.bytes += 14;
    m.len -= 14;
    assert(d->decode(&m, collect, &seen) == EEG_OK);
    assert(seen == 3);
}
