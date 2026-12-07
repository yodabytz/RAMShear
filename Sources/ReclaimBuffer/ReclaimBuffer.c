#include "ReclaimBuffer.h"

// Independent fast data fill. Non-repeating contents prevent the temporary
// working buffer from being satisfied by shared zero pages or trivial compression.
// This is synthetic data only, not a source of cryptographic randomness.
static inline uint64_t next_word(uint64_t *state) {
    uint64_t x = *state;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    *state = x;
    return x * UINT64_C(2685821657736338717);
}
void ramshear_touch_buffer(void *buffer, size_t length, uint64_t seed) {
    uint64_t state = seed ? seed : UINT64_C(0x8b5932ad4c6107e5);
    uint64_t *words = buffer;
    size_t count = length / sizeof(uint64_t);
    for (size_t i = 0; i < count; ++i) words[i] = next_word(&state);
    unsigned char *tail = (unsigned char *)(words + count);
    for (size_t i = 0; i < length % sizeof(uint64_t); ++i) tail[i] = (unsigned char)next_word(&state);
}
