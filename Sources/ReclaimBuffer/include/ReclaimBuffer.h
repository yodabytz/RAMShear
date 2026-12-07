#ifndef RAMSHEAR_RECLAIM_BUFFER_H
#define RAMSHEAR_RECLAIM_BUFFER_H
#include <stddef.h>
#include <stdint.h>
void ramshear_touch_buffer(void *buffer, size_t length, uint64_t seed);
#endif
