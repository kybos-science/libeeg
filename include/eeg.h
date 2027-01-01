#ifndef LIBEEG_H
#define LIBEEG_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

enum { EEG_OK = 0, EEG_LENGTH = 1, EEG_CAPACITY = 2, EEG_NULL = 3 };
#define EEG_ABI_VERSION 2
enum { EEG_HAS_SEQUENCE = 1, EEG_HAS_TAG = 2, EEG_MOTION = 4 };
enum {
    EEG_NO_ERROR = 0, EEG_INVALID_PACKET_LENGTH, EEG_TRUNCATED_PACKET,
    EEG_TRUNCATED_HEADER, EEG_TRUNCATED_PAYLOAD, EEG_UNKNOWN_TAG
};
/* Host supplies a monotonic receive time, connection epoch, unique arrival
   ordinal and source ID (e.g. characteristic). */
typedef struct {
    uint64_t epoch, ordinal, arrival_ns;
    uint32_t source;
    const uint8_t *bytes;
    size_t len;
} eeg_message;
enum { EEG_SAMPLES = 1, EEG_AUX = 2, EEG_REJECTED = 3 };
/* Pointers expire when the synchronous callback returns.
   Counts are interleaved by frame. AUX and REJECTED have no counts.
   offset and length refer to bytes in message. sequence/tag are device
   values when EEG_HAS_SEQUENCE and EEG_HAS_TAG are set in flags.
   packet_offset is relative to message start. On rejection reason is
   nonzero and the indicated span invalidates continuity. */
typedef struct {
    const eeg_message *message;
    const int32_t *counts;
    size_t offset, length;
    uint32_t kind, sequence, tag, channels, frames;
    size_t packet_offset;
    uint32_t reason, flags;
} eeg_event;
typedef void (*eeg_emit)(void *, const eeg_event *);
typedef int (*eeg_decode)(const eeg_message *, eeg_emit, void *);
typedef int (*eeg_command)(uint32_t, uint8_t *, size_t, uint32_t *);
typedef struct {
    uint32_t abi_version, nominal_hz;
    eeg_decode decode;
    eeg_command command;
} eeg_driver;

/* Static immutable descriptor. Decode returns 0 if all bytes parsed,
   1 for empty input or any rejected span, 3 on missing arguments. */
const eeg_driver *eeg_athena(void);
/* Start at index 0. Positive result is bytes to write, then wait delay_ms.
   0 ends setup, -1 indicates error. Use 255 for stop. Supply >=7 bytes. */
int eeg_athena_command(uint32_t index, uint8_t *dst, size_t capacity,
                       uint32_t *delay_ms);
/* Expand each 7 bytes into 4 consecutive unsigned 14-bit counts, low bit
   first. Supply non-overlapping buffers. Empty input allows null pointers.
   Errors leave dst untouched. No allocation, retained pointers or I/O. */
int eeg_unpack_u14le(const uint8_t *src, size_t byte_count,
                     uint16_t *dst, size_t capacity_counts);

#ifdef __cplusplus
}
#endif
#endif
